// SPDX-License-Identifier: BSD-3-Clause

import CFileCrypto
import Foundation
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
#if canImport(Security)
import Security
#endif

/// The account identifier, including the exact UTF-8 username, stays local
/// and does not depend on transient sessions, channels or server nicknames.
struct FileContact: Sendable, Equatable {
    fileprivate let account: String

    init(serverCertificate: Data, username: String) throws {
        guard !serverCertificate.isEmpty, !username.isEmpty, username.utf8.count <= 1024 else {
            throw TransferError.unavailable
        }
        let server = Data(SHA256.hash(data: serverCertificate))
        account = "pin." + Suite.digest(server, Data(username.utf8)).base64EncodedString()
    }
}

struct FilePin: Sendable, Equatable {
    let fingerprint: Data
    // A reset followed by re-verification of the same public key must
    // invalidate any remaining approval, reset or save requests.
    fileprivate let revision: Data
    fileprivate var record: Data { fingerprint + revision }
}

/// The implementation must distinguish an absent record from a locked or
/// damaged store. Inserts are exclusive and must never replace a known key.
protocol FileSecretStorage: Sendable {
    func read(_ account: String) throws -> Data?
    func insert(_ account: String, value: Data) throws
    func remove(_ account: String) throws
}

/// All connections in the app share the same instance. Keychain changes
/// and compare-before-delete run under a single lock, without suspension.
final class FileTrust: Sendable {
    #if canImport(Security)
    static let device = FileTrust(storage: DeviceSecrets())
    #endif

    private let storage: any FileSecretStorage
    private let lock = NSLock()

    init(storage: any FileSecretStorage) {
        self.storage = storage
    }

    func identity() throws -> TransferIdentity {
        try lock.withLock {
            // One SecItemAdd is the commit point. A crash or device lock
            // cannot leave the public and private halves out of sync.
            let account = "identity"
            let split = Int(NC_SIGN_PUBLIC)
            if var record = try storage.read(account) {
                defer { record.erase() }
                guard record.count == split + Int(NC_SIGN_SECRET) else { throw TransferError.storage }
                let key = Data(record.prefix(split))
                let secret = SymmetricKey(data: record.dropFirst(split))
                do {
                    return try TransferIdentity(publicKey: key, secret: secret)
                } catch {
                    throw TransferError.storage
                }
            }
            let created = try TransferIdentity()
            var record = created.publicKey
            defer { record.erase() }
            created.secret.withUnsafeBytes { record.append(contentsOf: $0) }
            try storage.insert(account, value: record)
            return created
        }
    }

    private func lookup(_ contact: FileContact) throws -> FilePin? {
        guard let data = try storage.read(contact.account) else { return nil }
        guard data.count == 64 else { throw TransferError.storage }
        return FilePin(fingerprint: data.prefix(48), revision: data.suffix(16))
    }

    func pin(for contact: FileContact) throws -> FilePin? {
        try lock.withLock { try lookup(contact) }
    }

    func require(_ expected: FilePin, for contact: FileContact) throws {
        guard try pin(for: contact) == expected else { throw TransferError.changedIdentity }
    }

    /// Called only for an authenticated M4 or signed manifest. A first
    /// contact additionally needs explicit out-of-band approval.
    func confirm(_ fingerprint: Data, for contact: FileContact, expected: FilePin?,
                 approved: Bool) throws -> FilePin {
        try lock.withLock {
            guard fingerprint.count == 48 else { throw TransferError.invalid }
            guard try lookup(contact) == expected else { throw TransferError.changedIdentity }
            if let expected {
                guard expected.fingerprint == fingerprint else { throw TransferError.changedIdentity }
                return expected
            }
            guard approved else { throw TransferError.rejected }
            let pin = FilePin(fingerprint: fingerprint, revision: Suite.random(16))
            try storage.insert(contact.account, value: pin.record)
            return pin
        }
    }

    func reset(_ contact: FileContact, expected: FilePin) throws {
        try lock.withLock {
            guard try lookup(contact) == expected else { throw TransferError.changedIdentity }
            try storage.remove(contact.account)
        }
    }
}

#if canImport(Security)
struct DeviceSecrets: FileSecretStorage {
    private let service: String

    init(service: String = "NobleChat.FileTransfers.v1") {
        self.service = service
    }

    private func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account,
         kSecUseDataProtectionKeychain as String: true]
    }

    func read(_ account: String) throws -> Data? {
        var attributes = query(account)
        attributes[kSecReturnData as String] = true
        attributes[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(attributes as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let value = result as? Data else { throw TransferError.storage }
        return value
    }

    func insert(_ account: String, value: Data) throws {
        var attributes = query(account)
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        attributes[kSecValueData as String] = value
        guard SecItemAdd(attributes as CFDictionary, nil) == errSecSuccess else { throw TransferError.storage }
    }

    func remove(_ account: String) throws {
        guard SecItemDelete(query(account) as CFDictionary) == errSecSuccess else { throw TransferError.storage }
    }
}
#endif
