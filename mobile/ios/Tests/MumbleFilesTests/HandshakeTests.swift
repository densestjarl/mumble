// SPDX-License-Identifier: BSD-3-Clause

import Foundation
import Testing
@testable import MumbleFiles

func makeSessions(sender: TransferIdentity, receiver: TransferIdentity) throws -> (FileSession, FileSession) {
    let a = SendingHandshake(identity: sender, pin: receiver.fingerprint)
    let b = try ReceivingHandshake(offer: a.offer, identity: receiver, pin: sender.fingerprint)
    let (confirmation, incoming) = try b.finish(a.answer(b.reply))
    return (try a.finish(confirmation), incoming)
}

@Suite("Desktop file records")
struct HandshakeTests {
    @Test func canonicalRecords() throws {
        let record = Record.map([1: .uint(23), 2: .bytes(Data([1, 2])), 3: .map([1: .bool(true)])])
        let bytes = Data([0xa3, 1, 23, 2, 0x42, 1, 2, 3, 0xa1, 1, 0xf5])
        #expect(record.encoded == bytes)
        #expect(try Record.decode(bytes) == record)
        for value: UInt64 in [0, 23, 24, 255, 256, 65535, 65536, 0xffff_ffff, UInt64.max] {
            #expect(try Record.decode(Record.uint(value).encoded) == .uint(value))
        }
        let invalid: [[UInt8]] = [
            [], [0x18, 1], [0xbf, 0xff], [0xa2, 1, 1, 1, 2], [0xa2, 2, 1, 1, 2], [0x61, 0xff],
            [0xa1, 1, 0xa1, 1, 0xa1, 1, 1], [0x43, 0], [0xa0, 0], [0x81, 1], [0xf6],
            [0x5b] + Array(repeating: 0xff, count: 8),
        ]
        for sample in invalid {
            #expect(throws: TransferError.invalid) { try Record.decode(Data(sample)) }
        }
    }

    @Test func sequencedDirectionalRecords() throws {
        let alice = try TransferIdentity()
        let bob = try TransferIdentity()
        let (sender, receiver) = try makeSessions(sender: alice, receiver: bob)
        let id = Suite.random(16)
        let frame = try sender.seal(.complete, .map([:]))
        let next = try sender.seal(.abort, .map([:]))
        #expect(throws: TransferError.invalid) { try receiver.open(next) }
        #expect(throws: TransferError.invalid) { try receiver.open(frame.dropLast()) }
        #expect(throws: TransferError.invalid) { try sender.open(frame) }
        let (kind, body) = try receiver.open(frame)
        #expect(kind == .complete)
        #expect(body == .map([:]))
        #expect(throws: TransferError.invalid) { try receiver.open(frame) }
        #expect(try receiver.open(next).0 == .abort)
        let receipt = try receiver.seal(.receipt, .bytes(id))
        #expect(try sender.open(receipt).1 == .bytes(id))
        let shared = sender.wrappingKey(for: id) == receiver.wrappingKey(for: id)
        #expect(shared)
    }

    @Test func changedPinsAndInvalidConfirmationsFailClosed() throws {
        let alice = try TransferIdentity()
        let bob = try TransferIdentity()
        let wrong = try TransferIdentity().fingerprint
        let a = SendingHandshake(identity: alice, pin: nil)
        #expect(throws: TransferError.changedIdentity) {
            try ReceivingHandshake(offer: a.offer, identity: bob, pin: wrong)
        }
        let b = try ReceivingHandshake(offer: a.offer, identity: bob, pin: nil)
        let stale = SendingHandshake(identity: alice, pin: wrong)
        #expect(throws: TransferError.changedIdentity) { try stale.answer(b.reply) }
        let response = try a.answer(b.reply)
        let (confirmation, _) = try b.finish(response)
        #expect(throws: TransferError.invalid) { try b.finish(response) }
        var changed = confirmation
        changed[changed.endIndex - 1] ^= 1
        #expect(throws: TransferError.invalid) { try a.finish(changed) }
        #expect(throws: TransferError.invalid) { try a.finish(confirmation) }
    }

    @Test func sameNumberAndQRForBothParticipants() throws {
        let a = Suite.random(48)
        let b = Suite.random(48)
        let first = try FileSafetyNumber(local: a, peer: b)
        let second = try FileSafetyNumber(local: b, peer: a)
        #expect(first == second)
        #expect(first.digits.count == 71)
        #expect(first.digits.split(separator: " ").allSatisfy { $0.count == 5 })
        guard case .map(let payload) = try Record.decode(first.qrPayload) else {
            Issue.record("Missing QR payload")
            return
        }
        try payload.checkSuite()
        #expect(try payload.bytes(5, count: 48).count == 48)
    }
}
