// SPDX-License-Identifier: BSD-3-Clause

import Foundation
import MumbleModel
import MumbleProto

public enum VideoSubscriptionError: Error, Sendable {
    case unavailable
    case busy
}

public struct VideoSubscription: Sendable {
    public let token: UUID
    public let frames: AsyncStream<VideoFrame>
}

struct SelectedVideo {
    let token: UUID
    let share: VideoShare
    let negotiated: Bool
    let ownSession: UInt32
}

extension MumbleClient {
    /// Start one explicit viewing session. A delayed dismissal can only
    /// cancel its own subscription, even if the same share is reopened.
    public func watch(_ share: VideoShare) async throws -> VideoSubscription {
        let snapshot = await session.state
        try Task.checkCancellation()
        guard connectionState == .connected, let own = snapshot.ownSession,
              let version = snapshot.configuration.videoRelayVersion, version >= 1,
              share.isCurrent(in: snapshot) else { throw VideoSubscriptionError.unavailable }
        guard selectedVideo == nil else { throw VideoSubscriptionError.busy }

        let token = UUID()
        let (stream, continuation) = AsyncStream.makeStream(of: VideoFrame.self, bufferingPolicy: .bufferingNewest(3))
        continuation.onTermination = { [weak self] _ in
            Task { await self?.stopWatching(token) }
        }
        selectedVideo = SelectedVideo(token: token, share: share, negotiated: version >= 2, ownSession: own)
        await voice.selectVideo(session: share.session, token: token, frames: continuation)
        do {
            try Task.checkCancellation()
            guard selectedVideo?.token == token else { throw VideoSubscriptionError.unavailable }
            if version >= 2 {
                var message = MumbleProto_UserState()
                message.session = own
                message.receiveVideo = true
                message.videoSourceSession = share.session
                try await send(.userState(message))
            }
            try Task.checkCancellation()
            guard selectedVideo?.token == token else { throw VideoSubscriptionError.unavailable }
            return VideoSubscription(token: token, frames: stream)
        } catch {
            await stopWatching(token)
            throw error
        }
    }

    public func stopWatching(_ token: UUID) async {
        guard let selected = selectedVideo, selected.token == token else { return }
        selectedVideo = nil
        // Queue the stop before suspending for local cleanup. Version 1
        // servers don't support this field and could forward it to peers.
        if selected.negotiated && connectionState == .connected {
            var message = MumbleProto_UserState()
            message.session = selected.ownSession
            message.receiveVideo = false
            try? await send(.userState(message))
        }
        await voice.stopVideo(token: token)
    }

    func checkVideoSubscription() async {
        guard let selected = selectedVideo else { return }
        let snapshot = await session.state
        if !selected.share.isCurrent(in: snapshot) || connectionState != .connected {
            await stopWatching(selected.token)
        }
    }
}
