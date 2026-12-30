// SPDX-License-Identifier: BSD-3-Clause

import Foundation
import Testing
@testable import MumbleFiles

final class TestSecrets: FileSecretStorage, @unchecked Sendable {
    private let lock = NSLock()
    private var records: [String: Data] = [:]
    private var locked = false
    private var rejectNextWrite = false

    func failWrite() { lock.withLock { rejectNextWrite = true } }

    func setLocked(_ value: Bool) { lock.withLock { locked = value } }

    func read(_ account: String) throws -> Data? {
        try lock.withLock {
            guard !locked else { throw TransferError.storage }
            return records[account]
        }
    }

    func insert(_ account: String, value: Data) throws {
        try lock.withLock {
            if rejectNextWrite { rejectNextWrite = false; throw TransferError.storage }
            guard !locked, records[account] == nil else { throw TransferError.storage }
            records[account] = value
        }
    }

    func remove(_ account: String) throws {
        try lock.withLock {
            guard !locked, records.removeValue(forKey: account) != nil else { throw TransferError.storage }
        }
    }
}

@Suite("File identity and contact storage")
struct FileTrustTests {
    @Test func persistentIdentityAndDamagedRecord() throws {
        let records = TestSecrets()
        let first = FileTrust(storage: records)
        let original = try first.identity()
        let next = FileTrust(storage: records)
        let restored = try next.identity()
        let same = restored.fingerprint == original.fingerprint
        #expect(same)
        records.setLocked(true)
        #expect(throws: TransferError.storage) { try next.identity() }
        records.setLocked(false)
        var record = try #require(try records.read("identity"))
        defer { record.erase() }
        try records.remove("identity")
        try records.insert("identity", value: record.dropLast())
        #expect(throws: TransferError.storage) { try next.identity() }
        #expect(try records.read("identity")?.count == record.count - 1)
        try records.remove("identity")
        record[0] ^= 1
        try records.insert("identity", value: record)
        #expect(throws: TransferError.storage) { try next.identity() }
    }

    @Test func failedFirstWriteIsRetryable() throws {
        let records = TestSecrets()
        let trust = FileTrust(storage: records)
        records.failWrite()
        #expect(throws: TransferError.storage) { try trust.identity() }
        #expect(try records.read("identity") == nil)
        _ = try trust.identity()
        #expect(try records.read("identity") != nil)
    }

    @Test func exactServerAndNameAndChangedKey() throws {
        let trust = FileTrust(storage: TestSecrets())
        let server = Data([1])
        let bob = try FileContact(serverCertificate: server, username: "Bob")
        let remote = Suite.random(48)
        #expect(throws: TransferError.rejected) {
            try trust.confirm(remote, for: bob, expected: nil, approved: false)
        }
        #expect(try trust.pin(for: bob) == nil)
        let pin = try trust.confirm(remote, for: bob, expected: nil, approved: true)
        try trust.require(pin, for: bob)
        let unchanged = try trust.confirm(remote, for: bob, expected: pin, approved: false)
        #expect(unchanged == pin)
        #expect(throws: TransferError.changedIdentity) {
            try trust.confirm(Suite.random(48), for: bob, expected: pin, approved: true)
        }
        let another = try FileContact(serverCertificate: Data([2]), username: "Bob")
        let renamed = try FileContact(serverCertificate: server, username: "bob")
        #expect(try trust.pin(for: another) == nil)
        #expect(try trust.pin(for: renamed) == nil)
        #expect(throws: TransferError.unavailable) { try FileContact(serverCertificate: Data(), username: "Bob") }
        #expect(throws: TransferError.unavailable) { try FileContact(serverCertificate: server, username: "") }
    }

    @Test func staleApprovalsAndResets() throws {
        let records = TestSecrets()
        let trust = FileTrust(storage: records)
        let bob = try FileContact(serverCertificate: Data([1]), username: "Bob")
        let key = Suite.random(48)
        let pin = try trust.confirm(key, for: bob, expected: nil, approved: true)
        records.setLocked(true)
        #expect(throws: TransferError.storage) { try trust.pin(for: bob) }
        #expect(throws: TransferError.storage) { try trust.require(pin, for: bob) }
        #expect(throws: TransferError.storage) { try trust.reset(bob, expected: pin) }
        records.setLocked(false)
        try trust.reset(bob, expected: pin)
        #expect(throws: TransferError.changedIdentity) { try trust.require(pin, for: bob) }
        let verified = try trust.confirm(key, for: bob, expected: nil, approved: true)
        #expect(throws: TransferError.changedIdentity) { try trust.reset(bob, expected: pin) }
        #expect(throws: TransferError.changedIdentity) {
            try trust.confirm(key, for: bob, expected: pin, approved: true)
        }
        #expect(throws: TransferError.changedIdentity) {
            try trust.confirm(key, for: bob, expected: nil, approved: true)
        }
        try trust.require(verified, for: bob)
    }
}
