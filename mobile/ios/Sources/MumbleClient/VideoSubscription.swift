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
    let activation: Task<Void, Error>
    var stopping: Task<Void, Never>?
}

extension MumbleClient {
    /// Start one explicit viewing session. A delayed dismissal can only
    /// cancel its own subscription, even if the same share is reopened.
    public func watch(_ share: VideoShare) async throws -> VideoSubscription {
        var snapshot = await session.state
        while let current = selectedVideo {
            try Task.checkCancellation()
            if let stopping = current.stopping {
                await stopping.value
            } else if current.activation.isCancelled {
                await stopWatching(current.token)
            } else {
                throw VideoSubscriptionError.busy
            }
            snapshot = await session.state
        }
        try Task.checkCancellation()
        guard connectionState == .connected, let own = snapshot.ownSession,
              let version = snapshot.configuration.videoRelayVersion, version >= 1,
              share.isCurrent(in: snapshot) else { throw VideoSubscriptionError.unavailable }

        let token = UUID()
        let (stream, continuation) = AsyncStream.makeStream(of: VideoFrame.self, bufferingPolicy: .bufferingNewest(3))
        continuation.onTermination = { [weak self] _ in
            Task { await self?.stopWatching(token) }
        }
        // The control transport can suspend mid-write. Keep the reservation
        // until both activation and any subsequent stop have completed.
        let activation = Task {
            try Task.checkCancellation()
            await voice.selectVideo(session: share.session, token: token, frames: continuation)
            if Task.isCancelled {
                await voice.stopVideo(token: token)
                throw CancellationError()
            }
            if version >= 2 {
                var message = MumbleProto_UserState()
                message.session = own
                message.receiveVideo = true
                message.videoSourceSession = share.session
                try await send(.userState(message))
            }
        }
        selectedVideo = SelectedVideo(token: token, share: share, negotiated: version >= 2,
                                      ownSession: own, activation: activation)
        do {
            try await withTaskCancellationHandler {
                try await activation.value
            } onCancel: {
                activation.cancel()
                Task { await self.stopWatching(token) }
            }
            let latest = await session.state
            try Task.checkCancellation()
            guard selectedVideo?.token == token, selectedVideo?.stopping == nil,
                  connectionState == .connected, latest.ownSession == own,
                  share.isCurrent(in: latest) else {
                throw VideoSubscriptionError.unavailable
            }
            return VideoSubscription(token: token, frames: stream)
        } catch {
            await stopWatching(token)
            throw error
        }
    }

    public func stopWatching(_ token: UUID) async {
        await beginVideoStop(token)?.value
    }

    /// Reserve the stop immediately. The inbound control loop must be free
    /// to read a subsequent kick, ping or channel change while writes stall.
    @discardableResult
    private func beginVideoStop(_ token: UUID) -> Task<Void, Never>? {
        guard let selected = selectedVideo, selected.token == token else { return nil }
        if let stopping = selected.stopping { return stopping }
        selected.activation.cancel()
        let stopping = Task {
            await voice.stopVideo(token: token)
            _ = await selected.activation.result
            // Version 1 servers could forward the private fields to peers.
            // Send the stop even if the enable write was cancelled in flight.
            guard selectedVideo?.token == token else { return }
            if selected.negotiated && connectionState == .connected {
                var message = MumbleProto_UserState()
                message.session = selected.ownSession
                message.receiveVideo = false
                try? await send(.userState(message))
            }
            if selectedVideo?.token == token { selectedVideo = nil }
        }
        selectedVideo?.stopping = stopping
        return stopping
    }

    /// A closing connection cannot carry another preference. Do not wait
    /// for an in-flight write here. Only closing its socket may release it.
    func discardVideoSubscription() async {
        guard let selected = selectedVideo else { return }
        selectedVideo = nil
        selected.activation.cancel()
        await voice.stopVideo(token: selected.token)
    }

    func checkVideoSubscription() async {
        guard let selected = selectedVideo else { return }
        let snapshot = await session.state
        if !selected.share.isCurrent(in: snapshot) || connectionState != .connected {
            beginVideoStop(selected.token)
        }
    }
}
