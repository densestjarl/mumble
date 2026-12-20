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
        let request = UUID()
        fileServiceID = request
        do {
            let snapshot = await session.state
            guard connectionState == .connected, snapshot.configuration.supportsFileTransfers,
                  let certificate = serverCertificate?.leaf, let own = snapshot.ownUser?.session else {
                throw TransferError.unavailable
            }
            let connection = connectionID
            let service = try await Task.detached(priority: .userInitiated) { [weak self] in
                try factory(certificate, connection, snapshot.fileLimits) { [weak self] peer, packet in
                    guard let self else { throw TransferError.unavailable }
                    try await self.sendFilePacket(packet, to: peer, service: request)
                }
            }.value
            let latest = await session.state
            guard fileServiceID == request, connectionState == .connected, latest.ownUser?.session == own,
                  latest.configuration.supportsFileTransfers else {
                await service.close()
                throw TransferError.unavailable
            }
            fileTransfers = service
            await refreshFileTransfers()
            try Task.checkCancellation()
            guard fileServiceID == request else { throw TransferError.unavailable }
            try await advertiseFiles(true, own: own)
            guard fileServiceID == request, connectionState == .connected else { throw TransferError.unavailable }
            return service
        } catch {
            if fileServiceID == request { await retireFileTransfers() }
            throw error
        }
    }

    public func disableFileTransfers() async throws {
        guard !changingFileSupport else { throw TransferError.busy }
        guard fileTransfers != nil else { return }
        changingFileSupport = true
        defer { changingFileSupport = false }
        await retireFileTransfers()
        let current = await session.state
        if connectionState == .connected, current.configuration.supportsFileTransfers, let own = current.ownSession {
            try await advertiseFiles(false, own: own)
        }
    }

    private func advertiseFiles(_ available: Bool, own: UInt32) async throws {
        var message = MumbleProto_UserState()
        message.session = own
        message.fileTransferCapable = available
        message.fileTransferDeliveryReceipts = available
        try await send(.userState(message))
    }

    func retireFileTransfers() async {
        fileServiceID = nil
        let service = fileTransfers
        fileTransfers = nil
        await service?.close()
    }

    func refreshFileTransfers() async {
        let current = await session.state
        guard let service = fileTransfers else { return }
        guard connectionState == .connected, current.configuration.supportsFileTransfers, let own = current.ownUser else {
            await retireFileTransfers()
            return
        }
        let peers = current.users(in: own.channelID).compactMap { current.filePeer($0.session, connection: connectionID) }
        await service.configure(peers: peers, limits: current.fileLimits)
    }

    private func sendFilePacket(_ packet: FilePacket, to peer: FilePeer, service: UUID) async throws {
        let current = await session.state
        guard fileServiceID == service, connectionState == .connected,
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
        guard let service = fileTransfers else { return }
        let current = await session.state
        guard service === fileTransfers, connectionState == .connected, let own = current.ownSession else { return }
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
