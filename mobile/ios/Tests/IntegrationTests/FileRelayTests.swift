// SPDX-License-Identifier: BSD-3-Clause

#if os(Linux) || os(macOS)
import Foundation
import MumbleKit
import Testing
@testable import MumbleFiles

#if os(Linux)
private let canTestRelay = LocalMumbleServer.forkBinary != nil

/// Only for this loopback server. Its OpenSSL transport does not expose
/// the TLS chain, so use an isolated, explicit test contact namespace.
private struct LoopbackTransport: ByteStreamTransport {
    let raw: OpenSSLProcessTransport
    let serverCertificate: ServerCertificateChain?

    init(port: UInt16) {
        raw = OpenSSLProcessTransport(host: "127.0.0.1", port: port)
        serverCertificate = ServerCertificateChain(host: "127.0.0.1", port: port,
            certificates: [Data("test certificate scope \(port)".utf8)], isTrustedBySystem: false)
    }

    var incoming: AsyncThrowingStream<[UInt8], any Error> { raw.incoming }
    func connect() async throws { try await raw.connect() }
    func send(_ bytes: [UInt8]) async throws { try await raw.send(bytes) }
    func close() async { await raw.close() }
}

#else
private let loopbackPort = ProcessInfo.processInfo.environment["NOBLE_TEST_PORT"].flatMap(UInt16.init)
private let canTestRelay = (loopbackPort ?? 0) > 0
private typealias LoopbackTransport = NetworkTransport
#endif

private final class EphemeralStore: FileSecretStorage, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Data] = [:]
    func read(_ account: String) throws -> Data? { lock.withLock { values[account] } }
    func insert(_ account: String, value: Data) throws {
        try lock.withLock {
            guard values[account] == nil else { throw TransferError.storage }
            values[account] = value
        }
    }
    func remove(_ account: String) throws { lock.withLock { values[account] = nil } }
}

private struct Station: Sendable {
    let client: MumbleClient
    let link: LoopbackTransport
    let files: FileTransfers

    init(port: UInt16, name: String) async throws {
        #if os(Linux)
        let link = LoopbackTransport(port: port)
        #else
        // Explicit, test-only loopback server with an ephemeral certificate.
        let link = LoopbackTransport(host: "127.0.0.1", port: port, trustPolicy: .acceptAny)
        #endif
        let client = MumbleClient(controlTransport: link, datagramTransport: nil, configuration: .init(username: name))
        try await client.connect()
        try await client.waitUntilSynchronized()
        let deadline = ContinuousClock.now + .seconds(5)
        while await !client.session.state.configuration.supportsFileTransfers {
            guard .now < deadline else { throw TransferError.timedOut }
            try await Task.sleep(for: .milliseconds(10))
        }
        self.client = client
        self.link = link
        files = try await client.enableFileTransfers { cert, connection, limits, transport in
            try FileTransfers(certificate: cert, connection: connection, limits: limits,
                              trust: FileTrust(storage: EphemeralStore()), transport: transport)
        }
    }

    func wait(_ check: (FileTransferState) -> Bool) async throws -> FileTransferState {
        let deadline = ContinuousClock.now + .seconds(12)
        while ContinuousClock.now < deadline {
            let state = await files.snapshot()
            if check(state) { return state }
            if case .failed(let error) = state.transfers.first?.phase { throw error }
            try await Task.sleep(for: .milliseconds(15))
        }
        throw TransferError.timedOut
    }

    func request() async throws -> ContactVerification {
        let snapshot = try await wait { state in
            if case .verify = state.transfers.first?.phase { return true }
            return false
        }
        guard case .verify(let request) = snapshot.transfers.first?.phase else { throw TransferError.invalid }
        return request
    }

    #if os(Linux)
    func fileMessages() throws -> [ControlFrame] {
        var decoder = ControlFrameDecoder()
        return try decoder.feed(link.raw.receivedBytes).filter { $0.rawType == 27 || $0.rawType == 28 }
    }
    #endif
}

@Suite("Private files via mumble-server", .serialized, .timeLimit(.minutes(2)))
struct FileRelayTests {
    @Test(.enabled(if: canTestRelay))
    func selectedPeerWithObserver() async throws {
        #if os(Linux)
        let server = try LocalMumbleServer()
        defer { server.stop() }
        try await server.waitUntilReady()
        let port = server.port
        let directory = server.directory
        #else
        let port = try #require(loopbackPort)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        #endif
        let alice = try await Station(port: port, name: "Alice")
        let bob = try await Station(port: port, name: "Bob")
        let observer = try await Station(port: port, name: "Observer")
        do {
            let people = try await alice.wait { $0.peers.count == 2 }
            _ = try await observer.wait { $0.peers.count == 2 }
            _ = try await bob.wait { $0.peers.count == 2 }
            let target = try #require(people.peers.first(where: { $0.name == "Bob" }))
            let file = directory.appendingPathComponent("relay.bin")
            let size = 135 * 1024 + 5
            let bytes = Data((0..<size).map { UInt8(truncatingIfNeeded: $0) })
            try bytes.write(to: file)
            try await alice.files.send(file, to: target)
            let sender = try await alice.request()
            let receiver = try await bob.request()
            let match = sender.number == receiver.number
            try #require(match)
            await bob.files.approve(receiver)
            await alice.files.approve(sender)
            let ready = try await bob.wait { $0.transfers.first?.phase == .ready }
            let delivered = try await alice.wait { $0.transfers.first?.phase == .delivered }
            #expect(delivered.transfers.first?.bytes == size)
            let transfer = try #require(ready.transfers.first)
            await bob.files.save(transfer.id, in: directory, as: "output.bin")
            _ = try await bob.wait { $0.transfers.first?.phase == .saved }
            let result = try Data(contentsOf: directory.appendingPathComponent("output.bin"))
            let identical = result == bytes
            #expect(identical)
            try await bob.client.disableFileTransfers()
            _ = try await observer.wait { !$0.peers.contains(where: { $0.name == "Bob" }) }
            _ = try await alice.wait { !$0.peers.contains(where: { $0.name == "Bob" }) }
            await #expect(throws: TransferError.unavailable) { try await alice.files.send(file, to: target) }
            #expect(await observer.files.snapshot().transfers.isEmpty)
            #if os(Linux)
            #expect(try observer.fileMessages().isEmpty)
            #expect(try bob.fileMessages().contains(where: { $0.rawType == 28 }))
            #expect(try alice.fileMessages().contains(where: { $0.rawType == 28 }))
            #endif
        } catch {
            await alice.client.disconnect()
            await bob.client.disconnect()
            await observer.client.disconnect()
            throw error
        }
        await alice.client.disconnect()
        await bob.client.disconnect()
        await observer.client.disconnect()
    }
}
#endif
