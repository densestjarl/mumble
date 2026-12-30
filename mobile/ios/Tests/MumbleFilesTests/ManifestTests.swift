// SPDX-License-Identifier: BSD-3-Clause

import Foundation
import Testing
@testable import MumbleFiles

let sample = Data(repeating: 110, count: 71 * 1024 + 7)

func makeFile(_ identity: TransferIdentity, protected: Bool = false) throws -> (FileCipher, [Data]) {
    let layout = try FileLayout(name: "sample.bin", mime: "application/octet-stream", size: sample.count,
                                chunkSize: 32 * 1024, limit: sample.count)
    let chunks = stride(from: 0, to: sample.count, by: layout.chunkSize).map {
        Data(sample[$0..<min($0 + layout.chunkSize, sample.count)])
    }
    let root = try FileContent.merkleRoot(hashes: chunks.map { Suite.digest($0) })
    let content = try FileContent(id: Suite.random(16), sender: identity.fingerprint, layout: layout,
                                  root: root, passwordMode: protected)
    return (FileCipher(content), chunks)
}

@Suite("Signed desktop file manifests")
struct ManifestTests {
    @Test func fileRoundTrip() throws {
        let alice = try TransferIdentity()
        let (sender, receiver) = try makeSessions(sender: alice, receiver: TransferIdentity())
        let (source, parts) = try makeFile(alice)
        let record = try source.manifest(for: sender, identity: alice, password: nil)
        let verified = try VerifiedManifest(record, from: receiver, limit: sample.count)
        let destination = try verified.unlock()
        var received = Data()
        for (index, part) in parts.enumerated() {
            let sealed = try source.seal(part, at: index)
            #expect(throws: TransferError.invalid) { try destination.open(sealed, at: (index + 1) % parts.count) }
            #expect(throws: TransferError.invalid) { try destination.open(sealed.dropLast(), at: index) }
            received += try destination.open(sealed, at: index)
        }
        #expect(received == sample)
        #expect(throws: TransferError.invalid) { try destination.open(Data(), at: -1) }
        #expect(throws: TransferError.invalid) { try source.seal(Data(), at: parts.count) }
        #expect(throws: TransferError.tooLarge) {
            try VerifiedManifest(record, from: receiver, limit: sample.count - 1)
        }
    }

    @Test func authenticatedMetadata() throws {
        let alice = try TransferIdentity()
        let (sender, receiver) = try makeSessions(sender: alice, receiver: TransferIdentity())
        let (source, _) = try makeFile(alice)
        guard case .map(var original) = try source.manifest(for: sender, identity: alice, password: nil)
        else { throw TransferError.invalid }
        original[6] = .text("changed.bin")
        #expect(throws: TransferError.invalid) {
            try VerifiedManifest(.map(original), from: receiver, limit: sample.count)
        }

        func signed(_ overrides: Record.Fields) throws -> Record {
            var fields = original.merging(overrides) { _, new in new }
            fields[17] = nil
            let hash = Suite.digest(Record.map(fields).encoded)
            fields[17] = .bytes(try alice.sign(hash, context: .manifest))
            return .map(fields)
        }
        let malformed: [Record.Fields] = [
            [1: .uint(2)], [3: .bytes(Data())], [5: .bytes(alice.fingerprint)], [7: .bool(false)],
            [8: .uint(UInt64.max)], [9: .uint(1)], [10: .uint(2)], [11: .bytes(Data())],
            [12: .uint(1)], [13: .uint(1)], [15: .bytes(Data())], [16: .text("now")],
        ]
        for fields in malformed {
            let record = try signed(fields)
            #expect(throws: TransferError.invalid) {
                try VerifiedManifest(record, from: receiver, limit: sample.count)
            }
        }
        for name in ["", ".", "..", "../file", "dir\\file", "/absolute", "hidden\u{202e}gpj", "null\0",
                     "line\u{2028}break", "paragraph\u{2029}", "newline\nname", String(repeating: "é", count: 128)] {
            let record = try signed([6: .text(name)])
            #expect(throws: TransferError.unsafeName) {
                try VerifiedManifest(record, from: receiver, limit: sample.count)
            }
        }
        for (name, suggestion) in [(".gitignore", "gitignore"), ("Time 12:30.png", "Time 12-30.png"),
                                   (" spaced. ", "spaced"), ("...", "Download"), ("Family 👨‍👩‍👧.jpg", "Family 👨‍👩‍👧.jpg")] {
            let record = try signed([6: .text(name)])
            let content = try VerifiedManifest(record, from: receiver, limit: sample.count).content
            #expect(content.layout.name == name)
            #expect(content.layout.suggestedName == suggestion)
            #expect(content.fields[6] == .text(name))
        }
        for values: [UInt64] in [[2, 65536, 1], [3, 65535, 1], [3, 262145, 1], [3, 65536, 5], [.max, 65536, 1]] {
            let record = try signed([
                12: .bool(true), 13: .map([1: .uint(values[0]), 2: .uint(values[1]), 3: .uint(values[2])]),
                14: .bytes(Data(count: 32)), 15: .bytes(Data(count: 64)),
            ])
            #expect(throws: TransferError.invalid) {
                try VerifiedManifest(record, from: receiver, limit: sample.count)
            }
        }
    }

    @Test func passwordPromptUsesTheSameByteLimitsAsTheProtocol() throws {
        for count in [7, 8, 1024, 1025] {
            let input = String(repeating: "a", count: count)
            let accepted = count == 8 || count == 1024
            #expect(FilePassword.accepts(input) == accepted)
            #expect(((try? FilePassword(input)) != nil) == accepted)
        }
        #expect(FilePassword.accepts("🔑🔑"))
        #expect(!FilePassword.accepts(String(repeating: "🔑", count: 257)))
    }

    @Test func optionalPassword() async throws {
        // Hosted suites can run concurrently on a phone. Share the
        // production worker with FileTransferTests to bound password memory.
        let worker = FileWorker.shared
        let alice = try TransferIdentity()
        let (sender, receiver) = try makeSessions(sender: alice, receiver: TransferIdentity())
        let (source, parts) = try makeFile(alice, protected: true)
        #expect(throws: TransferError.invalid) { try FilePassword("short") }
        #expect(throws: TransferError.invalid) { try source.manifest(for: sender, identity: alice, password: nil) }
        let password = try FilePassword("test-only password")
        let builder = try ManifestBuilder(source, for: sender, identity: alice)
        let record = try await worker.manifest(builder, password: password)
        let verified = try VerifiedManifest(record, from: receiver, limit: sample.count)
        #expect(throws: TransferError.invalid) { try verified.unlock() }
        await #expect(throws: TransferError.invalid) {
            _ = try await worker.unlock(verified, password: FilePassword("wrong password"))
        }
        let cipher = try await worker.unlock(verified, password: password)
        let chunk = try source.seal(parts[0], at: 0)
        #expect(try cipher.open(chunk, at: 0) == parts[0])
    }
}
