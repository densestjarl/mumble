// SPDX-License-Identifier: BSD-3-Clause

import Foundation
import Testing
@testable import MumbleFiles

private actor RelayQueue {
    var packets: [FilePacket] = []

    private var confirmationGate: AsyncStream<Void>?

    func delayConfirmationWrite() -> AsyncStream<Void>.Continuation {
        let (stream, continuation) = AsyncStream<Void>.makeStream()
        confirmationGate = stream
        return continuation
    }

    func write(_ value: FilePacket) async {
        packets.append(value)
        // The peer has the handshake reply but the socket has not yet
        // completed the write, so the receipt must wait in the outbox.
        if case .control(let bytes) = value, bytes.first == FileRecordType.m4.rawValue,
           let confirmationGate {
            for await _ in confirmationGate {}
        }
    }

    func next() async throws -> FilePacket {
        let deadline = ContinuousClock.now + .seconds(8)
        while packets.isEmpty {
            guard .now < deadline else { throw TransferError.timedOut }
            try await Task.sleep(for: .milliseconds(5))
        }
        return packets.removeFirst()
    }
}

private let unlimited = FileLimits(maximum: 0, upload: 0, aggregate: 0)

private struct Phone: Sendable {
    let files: FileTransfers
    let peer: FilePeer
    let outgoing: RelayQueue
    let storage = TestSecrets()

    init(_ username: String, session: UInt32) async throws {
        let peer = FilePeer(connection: UUID(), session: session, channel: 42, name: username, membership: UUID())
        self.peer = peer
        let queue = RelayQueue()
        outgoing = queue
        files = try FileTransfers(certificate: Data([1]), connection: peer.connection,
                                  limits: unlimited, trust: FileTrust(storage: storage)) { destination, packet in
            guard destination == peer else { throw TransferError.unavailable }
            await queue.write(packet)
        }
        await files.configure(peers: [peer], limits: unlimited)
    }

    func control(to phone: Phone) async throws -> Data {
        guard case .control(let frame) = try await outgoing.next() else { throw TransferError.invalid }
        await phone.files.control(frame, from: phone.peer)
        return frame
    }

    func chunk() async throws -> FileChunk {
        guard case .chunk(let chunk) = try await outgoing.next() else { throw TransferError.invalid }
        return chunk
    }

    func state() async throws -> FileTransfer {
        try #require(await files.snapshot().transfers.first)
    }

    func wait(_ phase: FileTransfer.Phase) async throws -> FileTransfer {
        let end = ContinuousClock.now + .seconds(8)
        while ContinuousClock.now < end {
            if let value = await files.snapshot().transfers.first, value.phase == phase { return value }
            try await Task.sleep(for: .milliseconds(5))
        }
        throw TransferError.timedOut
    }
}

private final class Exchange {
    let sender: Phone
    let receiver: Phone
    let root: URL
    let url: URL
    let secret: FilePassword?

    init(protected: Bool = false) async throws {
        sender = try await Phone("Bob", session: 2)
        receiver = try await Phone("Alice", session: 1)
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        url = root.appendingPathComponent("paper.bin")
        secret = protected ? try FilePassword("test-only password") : nil
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try sample.write(to: url)
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    func handshake() async throws -> (ContactVerification, ContactVerification) {
        try await sender.files.send(url, to: sender.peer, password: secret)
        let offer = try await sender.control(to: receiver)
        _ = try await receiver.control(to: sender)
        _ = try await sender.control(to: receiver)
        _ = try await receiver.control(to: sender)
        guard case .verify(let local) = try await sender.state().phase,
              case .verify(let remote) = try await receiver.state().phase else { throw TransferError.invalid }
        let same = local.number == remote.number
        #expect(same)
        #expect(local.id != remote.id)
        await receiver.files.control(offer, from: receiver.peer)
        let retained = try await receiver.state().phase == .verify(remote)
        #expect(retained)
        #expect(try await sender.files.verifiedContact(sender.peer) == nil)
        #expect(try await receiver.files.verifiedContact(receiver.peer) == nil)
        return (local, remote)
    }

    func sendBytes() async throws -> FileChunk {
        _ = try await sender.control(to: receiver) // signed manifest
        let first = try await sender.chunk()
        try #require(first.index == 0 && first.count == 2)
        await sender.files.admission(id: first.id, index: 1, result: .accepted)
        await sender.files.admission(id: first.id, index: first.index, result: .retry(milliseconds: 1))
        #expect(try await sender.state().bytes == 0)
        let retry = try await sender.chunk()
        let unchanged = first == retry
        try #require(unchanged)
        await receiver.files.receive(retry, from: receiver.peer)
        await sender.files.admission(id: retry.id, index: retry.index, result: .accepted)
        let last = try await sender.chunk()
        #expect(last.index == 1)
        await receiver.files.receive(last, from: receiver.peer)
        return last
    }

    func close() async {
        await sender.files.close()
        await receiver.files.close()
    }
}

// Exercise races in a single actor turn, before the writer or one-second
// expiry task can run. The real peer still opens each delivered record.
private extension FileTransfers {
    func admitThenCancel(_ last: FileChunk, saturatingQueue: Bool) throws {
        guard let job = jobs.values.first else { throw TransferError.invalid }
        if saturatingQueue {
            // Fill the normal queue under another ID. Cancelling this
            // transfer cannot clear those entries to make room for abort.
            // The writer skips the retired job when it resumes.
            let other = FileJob(peer: job.info.peer, incoming: true, contact: job.contact, pin: nil)
            for _ in 0..<32 { try enqueue(.chunk(last), for: other) }
        }
        admission(id: last.id, index: last.index, result: .accepted)
        cancel(job.info.id)
        if saturatingQueue { #expect(queue.count == 33) }
    }

    var queuedReceipts: Int {
        queue.filter {
            if case .record(_, .receipt, _) = $0.payload { return true }
            return false
        }.count
    }

    func answerBeforeNextTick(_ frame: Data, from peer: FilePeer) -> FileTransfer.Phase? {
        control(frame, from: peer)
        return state.transfers.first?.phase
    }

    func expireBeforeNextEvent() {
        for job in jobs.values { job.deadline = .now - .milliseconds(1) }
    }

    func queueThenLock(_ storage: TestSecrets) throws {
        guard let job = jobs.values.first, let session = job.session else { throw TransferError.invalid }
        try enqueue(.record(session, .complete, .map([:])), for: job)
        storage.setLocked(true)
    }
}

@Suite("File transfer lifecycle", .serialized, .timeLimit(.minutes(1)))
struct FileTransferTests {
    @Test func promptConfirmationDoesNotFlashOrReplaceTheVerification() async throws {
        let pair = try await Exchange()
        let a = pair.sender
        let b = pair.receiver
        try await a.files.send(pair.url, to: a.peer)
        _ = try await a.control(to: b)
        guard case .control(let m2) = try await b.outgoing.next() else { throw TransferError.invalid }
        #expect(await a.files.answerBeforeNextTick(m2, from: a.peer) == .handshaking)
        _ = try await a.control(to: b)
        _ = try await b.control(to: a)
        let original = try await a.state()
        guard case .verify = original.phase else { throw TransferError.invalid }
        _ = await a.files.expire(now: .now + .seconds(2))
        let current = try await a.state()
        #expect(current == original)
        await pair.close()
    }

    @Test(arguments: ["approve", "expire", "invalid", "cancel"])
    func compareWhileDesktopHoldsConfirmation(_ outcome: String) async throws {
        let pair = try await Exchange()
        let a = pair.sender
        let b = pair.receiver
        try await a.files.send(pair.url, to: a.peer)
        _ = try await a.control(to: b)
        #expect(try await a.state().phase == .handshaking)
        _ = try await b.control(to: a)
        _ = try await a.control(to: b)
        guard case .verify(let remote) = try await b.state().phase,
              case .control(let m4) = try await b.outgoing.next() else { throw TransferError.invalid }
        let number = remote.number
        let display = try await a.wait(.comparing(number))
        #expect(display.phase.needsAction)
        #expect(display.verificationSeconds() == nil)
        await a.files.approve(remote)
        #expect(try await a.state().phase == .comparing(number))
        #expect(try await a.files.verifiedContact(a.peer) == nil)
        #expect(await a.outgoing.packets.isEmpty)
        switch outcome {
        case "expire":
            _ = await a.files.expire(now: .now + .seconds(71))
            await a.files.control(m4, from: a.peer)
            #expect(try await a.state().phase == .failed(.timedOut))
        case "invalid":
            await a.files.control(Data(m4.dropLast()), from: a.peer)
            #expect(try await a.state().phase == .failed(.invalid))
        case "cancel":
            await a.files.cancel(display.id)
            await a.files.control(m4, from: a.peer)
            #expect(try await a.state().phase == .cancelled)
        default:
            await a.files.control(m4, from: a.peer)
            guard case .verify(let local) = try await a.state().phase else { throw TransferError.invalid }
            #expect(local.number == number)
            #expect(local.id != remote.id)
        }
        #expect(try await a.files.verifiedContact(a.peer) == nil)
        #expect(await a.outgoing.packets.isEmpty)
        await pair.close()
    }

    @Test(arguments: [false, true]) func verifiedDeliveryAndSave(password: Bool) async throws {
        let pair = try await Exchange(protected: password)
        let a = pair.sender
        let b = pair.receiver
        let (local, remote) = try await pair.handshake()
        let invitation = try await a.state()
        #expect(invitation.phase.needsAction)
        let expires = try #require(invitation.verificationDeadline)
        #expect(invitation.verificationSeconds(at: expires - .milliseconds(1010)) == 2)
        #expect(invitation.verificationSeconds(at: expires) == 0)
        await a.files.approve(remote)
        let stillPending = try await a.state().phase == .verify(local)
        #expect(stillPending)
        await a.files.approve(local)
        let last = try await pair.sendBytes()
        // Ciphertext can arrive before local approval. Do not disclose
        // metadata, confirm the pin or issue a receipt yet.
        #expect(try await b.state().name == nil)
        #expect(try await b.files.verifiedContact(b.peer) == nil)
        #expect(await b.outgoing.packets.isEmpty)
        await b.files.approve(remote)
        let verified = try await b.files.verifiedContact(b.peer) != nil
        #expect(verified)
        if let secret = pair.secret {
            let request = try await b.wait(.password(attemptsRemaining: 5))
            _ = try await b.control(to: a) // waiting-password
            await a.files.admission(id: last.id, index: 1, result: .accepted)
            #expect(try await a.state().phase == .awaitingReceipt)
            _ = try await a.control(to: b)
            try await b.files.unlock(request.id, password: FilePassword("incorrect"))
            _ = try await b.wait(.password(attemptsRemaining: 4))
            #expect(await b.outgoing.packets.isEmpty)
            _ = await a.files.expire(now: .now + .seconds(65))
            #expect(try await a.state().phase == .awaitingReceipt)
            await b.files.unlock(request.id, password: secret)
        }
        let ready = try await b.wait(.ready)
        #expect(ready.phase.needsAction)
        #expect(ready.verificationSeconds() == nil)
        _ = try await b.control(to: a)
        if !password {
            #expect(try await a.state().phase == .transferring)
            await a.files.admission(id: last.id, index: 1, result: .accepted)
            _ = try await a.control(to: b)
        }
        #expect(try await a.state().phase == .delivered)
        #expect(try await !a.state().phase.needsAction)
        #expect(try await a.state().bytes == sample.count)
        await b.files.save(ready.id, in: pair.root)
        let collision = try await b.wait(.ready)
        #expect(collision.saveError == .alreadyExists)
        await b.files.save(ready.id, in: pair.root, as: "verified.bin")
        _ = try await b.wait(.saved)
        #expect(try Data(contentsOf: pair.root.appendingPathComponent("verified.bin")) == sample)
        await pair.close()
    }

    @Test func missingReceiptAndReset() async throws {
        let pair = try await Exchange()
        let (local, remote) = try await pair.handshake()
        await pair.sender.files.approve(local)
        await pair.receiver.files.approve(remote)
        #expect(try await pair.receiver.files.verifiedContact(pair.receiver.peer) == nil)
        let last = try await pair.sendBytes()
        let a = pair.sender
        let b = pair.receiver
        await a.files.admission(id: last.id, index: 1, result: .accepted)
        _ = try await a.control(to: b)
        let ready = try await b.wait(.ready)
        #expect(try await a.state().phase == .awaitingReceipt)
        _ = await a.files.expire(now: .now + .seconds(61))
        #expect(try await a.state().phase == .failed(.timedOut))
        let contact = try #require(try await b.files.verifiedContact(b.peer))
        try await b.files.reset(contact)
        #expect(try await b.state().phase == .cancelled)
        await b.files.save(ready.id, in: pair.root, as: "stale.bin")
        #expect(!FileManager.default.fileExists(atPath: pair.root.appendingPathComponent("stale.bin").path))
        await pair.close()
    }

    @Test func leaveRejoinAndExpiryInvalidateApprovals() async throws {
        let pair = try await Exchange()
        let (local, remote) = try await pair.handshake()
        let a = pair.sender
        let b = pair.receiver
        let replacement = FilePeer(connection: a.peer.connection, session: a.peer.session, channel: a.peer.channel,
                                   name: a.peer.name, membership: UUID())
        await a.files.configure(peers: [replacement], limits: unlimited)
        await a.files.approve(local)
        #expect(try await a.state().phase == .failed(.unavailable))
        _ = await b.files.expire(now: .now + .seconds(61))
        await b.files.approve(remote)
        #expect(try await b.state().phase == .failed(.timedOut))
        #expect(try await b.files.verifiedContact(b.peer) == nil)
        await pair.close()
        #expect(await a.files.snapshot().transfers.isEmpty)
        #expect(await b.files.snapshot().peers.isEmpty)
    }

    @Test func saveRacingWithRevocationReportsThePublishedResult() async throws {
        let pair = try await Exchange()
        let (local, remote) = try await pair.handshake()
        let a = pair.sender
        let b = pair.receiver
        await a.files.approve(local)
        await b.files.approve(remote)
        _ = try await pair.sendBytes()
        let job = try await b.wait(.ready)
        let displayed = try #require(try await b.files.verifiedContact(b.peer))
        await b.files.save(job.id, in: pair.root, as: "race.bin")
        try await b.files.reset(displayed)
        let end = ContinuousClock.now + .seconds(3)
        while try await b.state().phase == .saving && ContinuousClock.now < end {
            try await Task.sleep(for: .milliseconds(5))
        }
        let url = pair.root.appendingPathComponent("race.bin")
        if FileManager.default.fileExists(atPath: url.path) {
            #expect(try await b.state().phase == .saved)
            #expect(try Data(contentsOf: url) == sample)
        } else {
            #expect(try await b.state().phase == .cancelled)
        }
        #expect(try await b.files.verifiedContact(b.peer) == nil)
        await pair.close()
    }

    @Test func lockedStoreRefusesNewContactAndCannotReleaseContent() async throws {
        let pair = try await Exchange()
        let a = pair.sender
        let b = pair.receiver
        let (local, remote) = try await pair.handshake()
        a.storage.setLocked(true)
        await a.files.approve(local)
        #expect(try await a.state().phase == .failed(.storage))
        await b.files.approve(remote)
        // Only the authenticated cancellation can follow this failure.
        let response = try await a.control(to: b)
        #expect(response.first == FileRecordType.abort.rawValue)
        #expect(try await b.state().phase == .failed(.rejected))
        #expect(try await b.files.verifiedContact(b.peer) == nil)
        #expect(await a.outgoing.packets.isEmpty)
        await pair.close()
    }

    @Test func relayRefusalAndInvalidChunksDoNotConfirm() async throws {
        let pair = try await Exchange()
        let a = pair.sender
        let b = pair.receiver
        let (local, remote) = try await pair.handshake()
        await b.files.approve(remote)
        await a.files.approve(local)
        _ = try await a.control(to: b)
        let first = try await a.chunk()
        await b.files.receive(first, from: b.peer)
        await b.files.receive(first, from: b.peer)
        #expect(try await b.state().phase == .failed(.invalid))
        await a.files.admission(id: first.id, index: first.index, result: .refused)
        #expect(try await a.state().phase == .failed(.rejected))
        let abort = try await b.control(to: a)
        #expect(abort.first == FileRecordType.abort.rawValue)
        await pair.close()
    }

    @Test(arguments: [false, true]) func abortAfterUnsentCompletion(saturated: Bool) async throws {
        let pair = try await Exchange()
        let (local, _) = try await pair.handshake()
        let a = pair.sender
        let b = pair.receiver
        await a.files.approve(local)
        let last = try await pair.sendBytes()
        try await a.files.admitThenCancel(last, saturatingQueue: saturated)
        let expected: FileTransfer.Phase = saturated ? .failed(.busy) : .cancelled
        #expect(try await a.state().phase == expected)
        let abort = try await a.control(to: b)
        #expect(abort.first == FileRecordType.abort.rawValue)
        #expect(try await b.state().phase == .failed(.rejected))
        #expect(await a.outgoing.packets.isEmpty)
        await pair.close()
    }

    @Test func writerPreservesValidationFailureAndAborts() async throws {
        let pair = try await Exchange()
        let (local, _) = try await pair.handshake()
        let a = pair.sender
        let b = pair.receiver
        await a.files.approve(local)
        _ = try await pair.sendBytes()
        try await a.files.queueThenLock(a.storage)
        let abort = try await a.control(to: b)
        #expect(abort.first == FileRecordType.abort.rawValue)
        #expect(try await a.state().phase == .failed(.storage))
        #expect(try await b.state().phase == .failed(.rejected))
        await pair.close()
    }

    @Test func expiredManifestCannotCommitTrust() async throws {
        let pair = try await Exchange()
        let (local, remote) = try await pair.handshake()
        let a = pair.sender
        let b = pair.receiver
        await a.files.approve(local)
        await b.files.approve(remote)
        await b.files.expireBeforeNextEvent()
        _ = try await a.control(to: b)
        #expect(try await b.state().phase == .failed(.timedOut))
        #expect(try await b.files.verifiedContact(b.peer) == nil)
        await pair.close()
    }

    @Test func staleChunkAndAdmissionCannotExtendDeadlines() async throws {
        let pair = try await Exchange()
        let (local, remote) = try await pair.handshake()
        let a = pair.sender
        let b = pair.receiver
        await a.files.approve(local)
        await b.files.approve(remote)
        _ = try await a.control(to: b)
        let chunk = try await a.chunk()
        await a.files.expireBeforeNextEvent()
        await b.files.expireBeforeNextEvent()
        await b.files.receive(chunk, from: b.peer)
        await a.files.admission(id: chunk.id, index: chunk.index, result: .accepted)
        #expect(try await a.state().phase == .failed(.timedOut))
        #expect(try await b.state().phase == .failed(.timedOut))
        await pair.close()
    }

    @Test(arguments: [false, true]) func receiptNeedsCurrentTrustAndDeadline(revoked: Bool) async throws {
        let pair = try await Exchange()
        let (local, remote) = try await pair.handshake()
        let a = pair.sender
        let b = pair.receiver
        await a.files.approve(local)
        await b.files.approve(remote)
        let last = try await pair.sendBytes()
        await a.files.admission(id: last.id, index: last.index, result: .accepted)
        _ = try await a.control(to: b)
        _ = try await b.wait(.ready)
        if revoked {
            let otherConnection = FileTrust(storage: a.storage)
            let address = try FileContact(serverCertificate: Data([1]), username: a.peer.name)
            let active = try #require(try otherConnection.pin(for: address))
            try otherConnection.reset(address, expected: active)
        } else {
            await a.files.expireBeforeNextEvent()
        }
        _ = try await b.control(to: a)
        let expected: TransferError = revoked ? .changedIdentity : .timedOut
        #expect(try await a.state().phase == .failed(expected))
        await pair.close()
    }

    @Test(arguments: ["discard", "reset", "discardThenReset", "saveThenReset"])
    func discardAfterVerificationKeepsReceiptUnlessRevoked(_ action: String) async throws {
        let pair = try await Exchange()
        let a = pair.sender
        let b = pair.receiver
        let gate = await b.outgoing.delayConfirmationWrite()
        defer { gate.finish() }
        let (local, remote) = try await pair.handshake()
        await a.files.approve(local)
        await b.files.approve(remote)
        let last = try await pair.sendBytes()
        await a.files.admission(id: last.id, index: last.index, result: .accepted)
        _ = try await a.control(to: b)
        let ready = try await b.wait(.ready)
        try #require(await b.files.queuedReceipts == 1)
        let pin = try #require(try await b.files.verifiedContact(b.peer))
        switch action {
        case "reset":
            try await b.files.reset(pin)
            #expect(try await b.state().phase == .cancelled)
        case "saveThenReset":
            await b.files.save(ready.id, in: pair.root, as: "saved.bin")
            _ = try await b.wait(.saved)
            try await b.files.reset(pin)
        default:
            await b.files.cancel(ready.id)
            #expect(try await b.state().phase == .discarded)
            if action == "discardThenReset" { try await b.files.reset(pin) }
        }
        try #require(await b.files.queuedReceipts == (action == "reset" ? 0 : 1))
        gate.finish()
        await b.files.writer?.value
        if action == "discard" {
            _ = try await b.control(to: a)
            #expect(try await a.state().phase == .delivered)
        } else {
            #expect(await b.outgoing.packets.isEmpty)
        }
        await pair.close()
    }

    @Test func changedLimitChecksTagsAndUnapprovedManifest() async throws {
        let pair = try await Exchange()
        let (local, remote) = try await pair.handshake()
        let a = pair.sender
        let b = pair.receiver
        await a.files.approve(local)
        _ = try await a.control(to: b)
        #expect(try await b.state().size == 0)
        let reduced = FileLimits(maximum: UInt64(sample.count + 31), upload: 0, aggregate: 0)
        await a.files.configure(peers: [a.peer], limits: reduced)
        await b.files.configure(peers: [b.peer], limits: reduced)
        await b.files.approve(remote)
        #expect(try await a.state().phase == .failed(.tooLarge))
        #expect(try await b.state().phase == .failed(.tooLarge))
        #expect(try await b.files.verifiedContact(b.peer) == nil)
        await pair.close()
    }

    @Test func loweredRelayLimitPreservesVerifiedCopy() async throws {
        let pair = try await Exchange()
        let (local, remote) = try await pair.handshake()
        let a = pair.sender
        let b = pair.receiver
        await a.files.approve(local)
        await b.files.approve(remote)
        _ = try await pair.sendBytes()
        let ready = try await b.wait(.ready)
        await b.files.configure(peers: [b.peer], limits: FileLimits(maximum: 1, upload: 0, aggregate: 0))
        #expect(try await b.state().phase == .ready)
        await b.files.save(ready.id, in: pair.root, as: "kept.bin")
        _ = try await b.wait(.saved)
        #expect(try Data(contentsOf: pair.root.appendingPathComponent("kept.bin")) == sample)
        await pair.close()
    }

    @Test func limitUsesWireLengthAndFanoutBudget() {
        #expect(unlimited.maximumPlaintext == FileLayout.mobileLimit)
        let small = FileLimits(maximum: 16, upload: 0, aggregate: 0)
        #expect(small.maximumPlaintext == 0)
        let limited = FileLimits(maximum: 65536 + 16 + 56, upload: 800000, aggregate: 400000)
        #expect(limited.maximumPlaintext == 65536 + 40)
        #expect(limited.rate == 360000)
        #expect(limited.delay(bytes: 36000) == .milliseconds(100))
    }
}
