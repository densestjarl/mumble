// SPDX-License-Identifier: BSD-3-Clause

import Foundation

extension FileTransfers {
    package func control(_ frame: Data, from peer: FilePeer) {
        guard state.available, state.peers.contains(peer), frame.count <= Record.maximumSize,
              let first = frame.first, let type = FileRecordType(rawValue: first) else { return }
        let existing = jobs.values.first { $0.info.peer == peer && $0.ready == nil }
        if type == .m1 {
            // Never replace an in-flight approval with an unsolicited offer.
            guard existing == nil else { return }
            do {
                let job = try create(peer: peer, incoming: true)
                do {
                    let start = try ReceivingHandshake(offer: frame, identity: identity, pin: job.pin?.fingerprint)
                    job.receiver = start
                    try enqueue(.control(start.reply), for: job)
                    publish(job, .handshaking, seconds: 70)
                } catch {
                    fail(job, error)
                }
            } catch TransferError.storage {
                // Preserve a visible reason for failing closed on a locked device.
                publish(FileTransfer(peer: peer, incoming: true, phase: .failed(.storage)))
            } catch {
                // No session exists to authenticate a refusal. Discard
                // requests above the local concurrency limit.
            }
            return
        }
        guard let job = existing else { return }
        do {
            try validate(job)
            if let session = job.session {
                let (kind, body) = try session.open(frame)
                if kind == .abort {
                    guard body == .map([:]) else { throw TransferError.invalid }
                    finish(job, .failed(.rejected), notify: false)
                } else if job.info.incoming {
                    try receiveControl(job, type: kind, body: body, session: session)
                } else {
                    try feedback(job, type: kind, body: body)
                }
                return
            }
            if let sender = job.sender {
                if type == .m2 {
                    try enqueue(.control(sender.answer(frame)), for: job)
                    // Avoid flashing an action badge for normal replies.
                    // A strict desktop recipient may need a manual comparison,
                    // even if this phone has previously verified that contact.
                    job.comparisonAfter = .now + .milliseconds(500)
                } else {
                    let session = try sender.finish(frame)
                    job.comparisonAfter = nil
                    job.sender = nil
                    try established(job, session: session)
                }
            } else if let receiver = job.receiver {
                let (response, session) = try receiver.finish(frame)
                job.receiver = nil
                try enqueue(.control(response), for: job)
                try established(job, session: session)
            }
        } catch {
            fail(job, error)
        }
    }

    private func established(_ job: FileJob, session: FileSession) throws {
        job.session = session
        if job.pin == nil {
            // Answer M4 so both parties can compare the same authenticated
            // number. The receiver never pins an M1 claim or decrypts a
            // file before approval and signed manifest verification.
            let prompt = try verification(for: job.info.peer, fingerprint: session.peerFingerprint, pin: nil)
            publish(job, .verify(prompt), seconds: 60)
        } else if job.info.incoming {
            publish(job, .handshaking, seconds: 130)
        } else {
            try startUpload(job)
        }
    }

    public func approve(_ prompt: ContactVerification) {
        guard let job = jobs.values.first(where: { $0.info.phase == .verify(prompt) }) else { return }
        do {
            try validate(job)
            job.approved = true
            if !job.info.incoming {
                try startUpload(job)
            } else if let incoming = job.incoming {
                try accept(job, incoming: incoming)
            } else {
                publish(job, .handshaking, seconds: 130)
            }
        } catch {
            fail(job, error)
        }
    }
}
