// SPDX-License-Identifier: BSD-3-Clause

import Foundation
import MumbleModel

public enum ChannelInviteError: Error, Equatable, Sendable {
    case unavailable
    case ambiguous
    case denied
    case timedOut
    case disconnected
}

extension ServerState {
    /// Match the complete path below root. A matching prefix is never enough.
    public func invitedChannel(path: [String]) throws -> Channel {
        guard isSynchronized, var parent = rootChannel else { throw ChannelInviteError.disconnected }
        for name in path {
            let matches = children(of: parent.id).filter { $0.name.caseInsensitiveCompare(name) == .orderedSame }
            guard let match = matches.first else { throw ChannelInviteError.unavailable }
            guard matches.count == 1 else { throw ChannelInviteError.ambiguous }
            parent = match
        }
        guard parent.canEnter || ownUser?.channelID == parent.id else { throw ChannelInviteError.denied }
        return parent
    }
}

extension MumbleClient {
    /// Sending UserState is a request. Only the server's confirmed move
    /// to this exact channel allows the app to attach the microphone.
    @discardableResult
    public func joinInvite(path: [String], timeout: Duration = .seconds(10)) async throws -> Channel {
        let events = await session.events()
        let snapshot = await session.state
        guard connectionState == .connected, let own = snapshot.ownUser else { throw ChannelInviteError.disconnected }
        let target = try snapshot.invitedChannel(path: path)
        guard own.channelID != target.id else { return target }
        let original = ChatDestination(.channel(target.id), in: snapshot)
        try Task.checkCancellation()
        try await joinChannel(target.id)
        try await withThrowingTaskGroup(of: Void.self) { group in
            defer { group.cancelAll() }
            group.addTask {
                for await event in events {
                    switch event {
                    case .userMoved(let id, _, let to, _) where id == own.session:
                        guard to == target.id else { throw ChannelInviteError.denied }
                        return
                    case .permissionDenied(let denial) where !denial.hasChannelID || denial.channelID == target.id:
                        throw ChannelInviteError.denied
                    case .channelRemoved(let id) where id == target.id:
                        throw ChannelInviteError.unavailable
                    case .ownUserRemoved:
                        throw ChannelInviteError.disconnected
                    default: break
                    }
                }
                throw ChannelInviteError.disconnected
            }
            group.addTask {
                try await Task.sleep(for: timeout)
                throw ChannelInviteError.timedOut
            }
            _ = try await group.next()
        }
        try Task.checkCancellation()
        let confirmed = await session.state
        guard connectionState == .connected, confirmed.ownUser?.channelID == target.id,
              try confirmed.invitedChannel(path: path).id == target.id,
              ChatDestination(.channel(target.id), in: confirmed) == original
        else { throw ChannelInviteError.unavailable }
        return target
    }
}
