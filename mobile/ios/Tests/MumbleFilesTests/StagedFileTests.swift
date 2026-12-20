// SPDX-License-Identifier: BSD-3-Clause

import Foundation
import Testing
@testable import MumbleFiles

private final class Selection {
    let root: URL
    let source: URL
    let folder: URL
    var destination: URL { folder.appendingPathComponent(source.lastPathComponent) }

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        source = root.appendingPathComponent("Selected 📎.bin")
        folder = root.appendingPathComponent("Export")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try sample.write(to: source)
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    func snapshot(name: String? = nil) throws -> FileSnapshot {
        try FileSnapshot(url: source, mime: "application/octet-stream", chunkSize: 32768, limit: sample.count, name: name)
    }

    func preparePair(name: String? = nil) throws -> (OutgoingFile, IncomingFile) {
        let alice = try TransferIdentity()
        let (sender, receiver) = try makeSessions(sender: alice, receiver: TransferIdentity())
        let outgoing = try snapshot(name: name).seal(sender: alice.fingerprint, protected: false)
        let offer = try outgoing.cipher.manifest(for: sender, identity: alice, password: nil)
        let manifest = try VerifiedManifest(offer, from: receiver, limit: sample.count)
        return (outgoing, try IncomingFile(manifest: manifest))
    }

    func ready(name: String? = nil) throws -> ReadyFile {
        let (outgoing, incoming) = try preparePair(name: name)
        let content = outgoing.cipher.content
        for i in (0..<content.layout.count).reversed() {
            try incoming.append(id: content.id, index: UInt64(i), count: UInt64(content.layout.count),
                                data: outgoing.chunk(at: i))
        }
        return try incoming.completed().verify(using: incoming.manifest.unlock())
    }

    func exports() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path)
    }
}

@Suite("Bounded encrypted transfer staging")
struct StagedFileTests {
    @Test func outgoingSnapshotAndRetry() throws {
        let files = try Selection()
        let snapshot = try files.snapshot()
        let sender = Suite.random(48)
        let outgoing = try snapshot.seal(sender: sender, protected: false)
        let first = try outgoing.chunk(at: 0)
        let writer = try FileHandle(forWritingTo: files.source)
        try writer.seekToEnd()
        try writer.write(contentsOf: Data([42]))
        #expect(throws: TransferError.sourceChanged) { try snapshot.seal(sender: sender, protected: false) }
        try writer.truncate(atOffset: UInt64(sample.count))
        try writer.seek(toOffset: 0)
        try writer.write(contentsOf: Data([42]))
        #expect(throws: TransferError.sourceChanged) { try snapshot.seal(sender: sender, protected: false) }
        try writer.truncate(atOffset: 2)
        try writer.close()
        #expect(throws: TransferError.sourceChanged) { try snapshot.seal(sender: sender, protected: false) }
        try FileManager.default.removeItem(at: files.source)
        #expect(try outgoing.chunk(at: 0) == first)
        #expect(try outgoing.cipher.open(first, at: 0) == sample.prefix(32768))
        #expect(throws: TransferError.invalid) { try outgoing.chunk(at: .max) }
        try FileManager.default.createSymbolicLink(at: files.source, withDestinationURL: files.folder)
        #expect(throws: TransferError.storage) { try files.snapshot() }
    }

    @Test func validateBeforeSpoolingAndReceipting() throws {
        let files = try Selection()
        let (outgoing, incoming) = try files.preparePair()
        let id = outgoing.cipher.content.id
        let first = try outgoing.chunk(at: 0)
        #expect(throws: TransferError.invalid) { try incoming.append(id: id, index: .max, count: 3, data: first) }
        #expect(throws: TransferError.invalid) { try incoming.append(id: id, index: 0, count: .max, data: first) }
        #expect(throws: TransferError.invalid) { try incoming.append(id: Data(), index: 0, count: 3, data: first) }
        #expect(throws: TransferError.invalid) { try incoming.append(id: id, index: 2, count: 3, data: first) }
        #expect(throws: TransferError.invalid) {
            try incoming.append(id: id, index: 0, count: 3, data: first.dropLast())
        }
        #expect(incoming.received == 0)
        try incoming.append(id: id, index: 0, count: 3, data: first)
        #expect(throws: TransferError.invalid) { try incoming.append(id: id, index: 0, count: 3, data: first) }
        #expect(incoming.received == 32768)
        try incoming.append(id: id, index: 2, count: 3, data: outgoing.chunk(at: 2))
        #expect(throws: TransferError.invalid) { try incoming.completed() }
        try incoming.append(id: id, index: 1, count: 3, data: first)
        #expect(incoming.received == sample.count)
        let sealed = try incoming.completed()
        let cipher = try incoming.manifest.unlock()
        #expect(throws: TransferError.invalid) { try sealed.verify(using: cipher) }
        #expect(try files.exports().isEmpty)
    }

    @Test func requiresTheSignedRoot() throws {
        let alice = try TransferIdentity()
        let (sender, receiver) = try makeSessions(sender: alice, receiver: TransferIdentity())
        let (file, chunks) = try makeFile(alice)
        let wrong = try FileContent(id: file.content.id, sender: alice.fingerprint, layout: file.content.layout,
                                    root: Data(count: 48), passwordMode: false)
        let cipher = FileCipher(wrong)
        let record = try cipher.manifest(for: sender, identity: alice, password: nil)
        let verified = try VerifiedManifest(record, from: receiver, limit: sample.count)
        let incoming = try IncomingFile(manifest: verified)
        for (i, part) in chunks.enumerated() {
            try incoming.append(id: wrong.id, index: UInt64(i), count: UInt64(chunks.count),
                                data: cipher.seal(part, at: i))
        }
        let sealed = try incoming.completed()
        #expect(throws: TransferError.invalid) { try sealed.verify(using: verified.unlock()) }
    }

    @Test func exportKeepsAuthenticatedDesktopNameSeparate() throws {
        let files = try Selection()
        let ready = try files.ready(name: ".Time 12:30.png")
        #expect(ready.content.layout.name == ".Time 12:30.png")
        #expect(throws: TransferError.unsafeName) { try ready.save(in: files.folder, as: ".hidden") }
        try ready.save(in: files.folder)
        #expect(try files.exports() == ["Time 12-30.png"])
        #expect(try Data(contentsOf: files.folder.appendingPathComponent("Time 12-30.png")) == sample)
    }

    @Test func validateAlternativeNamesAndRaceAtPublication() throws {
        let files = try Selection()
        let ready = try files.ready()
        #expect(throws: TransferError.unsafeName) { try ready.save(in: files.folder, as: "../Other.bin") }
        #expect(throws: TransferError.unsafeName) {
            try FileSnapshot(url: files.source, mime: "", chunkSize: 32768, limit: sample.count, name: "a/b")
        }
        let existing = Data("racing writer".utf8)
        #expect(throws: TransferError.alreadyExists) {
            try TransferDiskFile.publish(ready.content.layout, in: files.folder) { destination in
                try destination.write(sample, at: 0)
                try existing.write(to: files.destination)
            }
        }
        #expect(try Data(contentsOf: files.destination) == existing)
        #expect(throws: TransferError.alreadyExists) {
            try TransferDiskFile.publish(ready.content.layout, in: files.folder) { _ in
                Issue.record("Started a write despite a known collision")
            }
        }
        try ready.save(in: files.folder, as: "Copy.bin")
        #expect(try Data(contentsOf: files.folder.appendingPathComponent("Copy.bin")) == sample)
        #expect(try files.exports().count == 2)
    }

    @Test func publicationNormalizesProviderErrorsAndPreservesCancellation() throws {
        let files = try Selection()
        let ready = try files.ready()
        #expect(throws: TransferError.storage) {
            try TransferDiskFile.publish(ready.content.layout, in: files.folder) { _ in
                throw CocoaError(.fileWriteNoPermission, userInfo: [NSFilePathErrorKey: files.source.path])
            }
        }
        #expect(throws: CancellationError.self) {
            try TransferDiskFile.publish(ready.content.layout, in: files.folder) { _ in
                throw CancellationError()
            }
        }
        #expect(try files.exports().isEmpty)
        try ready.save(in: files.folder)
        #expect(try Data(contentsOf: files.destination) == sample)
    }

    @Test func exclusivePublicationAndRetry() throws {
        let files = try Selection()
        let ready = try files.ready()
        #expect(try files.exports().isEmpty)
        let existing = Data("keep me".utf8)
        try existing.write(to: files.destination)
        #expect(throws: TransferError.alreadyExists) { try ready.save(in: files.folder) }
        #expect(try Data(contentsOf: files.destination) == existing)
        let manager = FileManager.default
        try manager.removeItem(at: files.destination)
        try manager.createSymbolicLink(at: files.destination, withDestinationURL: files.source)
        #expect(throws: TransferError.alreadyExists) { try ready.save(in: files.folder) }
        #expect(try manager.destinationOfSymbolicLink(atPath: files.destination.path) == files.source.path)
        try manager.removeItem(at: files.destination)
        #expect(throws: TransferError.storage) {
            try TransferDiskFile.publish(ready.content.layout, in: files.folder) { destination in
                try destination.write(Data([42]), at: 0)
                throw TransferError.storage
            }
        }
        #expect(try files.exports().isEmpty)
        try ready.save(in: files.folder)
        #expect(try files.exports() == [files.source.lastPathComponent])
        #expect(try Data(contentsOf: files.destination) == sample)
    }
}
