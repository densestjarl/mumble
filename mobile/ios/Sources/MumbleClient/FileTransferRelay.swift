// SPDX-License-Identifier: BSD-3-Clause

import Foundation
import MumbleFiles
import MumbleModel
import MumbleProto
import MumbleProtocol

extension ServerState {
    func filePeer(_ session: UInt32, connection: UUID) -> FilePeer? {
        guard configuration.supportsFileTransfers, let ownUser, session != ownSession,
              let user = users[session], let membership = user.fileMembership,
              !user.name.isEmpty, user.channelID == ownUser.channelID else { return nil }
        return FilePeer(connection: connection, session: session, channel: user.channelID,
                        name: user.name, membership: membership, localChannelGeneration: localChannelGeneration)
    }

    /// A private conversation can offer only the original peer. Even if
    /// a session number is reused, never fall back to a channel recipient.
    public func fileRecipient(in conversation: Conversation, connection: UUID) -> FilePeer? {
        guard conversation.canSend(in: self, connection: connection),
              case .users(let users) = conversation.destination?.target, users.count == 1,
              let session = users.first else { return nil }
        return filePeer(session, connection: connection)
    }

    var fileLimits: FileLimits {
        FileLimits(maximum: configuration.maxFileTransferSize ?? 0, upload: configuration.fileTransferRate ?? 0,
                   aggregate: configuration.fileTransferAggregateRate ?? 0)
    }
}

struct FileRelayConnection {
    let id: UUID
    let own: UInt32
    let service: FileTransfers
}

extension MumbleClient {
    package typealias FileFactory = @Sendable (
        Data, UUID, FileLimits, @escaping FileTransfers.Transport
    ) throws -> FileTransfers

    /// Opt-in is scoped to this TLS connection. Never advertise one
    /// capability without the other or fall back to a volatile identity.
    public func enableFileTransfers() async throws -> FileTransfers {
        #if canImport(Security)
        try await enableFileTransfers { certificate, connection, limits, send in
            try FileTransfers.device(certificate: certificate, connection: connection, limits: limits, transport: send)
        }
        #else
        throw TransferError.unavailable
        #endif
    }

    package func enableFileTransfers(using factory: @escaping FileFactory) async throws -> FileTransfers {
        guard !changingFileSupport else { throw TransferError.busy }
        if let fileTransfers { return fileTransfers }
        changingFileSupport = true
        defer { changingFileSupport = false }
        try Task.checkCancellation()
        let snapshot = await session.state
        guard connectionState == .connected, snapshot.configuration.supportsFileTransfers,
              let certificate = serverCertificate?.leaf, let own = snapshot.ownUser?.session else {
            throw TransferError.unavailable
        }
        let request = UUID()
        let connection = connectionID
        let service = try await Task.detached(priority: .userInitiated) { [weak self] in
            try factory(certificate, connection, snapshot.fileLimits) { [weak self] peer, packet in
                guard let self else { throw TransferError.unavailable }
                try await self.sendFilePacket(packet, to: peer, service: request)
            }
        }.value
        do {
            // Until installation there is just one writer of the initial
            // configuration. Retry if a membership or limit update raced
            // either actor hop. The ordered reader owns refreshes thereafter.
            while true {
                try Task.checkCancellation()
                let revision = fileRelayRevision
                let current = await session.state
                try await configureFiles(service, own: own, state: current)
                if revision == fileRelayRevision { break }
            }
            try Task.checkCancellation()
            guard connectionState == .connected else { throw TransferError.unavailable }
            // A peer can respond before send() resumes. Route those frames
            // internally, but keep the public service hidden until success.
            fileRelay = FileRelayConnection(id: request, own: own, service: service)
            advertisedFileSession = own
            try await advertiseFiles(true, own: own)
            try Task.checkCancellation()
            guard fileRelay?.id == request, connectionState == .connected else { throw TransferError.unavailable }
            return service
        } catch {
            fileRelay = nil
            await service.close()
            // Even a failed or cancelled write may have reached the relay.
            // Run cleanup outside the cancelled task.
            try? await Task { try await withdrawFiles() }.value
            throw error
        }
    }

    public func disableFileTransfers() async throws {
        guard !changingFileSupport else { throw TransferError.busy }
        changingFileSupport = true
        defer { changingFileSupport = false }
        await retireFileTransfers()
        try await withdrawFiles()
    }

    private func withdrawFiles() async throws {
        guard let own = advertisedFileSession, connectionState == .connected else { return }
        try await advertiseFiles(false, own: own)
        // Retain the session on write failure so an explicit disable can retry.
        advertisedFileSession = nil
    }

    private func advertiseFiles(_ available: Bool, own: UInt32) async throws {
        var message = MumbleProto_UserState()
        message.session = own
        message.fileTransferCapable = available
        message.fileTransferDeliveryReceipts = available
        try await send(.userState(message))
    }

    func retireFileTransfers() async {
        let service = fileRelay?.service
        fileRelay = nil
        if connectionState != .connected { advertisedFileSession = nil }
        await service?.close()
    }

    private func configureFiles(_ service: FileTransfers, own: UInt32, state: ServerState) async throws {
        guard connectionState == .connected, state.configuration.supportsFileTransfers,
              let user = state.ownUser, user.session == own else { throw TransferError.unavailable }
        let peers = state.users(in: user.channelID).compactMap { state.filePeer($0.session, connection: connectionID) }
        await service.configure(peers: peers, limits: state.fileLimits)
    }

    /// Called only by the ordered control reader. Never wait here for a
    /// socket write, which might itself need the reader to keep making progress.
    func refreshFileTransfers() async {
        fileRelayRevision &+= 1
        guard let relay = fileRelay else { return }
        let current = await session.state
        guard fileRelay?.id == relay.id else { return }
        do {
            try await configureFiles(relay.service, own: relay.own, state: current)
        } catch {
            // An in-flight enable handles its own rollback after the
            // advertisement finishes. Otherwise reserve the withdrawal
            // now so a new enable cannot overtake it.
            let withdraw = !changingFileSupport
            changingFileSupport = true
            await retireFileTransfers()
            if withdraw {
                Task {
                    defer { changingFileSupport = false }
                    try? await withdrawFiles()
                }
            }
        }
    }

    private func sendFilePacket(_ packet: FilePacket, to peer: FilePeer, service: UUID) async throws {
        let current = await session.state
        guard fileRelay?.id == service, connectionState == .connected,
              current.filePeer(peer.session, connection: connectionID) == peer else { throw TransferError.unavailable }
        switch packet {
        case .control(let bytes):
            var message = MumbleProto_FileTransferControl()
            message.targetSession = [peer.session]
            message.payload = bytes
            try await send(.fileTransferControl(message))
        case .chunk(let data):
            var message = MumbleProto_FileData()
            message.targetSession = [peer.session]
            message.transferID = data.id
            message.chunkIndex = data.index
            message.chunkCount = data.count
            message.data = data.bytes
            try await send(.fileData(message))
        }
    }

    func receiveFileMessage(_ message: ControlMessage) async {
        guard let service = fileRelay?.service else { return }
        let current = await session.state
        guard service === fileRelay?.service, connectionState == .connected, let own = current.ownSession else { return }
        switch message {
        case .fileTransferControl(let control):
            guard control.hasActor, control.hasPayload, (1...65536).contains(control.payload.count),
                  control.targetSession.contains(own),
                  let peer = current.filePeer(control.actor, connection: connectionID) else { return }
            await service.control(control.payload, from: peer)
        case .fileData(let data):
            guard data.hasActor, data.hasTransferID, data.transferID.count == 16, data.hasChunkIndex,
                  data.hasData, data.targetSession.isEmpty else { return }
            if data.actor == own {
                guard data.data.isEmpty, !data.hasChunkCount else { return }
                let result: FileAdmission
                if data.hasRelayAccepted, data.relayAccepted, !data.hasRelayError, !data.hasRelayRetryAfterMs {
                    result = .accepted
                } else if data.hasRelayError, !data.hasRelayAccepted {
                    result = data.hasRelayRetryAfterMs ? .retry(milliseconds: data.relayRetryAfterMs) : .refused
                } else { return }
                await service.admission(id: data.transferID, index: data.chunkIndex, result: result)
            } else {
                guard data.hasChunkCount, data.chunkIndex < data.chunkCount, (17...1048592).contains(data.data.count),
                      !data.hasRelayAccepted, !data.hasRelayError, !data.hasRelayRetryAfterMs,
                      let peer = current.filePeer(data.actor, connection: connectionID) else { return }
                let chunk = FileChunk(id: data.transferID, index: data.chunkIndex,
                                      count: data.chunkCount, bytes: data.data)
                await service.receive(chunk, from: peer)
            }
        default: break
        }
    }
}
