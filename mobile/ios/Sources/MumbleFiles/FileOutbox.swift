// SPDX-License-Identifier: BSD-3-Clause

import Foundation

struct FileWrite {
    enum Payload {
        case control(Data)
        case chunk(FileChunk)
        case record(FileSession, FileRecordType, Record)

        // A discarded or rejected queue entry must never consume a
        // sequence number. Only the serial writer can commit a record.
        func packet() throws -> FilePacket {
            switch self {
            case .control(let body): .control(body)
            case .chunk(let chunk): .chunk(chunk)
            case .record(let session, let type, let body): .control(try session.seal(type, body))
            }
        }
    }

    let jobID: UUID
    let peer: FilePeer
    let payload: Payload
    let terminal: Bool
}

extension FileTransfers {
    /// A stalled socket never makes the inbound control loop wait for
    /// its own reply. Reserve room for one abort per active transfer.
    func enqueue(_ payload: FileWrite.Payload, for job: FileJob, terminal: Bool = false) throws {
        let capacity: Int
        if case .record(_, .abort, _) = payload { capacity = 32 + Self.maximumJobs }
        else { capacity = 32 }
        guard state.available, state.peers.contains(job.info.peer), queue.count < capacity else {
            throw TransferError.busy
        }
        queue.append(FileWrite(jobID: job.info.id, peer: job.info.peer, payload: payload, terminal: terminal))
        if writer == nil {
            writer = Task { [weak self] in await self?.drain() }
        }
    }

    private func drain() async {
        defer { writer = nil }
        while state.available && !queue.isEmpty && !Task.isCancelled {
            let write = queue.removeFirst()
            guard state.peers.contains(write.peer), write.terminal || jobs[write.jobID] != nil else { continue }
            let packet: FilePacket
            do {
                if let job = jobs[write.jobID] {
                    try validate(job)
                    if case .chunk = write.payload { job.awaitingRelay = true }
                }
                packet = try write.payload.packet()
            } catch {
                if let job = jobs[write.jobID] { fail(job, error) }
                continue
            }
            do {
                try await transport(write.peer, packet)
            } catch {
                guard let job = jobs[write.jobID], job.ready == nil else { continue }
                finish(job, .failed(.unavailable), notify: false)
            }
        }
    }
}
