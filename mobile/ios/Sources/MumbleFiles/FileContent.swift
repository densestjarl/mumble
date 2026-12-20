// SPDX-License-Identifier: BSD-3-Clause

import Foundation
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

struct FileLayout: Equatable, Sendable {
    static let mobileLimit = 256 * 1024 * 1024
    static let chunkSizes = (16 * 1024)...(1024 * 1024)
    let name: String
    let mime: String
    let size: Int
    let chunkSize: Int
    var count: Int { 1 + (size - 1) / chunkSize }
    var wireSize: Int { size + 16 * count }

    /// Preserve signed names exactly on the wire. Suggest a visible, single
    /// component for exports, including desktop dotfiles and timestamps.
    var suggestedName: String {
        let trim = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "."))
        let clean = name.trimmingCharacters(in: trim).replacingOccurrences(of: ":", with: "-")
        return clean.isEmpty ? "Download" : clean
    }

    /// 'limit' is the effective local plaintext limit, after converting
    /// the server's unlimited sentinel and accounting for chunk tags.
    init(name: String, mime: String, size: Int, chunkSize: Int, limit: Int) throws {
        guard !name.isEmpty, name.utf8.count <= 255, name != ".", name != "..",
              !name.unicodeScalars.contains(where: {
                  $0.properties.generalCategory == .control || $0.properties.isBidiControl
                    || CharacterSet.newlines.contains($0) || $0 == "/" || $0 == "\\"
              }) else { throw TransferError.unsafeName }
        guard mime.utf8.count <= 255, mime.utf8.allSatisfy({ (32..<127).contains($0) }),
              Self.chunkSizes.contains(chunkSize), size > 0 else { throw TransferError.invalid }
        guard size <= min(limit, Self.mobileLimit) else { throw TransferError.tooLarge }
        self.name = name
        self.mime = mime
        self.size = size
        self.chunkSize = chunkSize
    }

    func length(at index: Int) throws -> Int {
        guard (0..<count).contains(index) else { throw TransferError.invalid }
        return min(chunkSize, size - index * chunkSize)
    }
}

/// Recipient-independent fields signed by the sender and bound into every chunk.
/// The local cap bounds the tree to at most 16,384 leaves.
struct FileContent: Equatable, Sendable {
    let id: Data
    let sender: Data
    let layout: FileLayout
    let root: Data
    let passwordMode: Bool

    init(id: Data, sender: Data, layout: FileLayout, root: Data, passwordMode: Bool) throws {
        guard id.count == 16, sender.count == 48, root.count == 48 else { throw TransferError.invalid }
        self.id = id
        self.sender = sender
        self.layout = layout
        self.root = root
        self.passwordMode = passwordMode
    }

    var fields: Record.Fields {
        [1: .uint(1), 2: .text(Suite.name), 3: .bytes(id), 4: .bytes(sender),
         6: .text(layout.name), 7: .text(layout.mime), 8: .uint(UInt64(layout.size)),
         9: .uint(UInt64(layout.chunkSize)), 10: .uint(UInt64(layout.count)),
         11: .bytes(root), 12: .bool(passwordMode)]
    }

    static func merkleRoot(hashes: [Data]) throws -> Data {
        guard !hashes.isEmpty, hashes.count <= FileLayout.mobileLimit / FileLayout.chunkSizes.lowerBound,
              hashes.allSatisfy({ $0.count == 48 }) else { throw TransferError.invalid }
        var level = hashes.map { Suite.digest(Data([0]), $0) }
        while level.count > 1 {
            try Task.checkCancellation()
            level = stride(from: 0, to: level.count, by: 2).map { index in
                Suite.digest(Data([1]), level[index], level[min(index + 1, level.count - 1)])
            }
        }
        return level[0]
    }
}

struct FileCipher: Sendable {
    let content: FileContent
    let key: SymmetricKey
    private let prefix: Data
    private let digest: Data

    init(_ content: FileContent, key: SymmetricKey = SymmetricKey(size: .bits256)) {
        self.content = content
        self.key = key
        prefix = Suite.expand(key, "ft/chunk-nonce/", suffix: content.id, size: 4).withUnsafeBytes { Data($0) }
        digest = Suite.digest(Record.map(content.fields).encoded)
    }

    private func parameters(at index: Int, length: Int) throws -> (nonce: Data, aad: Data) {
        guard try content.layout.length(at: index) == length else { throw TransferError.invalid }
        let aad = Record.map([1: .bytes(content.id), 2: .bytes(digest), 3: .uint(UInt64(index)),
                              4: .uint(UInt64(content.layout.count)), 5: .uint(UInt64(length)), 6: .text(Suite.name)])
        return (prefix + Data.bigEndian(UInt64(index)), aad.encoded)
    }

    func seal(_ bytes: Data, at index: Int) throws -> Data {
        let (nonce, aad) = try parameters(at: index, length: bytes.count)
        return try Suite.seal(bytes, key: key, nonce: nonce, aad: aad)
    }

    func open(_ bytes: Data, at index: Int) throws -> Data {
        let (nonce, aad) = try parameters(at: index, length: bytes.count - 16)
        return try Suite.open(bytes, key: key, nonce: nonce, aad: aad)
    }
}
