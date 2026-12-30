// SPDX-License-Identifier: BSD-3-Clause

import CFileCrypto
import Foundation
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

public enum TransferError: Error, Equatable, Sendable {
    case invalid
    case changedIdentity
    case unavailable
    case tooLarge
    case unsafeName
    case busy
    case timedOut
    case rejected
    case storage
    case alreadyExists
    case sourceChanged
}

enum Suite {
    static let name = "SUITE-PQ-HM-V1"

    static func random(_ count: Int) -> Data {
        SymmetricKey(size: .init(bitCount: count * 8)).withUnsafeBytes { Data($0) }
    }

    static func digest(_ parts: Data...) -> Data {
        var hash = SHA384()
        for part in parts { hash.update(data: part) }
        return Data(hash.finalize())
    }

    static func expand(_ key: SymmetricKey, _ label: String, suffix: Data = Data(), size: Int = 32) -> SymmetricKey {
        HKDF<SHA384>.expand(pseudoRandomKey: key, info: Data(label.utf8) + suffix, outputByteCount: size)
    }

    static func extract(_ key: SymmetricKey, salt: Data) -> SymmetricKey {
        let prk = HKDF<SHA384>.extract(inputKeyMaterial: key, salt: salt)
        return prk.withUnsafeBytes { SymmetricKey(data: $0) }
    }

    static func seal(_ plaintext: Data, key: SymmetricKey, nonce: Data, aad: Data) throws -> Data {
        do {
            let box = try AES.GCM.seal(plaintext, using: key, nonce: AES.GCM.Nonce(data: nonce), authenticating: aad)
            return box.ciphertext + box.tag
        } catch {
            throw TransferError.invalid
        }
    }

    static func open(_ bytes: Data, key: SymmetricKey, nonce: Data, aad: Data) throws -> Data {
        guard bytes.count >= 16 else { throw TransferError.invalid }
        do {
            let box = try AES.GCM.SealedBox(nonce: AES.GCM.Nonce(data: nonce),
                                            ciphertext: bytes.dropLast(16), tag: bytes.suffix(16))
            return try AES.GCM.open(box, using: key, authenticating: aad)
        } catch {
            throw TransferError.invalid
        }
    }

    /// Copy native-library output into CryptoKit's managed secret storage.
    /// Wipe the temporary buffer on both success and failure.
    static func secret(_ count: Int, fill: (UnsafeMutableRawPointer) -> Bool) throws -> SymmetricKey {
        let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: count, alignment: 16)
        defer {
            nc_erase(storage.baseAddress, count)
            storage.deallocate()
        }
        guard let address = storage.baseAddress, fill(address) else { throw TransferError.invalid }
        return SymmetricKey(data: storage)
    }
}

extension Data {
    mutating func erase() {
        withUnsafeMutableBytes { nc_erase($0.baseAddress, $0.count) }
        removeAll(keepingCapacity: false)
    }

    static func bigEndian<T: FixedWidthInteger>(_ number: T) -> Data {
        Swift.withUnsafeBytes(of: number.bigEndian) { Data($0) }
    }
}

enum SignatureContext: String {
    case handshake = "ft/handshake-v1"
    case manifest = "ft/manifest-v1"
}

struct TransferIdentity: Sendable {
    let publicKey: Data
    let secret: SymmetricKey

    var fingerprint: Data { Self.fingerprint(of: publicKey) }
    static func fingerprint(of key: Data) -> Data {
        Suite.digest(Data("PQShield-fingerprint-v1".utf8), Data(Suite.name.utf8), key)
    }

    init() throws {
        var key = Data(count: Int(NC_SIGN_PUBLIC))
        secret = try Suite.secret(Int(NC_SIGN_SECRET)) { sk in
            key.withUnsafeMutableBytes { nc_sign_keys($0.baseAddress, sk) }
        }
        publicKey = key
    }

    init(publicKey: Data, secret: SymmetricKey) throws {
        guard publicKey.count == NC_SIGN_PUBLIC, secret.bitCount == Int(NC_SIGN_SECRET) * 8 else {
            throw TransferError.invalid
        }
        self.publicKey = publicKey
        self.secret = secret
        // Verify a restored pair before advertising support.
        let challenge = Suite.random(48)
        try Self.verify(sign(challenge, context: .handshake), hash: challenge, context: .handshake, key: publicKey)
    }

    func sign(_ hash: Data, context: SignatureContext) throws -> Data {
        guard hash.count == 48 else { throw TransferError.invalid }
        var signature = Data(count: Int(NC_SIGNATURE))
        let signed = signature.withUnsafeMutableBytes { output in
            hash.withUnsafeBytes { digest in
                Data(context.rawValue.utf8).withUnsafeBytes { label in
                    secret.withUnsafeBytes { key in
                        nc_sign(output.baseAddress, digest.baseAddress, label.baseAddress, label.count, key.baseAddress)
                    }
                }
            }
        }
        guard signed else { throw TransferError.invalid }
        return signature
    }

    static func verify(_ signature: Data, hash: Data, context: SignatureContext, key: Data) throws {
        guard signature.count == NC_SIGNATURE, key.count == NC_SIGN_PUBLIC, hash.count == 48 else {
            throw TransferError.invalid
        }
        let valid = signature.withUnsafeBytes { sig in
            hash.withUnsafeBytes { digest in
                Data(context.rawValue.utf8).withUnsafeBytes { label in
                    key.withUnsafeBytes { pk in
                        nc_verify(sig.baseAddress, digest.baseAddress, label.baseAddress, label.count, pk.baseAddress)
                    }
                }
            }
        }
        guard valid else { throw TransferError.invalid }
    }
}

struct EphemeralKEM {
    let publicKey: Data
    private let secret: SymmetricKey

    init() throws {
        var key = Data(count: Int(NC_KEM_PUBLIC))
        secret = try Suite.secret(Int(NC_KEM_SECRET)) { sk in
            key.withUnsafeMutableBytes { nc_kem_keys($0.baseAddress, sk) }
        }
        publicKey = key
    }

    static func encapsulate(to key: Data) throws -> (ciphertext: Data, shared: SymmetricKey) {
        guard key.count == NC_KEM_PUBLIC else { throw TransferError.invalid }
        var ciphertext = Data(count: Int(NC_KEM_CIPHER))
        let shared = try Suite.secret(Int(NC_KEM_SHARED)) { output in
            ciphertext.withUnsafeMutableBytes { cipher in
                key.withUnsafeBytes { nc_encapsulate(cipher.baseAddress, output, $0.baseAddress) }
            }
        }
        return (ciphertext, shared)
    }

    func decapsulate(_ ciphertext: Data) throws -> SymmetricKey {
        guard ciphertext.count == NC_KEM_CIPHER else { throw TransferError.invalid }
        return try Suite.secret(Int(NC_KEM_SHARED)) { output in
            ciphertext.withUnsafeBytes { cipher in
                secret.withUnsafeBytes { nc_decapsulate(output, cipher.baseAddress, $0.baseAddress) }
            }
        }
    }
}
