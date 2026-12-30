// SPDX-License-Identifier: BSD-3-Clause

import Foundation

/// Hash the selected descriptor, then check the same bytes on the sealing
/// pass. Subsequent relay retries only read the cached, authenticated record.
struct FileSnapshot: Sendable {
    private let file: TransferDiskFile
    private let layout: FileLayout
    private let hashes: [Data]

    init(url: URL, mime: String, chunkSize: Int, limit: Int, name: String? = nil) throws {
        let (source, size) = try TransferDiskFile.source(url)
        let layout = try FileLayout(name: name ?? url.lastPathComponent, mime: mime, size: size,
                                    chunkSize: chunkSize, limit: limit)
        self.file = source
        self.layout = layout
        hashes = try (0..<layout.count).map { index in
            try Task.checkCancellation()
            var plain = try source.read(at: index * layout.chunkSize, count: layout.length(at: index),
                                        shortRead: .sourceChanged)
            defer { plain.erase() }
            return Suite.digest(plain)
        }
    }

    func seal(sender: Data, protected: Bool) throws -> OutgoingFile {
        guard try file.size() == layout.size else { throw TransferError.sourceChanged }
        let content = try FileContent(id: Suite.random(16), sender: sender, layout: layout,
                                      root: FileContent.merkleRoot(hashes: hashes), passwordMode: protected)
        let cipher = FileCipher(content)
        let spool = try TransferDiskFile.spool()
        for index in 0..<layout.count {
            try Task.checkCancellation()
            var plain = try file.read(at: index * layout.chunkSize, count: layout.length(at: index),
                                        shortRead: .sourceChanged)
            defer { plain.erase() }
            guard Suite.digest(plain) == hashes[index] else { throw TransferError.sourceChanged }
            try spool.write(cipher.seal(plain, at: index), at: index * (layout.chunkSize + 16))
        }
        guard try file.size() == layout.size else { throw TransferError.sourceChanged }
        return OutgoingFile(cipher: cipher, spool: spool)
    }
}

struct OutgoingFile: Sendable {
    let cipher: FileCipher
    fileprivate let spool: TransferDiskFile

    func chunk(at index: Int) throws -> Data {
        let layout = cipher.content.layout
        let size = try layout.length(at: index)
        return try spool.read(at: index * (layout.chunkSize + 16), count: size + 16)
    }
}

/// Single-owner writer for an authenticated manifest. The bitmap and
/// signed lengths bound disk use even while waiting for a password.
final class IncomingFile {
    let manifest: VerifiedManifest
    private let spool: TransferDiskFile
    private var present: [Bool]
    private(set) var received = 0
    var complete: Bool { received == manifest.content.layout.size }

    init(manifest: VerifiedManifest) throws {
        self.manifest = manifest
        spool = try TransferDiskFile.spool()
        present = [Bool](repeating: false, count: manifest.content.layout.count)
    }

    func append(id: Data, index: UInt64, count: UInt64, data: Data) throws {
        let content = manifest.content
        let layout = content.layout
        guard content.id == id, count == UInt64(layout.count), index < count,
              !present[Int(index)] else { throw TransferError.invalid }
        let length = try layout.length(at: Int(index))
        guard data.count == length + 16 else { throw TransferError.invalid }
        try spool.write(data, at: Int(index) * (layout.chunkSize + 16))
        present[Int(index)] = true
        received += length
    }

    /// No new index can be written once a reader has been returned.
    func completed() throws -> SealedFile {
        guard complete else { throw TransferError.invalid }
        return SealedFile(content: manifest.content, spool: spool)
    }
}

struct SealedFile: Sendable {
    let content: FileContent
    fileprivate let spool: TransferDiskFile

    /// Only this successful transition authorizes a receipt. Unwrapping a
    /// password, receiving the last chunk or CTL_COMPLETE alone cannot.
    func verify(using cipher: FileCipher) throws -> ReadyFile {
        guard content == cipher.content else { throw TransferError.invalid }
        try read(using: cipher, destination: nil)
        return ReadyFile(sealed: self, cipher: cipher)
    }

    fileprivate func read(using cipher: FileCipher, destination: TransferDiskFile?) throws {
        let layout = content.layout
        var hashes = [Data]()
        hashes.reserveCapacity(layout.count)
        for index in 0..<layout.count {
            try Task.checkCancellation()
            let data = try spool.read(at: index * (layout.chunkSize + 16), count: layout.length(at: index) + 16)
            var plain = try cipher.open(data, at: index)
            defer { plain.erase() }
            hashes.append(Suite.digest(plain))
            try destination?.write(plain, at: index * layout.chunkSize)
        }
        guard try FileContent.merkleRoot(hashes: hashes) == content.root else { throw TransferError.invalid }
        try Task.checkCancellation()
    }
}

struct ReadyFile: Sendable {
    fileprivate let sealed: SealedFile
    fileprivate let cipher: FileCipher
    var content: FileContent { sealed.content }

    /// Called only after a local save request and a fresh trust check.
    /// Re-authenticate each chunk as it leaves the encrypted spool.
    func save(in directory: URL, as name: String? = nil) throws {
        let original = content.layout
        let layout = try FileLayout(name: name ?? original.suggestedName, mime: original.mime, size: original.size,
                                    chunkSize: original.chunkSize, limit: original.size)
        guard layout.name == layout.suggestedName else { throw TransferError.unsafeName }
        try TransferDiskFile.publish(layout, in: directory) { destination in
            try sealed.read(using: cipher, destination: destination)
        }
    }
}
