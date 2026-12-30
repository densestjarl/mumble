// SPDX-License-Identifier: BSD-3-Clause

import CFileCrypto
import Foundation
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

enum FileRecordType: UInt8 {
    case m1 = 0x11, m2, m3, m4, manifest, complete, abort, receipt, progress

    func fields(_ frame: Data, count: Int) throws -> Record.Fields {
        guard frame.first == rawValue, frame.count <= Record.maximumSize,
              case .map(let fields) = try Record.decode(frame.dropFirst()), fields.count == count else {
            throw TransferError.invalid
        }
        return fields
    }
}

private typealias EphemeralKey = Curve25519.KeyAgreement.PrivateKey

private func greeting(identity: TransferIdentity, key: EphemeralKey) -> Record.Fields {
    [1: .uint(1), 2: .text(Suite.name), 3: .bytes(Suite.random(32)),
     4: .bytes(key.publicKey.rawRepresentation), 6: .bytes(identity.publicKey)]
}

private struct Greeting {
    let publicKey: Data
    let ephemeral: Curve25519.KeyAgreement.PublicKey

    init(_ fields: Record.Fields, pin: Data?) throws {
        try fields.checkSuite()
        _ = try fields.bytes(3, count: 32)
        publicKey = try fields.bytes(6, count: Int(NC_SIGN_PUBLIC))
        if let pin, TransferIdentity.fingerprint(of: publicKey) != pin { throw TransferError.changedIdentity }
        do {
            ephemeral = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: fields.bytes(4, count: 32))
        } catch {
            throw TransferError.invalid
        }
    }
}

/// The transcript inputs and labels here are the byte-for-byte desktop
/// FileTransferSession protocol. Use CryptoKit or Swift Crypto for every
/// standard primitive and liboqs for the post-quantum operations.
private struct EarlyKeys {
    let prk: SymmetricKey
    let a: SymmetricKey
    let b: SymmetricKey

    init(key: EphemeralKey, peer: Greeting, kem: SymmetricKey, transcript: Data) throws {
        guard let shared = try? key.sharedSecretFromKeyAgreement(with: peer.ephemeral),
              shared.withUnsafeBytes({ $0.reduce(UInt8(0), |) != 0 }) else { throw TransferError.invalid }
        let combined = try Suite.secret(64) { output in
            shared.withUnsafeBytes { output.copyMemory(from: $0.baseAddress!, byteCount: 32) }
            kem.withUnsafeBytes { output.advanced(by: 32).copyMemory(from: $0.baseAddress!, byteCount: 32) }
            return true
        }
        prk = Suite.extract(combined, salt: transcript)
        a = Suite.expand(prk, "ft/finished/a2b", suffix: transcript, size: 48)
        b = Suite.expand(prk, "ft/finished/b2a", suffix: transcript, size: 48)
    }
}

/// Each step consumes its pending state even on failure. A session can
/// only be obtained after both signatures and finished MACs are checked.
final class SendingHandshake {
    private struct Pending {
        let keys: EarlyKeys
        let full: Data
        let peer: Data
    }

    private let identity: TransferIdentity
    private let pin: Data?
    private let m1: Data
    private var key: EphemeralKey?
    private var pending: Pending?

    init(identity: TransferIdentity, pin: Data?) {
        self.identity = identity
        self.pin = pin
        let ephemeral = EphemeralKey()
        key = ephemeral
        m1 = Record.map(greeting(identity: identity, key: ephemeral)).encoded
    }

    var offer: Data { Data([FileRecordType.m1.rawValue]) + m1 }

    /// Only populated after verifying the recipient's M2 signature.
    /// The session still requires an authenticated M4.
    var comparisonNumber: FileSafetyNumber? {
        get throws {
            guard let pending else { return nil }
            return try FileSafetyNumber(local: identity.fingerprint, peer: TransferIdentity.fingerprint(of: pending.peer))
        }
    }

    func answer(_ reply: Data) throws -> Data {
        guard let key else { throw TransferError.invalid }
        self.key = nil
        var fields = try FileRecordType.m2.fields(reply, count: 7)
        let peer = try Greeting(fields, pin: pin)
        let kemKey = try fields.bytes(5, count: Int(NC_KEM_PUBLIC))
        let signature = try fields.bytes(7, count: Int(NC_SIGNATURE))
        fields[7] = nil
        let th1 = Suite.digest(m1, Record.map(fields).encoded)
        try TransferIdentity.verify(signature, hash: th1, context: .handshake, key: peer.publicKey)
        let (cipher, kem) = try EphemeralKEM.encapsulate(to: kemKey)
        let m2 = reply.dropFirst()
        let th = Suite.digest(m1, m2, cipher)
        let keys = try EarlyKeys(key: key, peer: peer, kem: kem, transcript: th)
        let proof = try identity.sign(th, context: .handshake)
        let mac = Data(HMAC<SHA384>.authenticationCode(for: Suite.digest(m1, m2, cipher, proof), using: keys.a))
        pending = Pending(keys: keys, full: Suite.digest(m1, m2, cipher, proof, mac), peer: peer.publicKey)
        let body = Record.map([1: .bytes(cipher), 2: .bytes(proof), 3: .bytes(mac)])
        return Data([FileRecordType.m3.rawValue]) + body.encoded
    }

    func finish(_ response: Data) throws -> FileSession {
        guard let pending else { throw TransferError.invalid }
        self.pending = nil
        let fields = try FileRecordType.m4.fields(response, count: 1)
        let mac = try fields.bytes(1, count: 48)
        guard HMAC<SHA384>.isValidAuthenticationCode(mac, authenticating: pending.full, using: pending.keys.b) else {
            throw TransferError.invalid
        }
        return FileSession(early: pending.keys.prk, full: pending.full, local: identity.fingerprint,
                           peerKey: pending.peer, sender: true)
    }
}

final class ReceivingHandshake {
    private let identity: TransferIdentity
    private let peer: Greeting
    private let m1: Data
    private let m2: Data
    private var secrets: (EphemeralKey, EphemeralKEM)?

    init(offer: Data, identity: TransferIdentity, pin: Data?) throws {
        let fields = try FileRecordType.m1.fields(offer, count: 5)
        peer = try Greeting(fields, pin: pin)
        self.identity = identity
        m1 = offer.dropFirst()
        let key = EphemeralKey()
        let kem = try EphemeralKEM()
        secrets = (key, kem)
        var reply = greeting(identity: identity, key: key)
        reply[5] = .bytes(kem.publicKey)
        let th1 = Suite.digest(m1, Record.map(reply).encoded)
        reply[7] = .bytes(try identity.sign(th1, context: .handshake))
        m2 = Record.map(reply).encoded
    }

    var reply: Data { Data([FileRecordType.m2.rawValue]) + m2 }

    func finish(_ response: Data) throws -> (confirmation: Data, session: FileSession) {
        guard let (key, kem) = secrets else { throw TransferError.invalid }
        secrets = nil
        let fields = try FileRecordType.m3.fields(response, count: 3)
        let cipher = try fields.bytes(1, count: Int(NC_KEM_CIPHER))
        let signature = try fields.bytes(2, count: Int(NC_SIGNATURE))
        let mac = try fields.bytes(3, count: 48)
        let th = Suite.digest(m1, m2, cipher)
        try TransferIdentity.verify(signature, hash: th, context: .handshake, key: peer.publicKey)
        let keys = try EarlyKeys(key: key, peer: peer, kem: kem.decapsulate(cipher), transcript: th)
        let finished = Suite.digest(m1, m2, cipher, signature)
        guard HMAC<SHA384>.isValidAuthenticationCode(mac, authenticating: finished, using: keys.a) else {
            throw TransferError.invalid
        }
        let full = Suite.digest(m1, m2, cipher, signature, mac)
        let proof = Data(HMAC<SHA384>.authenticationCode(for: full, using: keys.b))
        let m4 = Data([FileRecordType.m4.rawValue]) + Record.map([1: .bytes(proof)]).encoded
        return (m4, FileSession(early: keys.prk, full: full, local: identity.fingerprint,
                                peerKey: peer.publicKey, sender: false))
    }
}

final class FileSession {
    let senderFingerprint: Data
    let receiverFingerprint: Data
    let peerKey: Data
    var peerFingerprint: Data { TransferIdentity.fingerprint(of: peerKey) }
    private let prk: SymmetricKey

    private struct Traffic {
        let key: SymmetricKey
        let prefix: Data
        var sequence: UInt64 = 0

        init(_ prk: SymmetricKey, label: String, full: Data) {
            let secret = Suite.expand(prk, label, suffix: full, size: 48)
            key = Suite.expand(secret, "ft/control-key")
            prefix = Suite.expand(secret, "ft/control-nonce", size: 4).withUnsafeBytes { Data($0) }
        }
    }

    private var outgoing: Traffic
    private var incoming: Traffic

    fileprivate init(early: SymmetricKey, full: Data, local: Data, peerKey: Data, sender: Bool) {
        self.peerKey = peerKey
        let peer = TransferIdentity.fingerprint(of: peerKey)
        senderFingerprint = sender ? local : peer
        receiverFingerprint = sender ? peer : local
        prk = Suite.extract(early, salt: full)
        let a = Traffic(prk, label: "ft/traffic/a2b", full: full)
        let b = Traffic(prk, label: "ft/traffic/b2a", full: full)
        outgoing = sender ? a : b
        incoming = sender ? b : a
    }

    func wrappingKey(for id: Data) -> SymmetricKey {
        Suite.expand(prk, "ft/filekey-session-wrap/", suffix: id + senderFingerprint + receiverFingerprint)
    }

    func seal(_ type: FileRecordType, _ record: Record) throws -> Data {
        let body = record.encoded
        guard type.rawValue >= FileRecordType.manifest.rawValue, outgoing.sequence < .max,
              body.count <= Record.maximumSize - 25 else { throw TransferError.invalid }
        let sequence = Data.bigEndian(outgoing.sequence)
        let header = Data([type.rawValue]) + sequence
        let sealed = try Suite.seal(body, key: outgoing.key, nonce: outgoing.prefix + sequence, aad: header)
        outgoing.sequence += 1
        return header + sealed
    }

    func open(_ frame: Data) throws -> (FileRecordType, Record) {
        guard (26...Record.maximumSize).contains(frame.count), incoming.sequence < .max,
              let byte = frame.first, let type = FileRecordType(rawValue: byte),
              byte >= FileRecordType.manifest.rawValue else { throw TransferError.invalid }
        let sequence = Data.bigEndian(incoming.sequence)
        let header = Data([byte]) + sequence
        guard frame.starts(with: header) else { throw TransferError.invalid }
        let data = try Suite.open(frame.dropFirst(9), key: incoming.key, nonce: incoming.prefix + sequence, aad: header)
        let body = try Record.decode(data)
        incoming.sequence += 1
        return (type, body)
    }
}
