// SPDX-License-Identifier: BSD-3-Clause

import Foundation

public struct VideoShare: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let session: UInt32
    public let name: String
    public let channelID: UInt32
    fileprivate let viewerGeneration: UInt64

    public func isCurrent(in state: ServerState) -> Bool {
        guard state.isSynchronized, state.localChannelGeneration == viewerGeneration,
              state.ownSession != session, state.ownUser?.channelID == channelID,
              let source = state.users[session] else { return false }
        return source.channelID == channelID && source.videoShareID == id
    }
}

extension ServerState {
    public var videoShares: [VideoShare] {
        guard isSynchronized, let ownUser else { return [] }
        return users(in: ownUser.channelID).compactMap { user in
            guard user.session != ownUser.session, let id = user.videoShareID else { return nil }
            return VideoShare(id: id, session: user.session, name: user.name, channelID: user.channelID,
                              viewerGeneration: localChannelGeneration)
        }
    }
}
