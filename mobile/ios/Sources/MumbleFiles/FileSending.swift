// SPDX-License-Identifier: BSD-3-Clause

import Foundation

extension FileTransfers {
    /// Reserve the recipient and pin before reading the selected URL. The
    /// access scope lasts only through snapshotting, including for providers.
    @discardableResult
    public func send(_ url: URL, to peer: FilePeer, name: String? = nil, mime: String = "application/octet-stream",
                     password: FilePassword? = nil) throws -> UUID {
        let job = try create(peer: peer, incoming: false)
        let id = job.info.id
        job.info.protected = password != nil
        job.password = password
        publish(job, .preparing, seconds: 120)
        job.worker = Task {
            do {
                let file = try await FileWorker.shared.prepare(url: url, mime: mime, name: name, limits: limits,
                                                              sender: identity.fingerprint, protected: password != nil)
                guard let active = jobs[id] else { return }
                try validate(active)
                let layout = file.cipher.content.layout
                guard layout.wireSize <= limits.maximum else { throw TransferError.tooLarge }
                active.info.name = layout.name
                active.info.size = layout.size
                active.outgoing = file
                let start = SendingHandshake(identity: identity, pin: active.pin?.fingerprint)
                active.sender = start
                try enqueue(.control(start.offer), for: active)
                publish(active, .handshaking, seconds: 70)
            } catch {
                if let active = jobs[id] { fail(active, error) }
            }
        }
        return id
    }

    func startUpload(_ job: FileJob) throws {
        guard let file = job.outgoing, let session = job.session else { throw TransferError.invalid }
        job.pin = try trust.confirm(session.peerFingerprint, for: job.contact, expected: job.pin, approved: job.approved)
        let builder = try ManifestBuilder(file.cipher, for: session, identity: identity)
        let password = job.password
        job.password = nil
        let id = job.info.id
        publish(job, .preparing, seconds: 60)
        job.worker = Task {
            do {
                let record = try await FileWorker.shared.manifest(builder, password: password)
                guard let active = jobs[id], let current = active.session else { return }
                try validate(active)
                try enqueue(.record(current, .manifest, record), for: active)
                publish(active, .transferring, seconds: 60)
                try sendNext(active)
            } catch {
                if let active = jobs[id] { fail(active, error) }
            }
        }
    }

    private func sendNext(_ job: FileJob) throws {
        guard let file = job.outgoing, job.info.phase == .transferring else { throw TransferError.invalid }
        let content = file.cipher.content
        if job.pending == nil {
            job.pending = try FileChunk(id: content.id, index: UInt64(job.index), count: UInt64(content.layout.count),
                                        bytes: file.chunk(at: job.index))
        }
        guard let chunk = job.pending else { throw TransferError.invalid }
        try enqueue(.chunk(chunk), for: job)
        job.nextSend = .now + limits.delay(bytes: chunk.bytes.count + 64)
    }

    private func scheduleSend(_ job: FileJob, after delay: Duration = .zero) {
        let deadline = max(job.nextSend, .now + delay)
        let id = job.info.id
        job.pacing = Task {
            do {
                try await Task.sleep(until: deadline, clock: .continuous)
                guard let active = jobs[id] else { return }
                active.pacing = nil
                try validate(active)
                try sendNext(active)
            } catch is CancellationError {
                return
            } catch {
                if let active = jobs[id] { fail(active, error) }
            }
        }
    }

    /// An admission only advances the byte counter. The authenticated
    /// receipt may arrive before the relay's last response.
    package func admission(id: Data, index: UInt64, result: FileAdmission) {
        guard let job = jobs.values.first(where: { $0.pending?.id == id }),
              let pending = job.pending, index == pending.index, job.awaitingRelay,
              let session = job.session else { return }
        job.awaitingRelay = false
        do {
            try validate(job)
            switch result {
            case .refused:
                throw TransferError.rejected
            case .retry(let milliseconds):
                scheduleSend(job, after: .milliseconds(max(100, min(5000, milliseconds))))
            case .accepted:
                job.pending = nil
                job.info.bytes += pending.bytes.count - 16
                job.index += 1
                if job.index == pending.count {
                    try enqueue(.record(session, .complete, .map([:])), for: job, terminal: true)
                    if job.receipt {
                        finish(job, .delivered)
                    } else {
                        publish(job, .awaitingReceipt, seconds: job.remoteWaiting ? 300 : 60)
                    }
                } else {
                    publish(job, .transferring, seconds: 60)
                    scheduleSend(job)
                }
            }
        } catch {
            fail(job, error)
        }
    }

    func feedback(_ job: FileJob, type: FileRecordType, body: Record) throws {
        guard let file = job.outgoing, job.info.phase == .transferring || job.info.phase == .awaitingReceipt
        else { throw TransferError.invalid }
        switch type {
        case .receipt:
            guard body == .bytes(file.cipher.content.id), !job.receipt,
                  job.info.phase == .awaitingReceipt ||
                (job.awaitingRelay && job.pending?.index == UInt64(file.cipher.content.layout.count - 1))
            else { throw TransferError.invalid }
            job.receipt = true
            if job.info.phase == .awaitingReceipt { finish(job, .delivered) }
        case .progress:
            guard job.info.protected, body == .text("waiting-password"), !job.remoteWaiting else {
                throw TransferError.invalid
            }
            job.remoteWaiting = true
            if job.info.phase == .awaitingReceipt { publish(job, .awaitingReceipt, seconds: 300) }
        default:
            throw TransferError.invalid
        }
    }
}
