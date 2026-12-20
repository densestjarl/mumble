// SPDX-License-Identifier: BSD-3-Clause

import Foundation

extension FileTransfers {
    func receiveControl(_ job: FileJob, type: FileRecordType, body: Record, session: FileSession) throws {
        switch type {
        case .manifest:
            guard job.incoming == nil else { throw TransferError.invalid }
            let manifest = try VerifiedManifest(body, from: session, limit: limits.maximum)
            let content = manifest.content
            let used = jobs.values.reduce(0) { $0 + ($1.reserved?.layout.size ?? 0) }
            guard used + content.layout.size <= FileLayout.mobileLimit,
                  content.layout.wireSize <= limits.maximum,
                  !jobs.values.contains(where: { $0.reserved?.id == content.id }) else {
                throw TransferError.tooLarge
            }
            let incoming = try IncomingFile(manifest: manifest)
            job.incoming = incoming
            if job.pin != nil || job.approved { try accept(job, incoming: incoming) }
        case .complete:
            guard body == .map([:]), job.incoming?.complete == true else { throw TransferError.invalid }
            // Completion is informational. Verification can finish earlier.
        default:
            throw TransferError.invalid
        }
    }

    func accept(_ job: FileJob, incoming: IncomingFile) throws {
        guard let session = job.session else { throw TransferError.invalid }
        let manifest = incoming.manifest
        let content = manifest.content
        guard content.layout.wireSize <= limits.maximum else { throw TransferError.tooLarge }
        job.pin = try trust.confirm(session.peerFingerprint, for: job.contact, expected: job.pin, approved: job.approved)
        job.info.name = content.layout.name
        job.info.suggestedName = content.layout.suggestedName
        job.info.size = content.layout.size
        job.info.bytes = incoming.received
        job.info.protected = content.passwordMode
        if content.passwordMode {
            try enqueue(.record(session, .progress, .text("waiting-password")), for: job)
            publish(job, .password(attemptsRemaining: job.attempts), seconds: 300)
        } else {
            job.cipher = try manifest.unlock()
            try continueReceiving(job, incoming: incoming)
        }
    }

    package func receive(_ chunk: FileChunk, from peer: FilePeer) {
        guard let job = jobs.values.first(where: {
            $0.info.peer == peer && $0.incoming?.manifest.content.id == chunk.id && $0.ready == nil
        }), let incoming = job.incoming else { return }
        do {
            // Check liveness for every chunk. Read the Keychain on control,
            // completion and save boundaries before releasing any data.
            try validateProgress(job)
            try incoming.append(id: chunk.id, index: chunk.index, count: chunk.count, data: chunk.bytes)
            // Untrusted or password-protected content stays encrypted.
            // No incoming traffic can extend the approval deadline.
            guard job.pin != nil else { return }
            job.info.bytes = incoming.received
            if job.cipher != nil {
                try continueReceiving(job, incoming: incoming)
            } else {
                publish(job, job.info.phase)
            }
        } catch {
            fail(job, error)
        }
    }

    public func unlock(_ id: UUID, password: FilePassword) {
        guard let job = jobs[id], case .password = job.info.phase,
              let manifest = job.incoming?.manifest else { return }
        do {
            try validate(job)
        } catch {
            fail(job, error)
            return
        }
        publish(job, .checking)
        job.worker = Task {
            do {
                let cipher = try await FileWorker.shared.unlock(manifest, password: password)
                guard let active = jobs[id], let incoming = active.incoming else { return }
                try validate(active)
                active.cipher = cipher
                try continueReceiving(active, incoming: incoming)
            } catch {
                guard let active = jobs[id] else { return }
                active.attempts -= 1
                if active.attempts > 0 && (error as? TransferError) == .invalid {
                    publish(active, .password(attemptsRemaining: active.attempts))
                } else {
                    fail(active, error)
                }
            }
        }
    }

    private func continueReceiving(_ job: FileJob, incoming: IncomingFile) throws {
        guard incoming.complete, let cipher = job.cipher else {
            publish(job, .transferring, seconds: 60)
            return
        }
        let sealed = try incoming.completed()
        let id = job.info.id
        publish(job, .checking, seconds: 60)
        job.worker = Task {
            do {
                let ready = try await FileWorker.shared.verify(sealed, cipher: cipher)
                guard let active = jobs[id], let session = active.session else { return }
                try validate(active)
                try enqueue(.record(session, .receipt, .bytes(ready.content.id)), for: active, terminal: true)
                active.ready = ready
                active.incoming = nil
                active.session = nil
                active.cipher = nil
                publish(active, .ready)
            } catch {
                if let active = jobs[id] { fail(active, error) }
            }
        }
    }

    public func save(_ id: UUID, in folder: URL, as name: String? = nil) {
        guard let job = jobs[id], job.info.phase == .ready, let file = job.ready, let pin = job.pin else { return }
        do {
            try validate(job)
        } catch {
            fail(job, error)
            return
        }
        let contact = job.contact
        job.info.saveError = nil
        publish(job, .saving)
        job.worker = Task {
            do {
                try await FileWorker.shared.save(file, in: folder, name: name, trust: trust, pin: pin, contact: contact)
                if let active = jobs[id] { finish(active, .saved, notify: false) }
            } catch {
                guard let active = jobs[id] else { return }
                active.worker = nil
                if active.retireAfterSave {
                    finish(active, .cancelled, notify: false)
                    return
                }
                if (error as? TransferError) == .changedIdentity {
                    fail(active, error)
                    return
                }
                active.info.saveError = error as? TransferError ?? .storage
                publish(active, .ready)
            }
        }
    }
}
