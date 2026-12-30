// SPDX-License-Identifier: BSD-3-Clause

import CFileCrypto
import Foundation
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

public struct FilePassword: Sendable {
    fileprivate let value: SymmetricKey

    public static func accepts(_ text: String) -> Bool {
        (8...1024).contains(text.utf8.count)
    }

    public init(_ text: String) throws {
        guard Self.accepts(text) else { throw TransferError.invalid }
        var bytes = Data(text.utf8)
        defer { bytes.erase() }
        value = SymmetricKey(data: bytes)
    }
}

/// Always derive the optional outer layer locally. Validate all work factors
/// before calling Argon2, including the stricter mobile memory ceiling.
private struct PasswordLayer: Sendable {
    let time: UInt32
    let memory: UInt32
    let lanes: UInt32
    let salt: Data

    init() {
        time = 3
        memory = 256 * 1024
        lanes = 1
        salt = Suite.random(32)
    }

    init(_ fields: Record.Fields) throws {
        guard case .map(let params) = fields[13], params.count == 3,
              let t = UInt32(exactly: try params.number(1)), (3...10).contains(t),
              let m = UInt32(exactly: try params.number(2)), (65536...262144).contains(m),
              let p = UInt32(exactly: try params.number(3)), (1...4).contains(p)
        else { throw TransferError.invalid }
        (time, memory, lanes) = (t, m, p)
        salt = try fields.bytes(14, count: 32)
    }

    var parameters: Record {
        .map([1: .uint(UInt64(time)), 2: .uint(UInt64(memory)), 3: .uint(UInt64(lanes))])
    }

    func derive(_ password: FilePassword, suffix: Data) throws -> SymmetricKey {
        try Task.checkCancellation()
        let raw = try Suite.secret(32) { output in
            password.value.withUnsafeBytes { input in
                salt.withUnsafeBytes { salt in
                    nc_argon2id(output, input.baseAddress, input.count, salt.baseAddress, memory, time, lanes)
                }
            }
        }
        try Task.checkCancellation()
        return Suite.expand(raw, "ft/filekey-pw-wrap/", suffix: suffix)
    }
}

private struct KeyEnvelope: Sendable {
    let id: Data
    let sender: Data
    let recipient: Data
    let sessionKey: SymmetricKey
    let outer: PasswordLayer?

    init(id: Data, session: FileSession, outer: PasswordLayer?) {
        self.id = id
        sender = session.senderFingerprint
        recipient = session.receiverFingerprint
        sessionKey = session.wrappingKey(for: id)
        self.outer = outer
    }

    private var fields: Record.Fields {
        [1: .bytes(id), 2: .bool(outer != nil), 3: .text(Suite.name), 4: .bytes(sender), 5: .bytes(recipient)]
    }

    private func transform(_ bytes: Data, key: SymmetricKey, label: String, fields: Record.Fields,
                           sealing: Bool) throws -> Data {
        let nonce = Suite.expand(key, label, size: 12).withUnsafeBytes { Data($0) }
        let aad = Record.map(fields).encoded
        if sealing { return try Suite.seal(bytes, key: key, nonce: nonce, aad: aad) }
        return try Suite.open(bytes, key: key, nonce: nonce, aad: aad)
    }

    private func passwordLayer(_ bytes: Data, password: FilePassword?, sealing: Bool) throws -> Data {
        guard let outer, let password else {
            guard outer == nil, password == nil else { throw TransferError.invalid }
            return bytes
        }
        let key = try outer.derive(password, suffix: id + sender + recipient)
        var aad = fields
        aad[6] = outer.parameters
        aad[7] = .bytes(outer.salt)
        return try transform(bytes, key: key, label: "ft/wrap-nonce-2", fields: aad, sealing: sealing)
    }

    func wrap(_ key: SymmetricKey, password: FilePassword?) throws -> Data {
        var bytes = key.withUnsafeBytes { Data($0) }
        defer { bytes.erase() }
        let inner = try transform(bytes, key: sessionKey, label: "ft/wrap-nonce-1", fields: fields, sealing: true)
        return try passwordLayer(inner, password: password, sealing: true)
    }

    func unwrap(_ bytes: Data, password: FilePassword?) throws -> SymmetricKey {
        let inner = try passwordLayer(bytes, password: password, sealing: false)
        var raw = try transform(inner, key: sessionKey, label: "ft/wrap-nonce-1", fields: fields, sealing: false)
        defer { raw.erase() }
        return SymmetricKey(data: raw)
    }
}

extension FileCipher {
    func manifest(for session: FileSession, identity: TransferIdentity, password: FilePassword?) throws -> Record {
        try ManifestBuilder(self, for: session, identity: identity).sign(password: password)
    }
}

/// Immutable inputs for the background worker. Session counters stay
/// isolated to the transfer actor during password processing.
struct ManifestBuilder: Sendable {
    private let identity: TransferIdentity
    private let file: FileCipher
    private let envelope: KeyEnvelope

    init(_ file: FileCipher, for session: FileSession, identity: TransferIdentity) throws {
        let content = file.content
        guard identity.fingerprint == session.senderFingerprint, identity.fingerprint == content.sender else {
            throw TransferError.invalid
        }
        self.file = file
        self.identity = identity
        envelope = KeyEnvelope(id: content.id, session: session, outer: content.passwordMode ? PasswordLayer() : nil)
    }

    func sign(password: FilePassword?) throws -> Record {
        guard file.content.passwordMode == (password != nil) else { throw TransferError.invalid }
        let outer = envelope.outer
        var fields = file.content.fields
        fields[5] = .bytes(envelope.recipient)
        if let outer {
            fields[13] = outer.parameters
            fields[14] = .bytes(outer.salt)
        }
        fields[15] = .bytes(try envelope.wrap(file.key, password: password))
        fields[16] = .uint(UInt64(max(0, Date().timeIntervalSince1970)))
        let hash = Suite.digest(Record.map(fields).encoded)
        fields[17] = .bytes(try identity.sign(hash, context: .manifest))
        return .map(fields)
    }
}

/// Reconstruct the signed document before any allocation based on file size,
/// password prompt or disk write. This value holds no mutable session state.
struct VerifiedManifest: Sendable {
    let content: FileContent
    private let envelope: KeyEnvelope
    private let wrapped: Data

    init(_ record: Record, from session: FileSession, limit: Int) throws {
        guard case .map(var fields) = record,
              case .bool(let protected) = fields[12], fields.count == (protected ? 17 : 15),
              fields[4] == .bytes(session.senderFingerprint), fields[5] == .bytes(session.receiverFingerprint),
              session.peerFingerprint == session.senderFingerprint,
              case .text(let name) = fields[6], case .text(let mime) = fields[7],
              let size = Int(exactly: try fields.number(8)), let chunk = Int(exactly: try fields.number(9)),
              case .uint = fields[16] else { throw TransferError.invalid }
        try fields.checkSuite()
        let signature = try fields.bytes(17, count: Int(NC_SIGNATURE))
        fields[17] = nil
        try TransferIdentity.verify(signature, hash: Suite.digest(Record.map(fields).encoded),
                                    context: .manifest, key: session.peerKey)
        let layout = try FileLayout(name: name, mime: mime, size: size, chunkSize: chunk, limit: limit)
        guard try fields.number(10) == UInt64(layout.count) else { throw TransferError.invalid }
        content = try FileContent(id: fields.bytes(3, count: 16), sender: session.senderFingerprint,
                                  layout: layout, root: fields.bytes(11, count: 48), passwordMode: protected)
        wrapped = try fields.bytes(15, count: protected ? 64 : 48)
        envelope = try KeyEnvelope(id: content.id, session: session, outer: protected ? PasswordLayer(fields) : nil)
    }

    func unlock(password: FilePassword? = nil) throws -> FileCipher {
        try FileCipher(content, key: envelope.unwrap(wrapped, password: password))
    }
}
