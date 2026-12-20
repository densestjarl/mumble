// SPDX-License-Identifier: BSD-3-Clause

#if os(Linux) || os(macOS)
import Foundation
import Testing
@testable import MumbleFiles

private let path = ProcessInfo.processInfo.environment["MUMBLE_FILE_PEER"]

/// Commands on these two anonymous pipes substitute for the server transport.
/// The peer runs the same FileTransferEngine used by the Qt application.
private final class DesktopPeer {
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private var pending = Data()

    init(sending: Bool, protected: Bool) throws {
        process.executableURL = URL(fileURLWithPath: try #require(path))
        process.arguments = (sending ? ["--send"] : []) + (protected ? ["--password"] : [])
        process.standardInput = input
        process.standardOutput = output
        try process.run()
        try input.fileHandleForReading.close()
        try output.fileHandleForWriting.close()
    }

    deinit {
        try? input.fileHandleForWriting.close()
        if process.isRunning { process.terminate() }
        process.waitUntilExit()
    }

    func line() throws -> String {
        while !pending.contains(10) {
            let more = output.fileHandleForReading.availableData
            guard !more.isEmpty, pending.count + more.count <= 2 * 1024 * 1024 else { throw TransferError.invalid }
            pending += more
        }
        let end = try #require(pending.firstIndex(of: 10))
        let value = String(decoding: pending[..<end], as: UTF8.self)
        pending.removeSubrange(...end)
        return value
    }

    func write(_ line: String) throws {
        try input.fileHandleForWriting.write(contentsOf: Data("\(line)\n".utf8))
    }

    func bytes(_ label: String = "C") throws -> Data {
        let value = try line()
        guard value.hasPrefix(label + " "), let bytes = Data(base64Encoded: String(value.dropFirst(2)))
        else { throw TransferError.invalid }
        return bytes
    }

    func send(_ frame: Data) throws { try write("C " + frame.base64EncodedString()) }

    func pair(_ identity: TransferIdentity) throws -> Data {
        let pin = try bytes("P")
        let expected = try FileSafetyNumber(local: identity.fingerprint, peer: pin)
        try write("P " + identity.fingerprint.base64EncodedString())
        let payloadMatches = try bytes("Q") == expected.qrPayload
        let displayMatches = try line() == "S " + expected.digits
        try #require(payloadMatches && displayMatches)
        return pin
    }

    func finish() throws {
        try #require(try line() == "OK")
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
    }
}

@Suite("Desktop FileTransferEngine", .enabled(if: path != nil), .serialized)
struct DesktopInteropTests {
    @Test(arguments: [false, true]) func swiftToDesktop(protected: Bool) throws {
        let identity = try TransferIdentity()
        let peer = try DesktopPeer(sending: false, protected: protected)
        let start = SendingHandshake(identity: identity, pin: try peer.pair(identity))
        try peer.send(start.offer)
        try peer.send(start.answer(peer.bytes()))
        let session = try start.finish(peer.bytes())

        let (file, parts) = try makeFile(identity, protected: protected)
        let password = protected ? try FilePassword("test-only password") : nil
        let record = try file.manifest(for: session, identity: identity, password: password)
        try peer.send(session.seal(.manifest, record))
        let id = file.content.id.base64EncodedString()
        for (index, part) in parts.enumerated() {
            let chunk = try file.seal(part, at: index).base64EncodedString()
            var line = "D \(id) \(index) \(parts.count) \(chunk)"
            if index == parts.count - 1 {
                line += "\nC " + (try session.seal(.complete, .map([:])).base64EncodedString())
            }
            try peer.write(line)
        }
        var control = try session.open(peer.bytes())
        if control.0 == .progress {
            try #require(protected && control.1 == .text("waiting-password"))
            control = try session.open(peer.bytes())
        }
        try #require(control.0 == .receipt)
        #expect(control.1 == .bytes(file.content.id))
        try peer.finish()
    }

    @Test(arguments: [false, true]) func desktopToSwift(protected: Bool) throws {
        let identity = try TransferIdentity()
        let peer = try DesktopPeer(sending: true, protected: protected)
        let pin = try peer.pair(identity)
        let start = try ReceivingHandshake(offer: peer.bytes(), identity: identity, pin: pin)
        try peer.send(start.reply)
        let (confirmation, session) = try start.finish(peer.bytes())
        try peer.send(confirmation)
        let (kind, record) = try session.open(peer.bytes())
        try #require(kind == .manifest)
        let manifest = try VerifiedManifest(record, from: session, limit: sample.count)
        let file = manifest.content
        #expect(file.layout.name == "sample.bin")
        #expect(file.layout.size == sample.count)
        #expect(file.passwordMode == protected)
        if protected { try peer.send(session.seal(.progress, .text("waiting-password"))) }
        let cipher = try manifest.unlock(password: protected ? FilePassword("test-only password") : nil)
        var received = Data()
        var hashes: [Data] = []
        for index in 0..<file.layout.count {
            let fields = try peer.line().split(separator: " ")
            try #require(fields.count == 5 && fields[0] == "D")
            try #require(fields[1] == file.id.base64EncodedString())
            try #require(Int(fields[2]) == index && Int(fields[3]) == file.layout.count)
            let sealed = try #require(Data(base64Encoded: String(fields[4])))
            let plain = try cipher.open(sealed, at: index)
            hashes.append(Suite.digest(plain))
            received += plain
        }
        let (last, body) = try session.open(peer.bytes())
        try #require(last == .complete && body == .map([:]))
        try #require(try FileContent.merkleRoot(hashes: hashes) == file.root)
        try #require(received == sample)
        try peer.send(session.seal(.receipt, .bytes(file.id)))
        try peer.finish()
    }
}
#endif
