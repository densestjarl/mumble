// SPDX-License-Identifier: BSD-3-Clause

import Foundation
@testable import MumbleFiles
import MumbleModel
import MumbleProto
import MumbleProtocol
import MumbleTransport
import Testing
@testable import MumbleClient

@Suite("Negotiated file support")
struct FileRelayModelTests {
    private func login() -> [ControlMessage] {
        var own = MumbleProto_UserState()
        own.session = 1
        own.name = "Alice"
        var peer = MumbleProto_UserState()
        peer.session = 2
        peer.name = "Bob"
        peer.fileTransferCapable = true
        var sync = MumbleProto_ServerSync()
        sync.session = own.session
        return [.userState(own), .userState(peer), .serverSync(sync)]
    }

    @Test func conversationSelectionCannotMoveToAnotherPeer() throws {
        let connection = UUID()
        var server = ServerState()
        for message in login() { server.apply(message) }
        var config = MumbleProto_ServerConfig()
        config.fileTransferRelayVersion = 1
        server.apply(.serverConfig(config))
        let destination = try #require(ChatDestination(.users([2]), in: server))
        let chat = Conversation(connection: connection, destination: destination)
        #expect(server.fileRecipient(in: chat, connection: connection) == nil)

        var peer = MumbleProto_UserState()
        peer.session = 2
        peer.name = "Bob"
        peer.fileTransferCapable = true
        peer.fileTransferDeliveryReceipts = true
        server.apply(.userState(peer))
        let selected = try #require(server.fileRecipient(in: chat, connection: connection))
        #expect(selected.name == "Bob")
        #expect(server.fileRecipient(in: chat, connection: UUID()) == nil)
        let notices = Conversation(connection: connection, destination: nil)
        #expect(server.fileRecipient(in: notices, connection: connection) == nil)

        peer.channelID = 7
        server.apply(.userState(peer))
        #expect(server.fileRecipient(in: chat, connection: connection) == nil)
        peer.channelID = Channel.rootID
        server.apply(.userState(peer))
        let returned = try #require(server.fileRecipient(in: chat, connection: connection))
        #expect(returned != selected)
        var removed = MumbleProto_UserRemove()
        removed.session = peer.session
        server.apply(.userRemove(removed))
        server.apply(.userState(peer))
        #expect(server.filePeer(peer.session, connection: connection) != nil)
        #expect(server.fileRecipient(in: chat, connection: connection) == nil)
    }

    @Test func partialUpdatesAndContinuousMembership() throws {
        let connection = UUID()
        var server = ServerState()
        for message in login() { server.apply(message) }
        #expect(!server.configuration.supportsFileTransfers)
        var config = MumbleProto_ServerConfig()
        config.fileTransferRelayVersion = 1
        config.maxFileTransferSize = 32784
        config.fileTransferRate = 80000
        config.fileTransferAggregateRate = 40000
        server.apply(.serverConfig(config))
        var partial = MumbleProto_ServerConfig()
        partial.maxBandwidth = 96000
        server.apply(.serverConfig(partial))
        #expect(server.configuration.supportsFileTransfers)
        #expect(server.fileLimits.maximumPlaintext == 32752)
        #expect(server.fileLimits.rate == 36000)
        #expect(server.filePeer(1, connection: connection) == nil)
        #expect(server.filePeer(2, connection: connection) == nil)

        var update = MumbleProto_UserState()
        update.session = 2
        update.fileTransferDeliveryReceipts = true
        server.apply(.userState(update))
        let first = try #require(server.filePeer(2, connection: connection))
        update = MumbleProto_UserState()
        update.session = 2
        update.selfMute = true
        server.apply(.userState(update))
        #expect(server.filePeer(2, connection: connection) == first)
        for moving: UInt32 in [1, 2] {
            let before = try #require(server.filePeer(2, connection: connection))
            update.session = moving
            update.channelID = 42
            server.apply(.userState(update))
            #expect(server.filePeer(2, connection: connection) == nil)
            update.channelID = Channel.rootID
            server.apply(.userState(update))
            #expect(server.filePeer(2, connection: connection) != before)
        }
        let beforeRename = try #require(server.filePeer(2, connection: connection))
        update.name = "Robert"
        server.apply(.userState(update))
        #expect(server.filePeer(2, connection: connection)?.id != beforeRename.id)
        update.fileTransferCapable = false
        server.apply(.userState(update))
        #expect(server.filePeer(2, connection: connection) == nil)
        update.fileTransferCapable = true
        server.apply(.userState(update))
        let beforeRejoin = try #require(server.filePeer(2, connection: connection))
        var remove = MumbleProto_UserRemove()
        remove.session = 2
        server.apply(.userRemove(remove))
        update.fileTransferDeliveryReceipts = true
        server.apply(.userState(update))
        #expect(server.filePeer(2, connection: connection)?.id != beforeRejoin.id)
        partial.fileTransferRelayVersion = 0
        server.apply(.serverConfig(partial))
        #expect(server.filePeer(2, connection: connection) == nil)
    }

    @Test(arguments: [false, true]) func neverAdvertiseWithoutRelayAndTLSIdentity(relay: Bool) async throws {
        let transport = InMemoryTransport()
        let client = MumbleClient(controlTransport: transport, datagramTransport: nil,
                                  configuration: .init(username: "Alice"))
        try await client.connect()
        var config = MumbleProto_ServerConfig()
        if relay { config.fileTransferRelayVersion = 1 }
        for message in [ControlMessage.serverConfig(config)] + login() {
            await transport.deliver(try message.encoded())
        }
        try await client.waitUntilSynchronized()
        await #expect(throws: TransferError.unavailable) {
            _ = try await client.enableFileTransfers { _, _, _, _ in
                Issue.record("Storage should not be initialized on an unsupported connection")
                throw TransferError.storage
            }
        }
        #expect(await client.fileTransfers == nil)
        await client.disconnect()
    }
}

// Delay the completion of exactly one write after its bytes have
// reached the server. Incoming frames must keep moving in the meantime.
private actor FileSupportTransport: ByteStreamTransport {
    enum Pause { case login, enable, disable }
    nonisolated let raw = InMemoryTransport()
    nonisolated var incoming: AsyncThrowingStream<[UInt8], any Error> { raw.incoming }
    nonisolated let serverCertificate: ServerCertificateChain? = .init(
        host: "localhost", port: 64738, certificates: [Data([1])], isTrustedBySystem: true)
    private nonisolated let gate = AsyncStream<Void>.makeStream()
    private let pause: Pause
    private let fail: Bool
    private(set) var held = false
    private(set) var messages: [Bool] = []

    init(_ pause: Pause, fail: Bool = false) {
        self.pause = pause
        self.fail = fail
    }

    func connect() async throws { try await raw.connect() }
    func close() async { release(); await raw.close() }
    nonisolated func release() { gate.continuation.finish() }

    func send(_ bytes: [UInt8]) async throws {
        try await raw.send(bytes)
        var decoder = ControlFrameDecoder()
        for frame in try decoder.feed(bytes) {
            let kind: Pause
            switch try ControlMessage(frame: frame) {
            case .authenticate: kind = .login
            case .userState(let update) where update.hasFileTransferCapable:
                #expect(update.session == 1)
                #expect(update.hasFileTransferDeliveryReceipts)
                #expect(update.fileTransferDeliveryReceipts == update.fileTransferCapable)
                messages.append(update.fileTransferCapable)
                kind = update.fileTransferCapable ? .enable : .disable
            default: continue
            }
            if kind == pause && !held {
                held = true
                for await _ in gate.stream {}
                if fail { throw TransportError.closed }
            }
        }
    }
}

private final class TemporaryFileCredentials: FileSecretStorage, @unchecked Sendable {
    private let lock = NSLock()
    private var records = [String: Data]()

    func read(_ account: String) -> Data? { lock.withLock { records[account] } }
    func insert(_ account: String, value: Data) throws {
        try lock.withLock {
            guard records[account] == nil else { throw TransferError.storage }
            records[account] = value
        }
    }
    func remove(_ account: String) { lock.withLock { records[account] = nil } }
}

private extension MumbleClient {
    func enableForTest() async throws -> FileTransfers {
        try await enableFileTransfers { cert, connection, limits, send in
            try FileTransfers(certificate: cert, connection: connection, limits: limits,
                              trust: FileTrust(storage: TemporaryFileCredentials()), transport: send)
        }
    }
}

extension FileRelayModelTests {
    private func waitFor(_ condition: () async -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while await !condition() {
            guard .now < deadline else { throw TransferError.timedOut }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    private func synchronize(_ client: MumbleClient, _ wire: FileSupportTransport) async throws {
        var config = MumbleProto_ServerConfig()
        config.fileTransferRelayVersion = 1
        config.videoRelayVersion = 2
        var peer = MumbleProto_UserState()
        peer.session = 2
        peer.fileTransferDeliveryReceipts = true
        peer.screenSharing = true
        for message in [.serverConfig(config)] + login() + [.userState(peer)] {
            await wire.raw.deliver(try message.encoded())
        }
        try await client.waitUntilSynchronized()
        try await waitFor { await client.session.state.videoShares.count == 1 }
    }

    @Test(arguments: ["success", "cancel", "failure", "downgrade"])
    func optInWhileWritesAreSuspended(_ outcome: String) async throws {
        let wire = FileSupportTransport(.enable, fail: outcome == "failure")
        defer { wire.release() }
        let client = MumbleClient(controlTransport: wire, datagramTransport: nil,
                                  configuration: .init(username: "Alice"))
        try await client.connect()
        try await synchronize(client, wire)
        let enable = Task { try await client.enableForTest() }
        try await waitFor { await wire.held }
        #expect(await client.fileTransfers == nil)
        var remove = MumbleProto_UserRemove()
        remove.session = 2
        var config = MumbleProto_ServerConfig()
        config.maxFileTransferSize = 32000
        if outcome == "downgrade" { config.fileTransferRelayVersion = 0 }
        await wire.raw.deliver(try ControlMessage.userRemove(remove).encoded())
        await wire.raw.deliver(try ControlMessage.serverConfig(config).encoded())
        // A subsequent frame is a barrier for the preceding service refresh.
        var barrier = MumbleProto_ServerConfig()
        barrier.maxBandwidth = 96000
        await wire.raw.deliver(try ControlMessage.serverConfig(barrier).encoded())
        try await waitFor { await client.session.state.configuration.maxBandwidth == 96000 }
        if outcome == "cancel" { enable.cancel() }
        wire.release()
        switch await enable.result {
        case .success(let files):
            #expect(outcome == "success")
            #expect(await client.fileTransfers === files)
            let snapshot = await files.snapshot()
            #expect(snapshot.peers.isEmpty)
            #expect(snapshot.maximumBytes == 31984)
            try await client.disableFileTransfers()
        case .failure:
            #expect(outcome != "success")
        }
        #expect(await client.fileTransfers == nil)
        #expect(await wire.messages == [true, false])
        await client.disconnect()
    }

    @Test func relayWithdrawalDoesNotBlockTheControlReader() async throws {
        let wire = FileSupportTransport(.disable)
        defer { wire.release() }
        let client = MumbleClient(controlTransport: wire, datagramTransport: nil,
                                  configuration: .init(username: "Alice"))
        try await client.connect()
        try await synchronize(client, wire)
        let files = try await client.enableForTest()
        #expect(await files.snapshot().peers.count == 1)
        var off = MumbleProto_ServerConfig()
        off.fileTransferRelayVersion = 0
        await wire.raw.deliver(try ControlMessage.serverConfig(off).encoded())
        try await waitFor { await !files.snapshot().available }
        #expect(await client.fileTransfers == nil)
        try await waitFor { await wire.held }
        var next = MumbleProto_ServerConfig()
        next.fileTransferRelayVersion = 1
        await wire.raw.deliver(try ControlMessage.serverConfig(next).encoded())
        try await waitFor { await client.session.state.configuration.supportsFileTransfers }
        #expect(await client.fileTransfers == nil)
        #expect(await wire.messages == [true, false])
        wire.release()
        await client.disconnect()
    }

    @Test func cancelledOptInNeverAdvertisesSupport() async throws {
        let wire = FileSupportTransport(.enable)
        wire.release()
        let client = MumbleClient(controlTransport: wire, datagramTransport: nil,
                                  configuration: .init(username: "Alice"))
        try await client.connect()
        try await synchronize(client, wire)
        let enabling = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await client.enableFileTransfers { _, _, _, _ in
                Issue.record("A cancelled opt-in should not access the Keychain")
                throw TransferError.storage
            }
        }
        await #expect(throws: CancellationError.self) { _ = try await enabling.value }
        #expect(await wire.messages.isEmpty)
        #expect(await client.fileTransfers == nil)
        await client.disconnect()
    }

    @Test func failedWithdrawalCanRetryAfterLocalShutdown() async throws {
        let wire = FileSupportTransport(.disable, fail: true)
        wire.release()
        let client = MumbleClient(controlTransport: wire, datagramTransport: nil,
                                  configuration: .init(username: "Alice"))
        try await client.connect()
        try await synchronize(client, wire)
        let files = try await client.enableForTest()
        await #expect(throws: TransportError.closed) { try await client.disableFileTransfers() }
        #expect(await !files.snapshot().available)
        #expect(await client.fileTransfers == nil)
        try await client.disableFileTransfers()
        try await client.disableFileTransfers()
        #expect(await wire.messages == [true, false, false])
        await client.disconnect()
    }

    @Test func failedLoginWriteClosesAnEarlySession() async throws {
        let wire = FileSupportTransport(.login, fail: true)
        defer { wire.release() }
        let client = MumbleClient(controlTransport: wire, datagramTransport: nil,
                                  configuration: .init(username: "Alice"))
        let connecting = Task { try await client.connect() }
        try await waitFor { await wire.held }
        try await synchronize(client, wire)
        let files = try await client.enableForTest()
        let share = try #require(await client.session.state.videoShares.first)
        let video = try await client.watch(share)
        wire.release()
        await #expect(throws: TransportError.closed) { try await connecting.value }
        #expect(await client.fileTransfers == nil)
        #expect(await !files.snapshot().available)
        #expect(await client.selectedVideo == nil)
        await client.stopWatching(video.token)
        await client.disconnect()
    }
}
