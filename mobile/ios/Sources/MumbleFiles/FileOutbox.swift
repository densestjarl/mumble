// SPDX-License-Identifier: BSD-3-Clause

import Foundation

struct FileWrite {
    let jobID: UUID
    let peer: FilePeer
    let packet: FilePacket
    let terminal: Bool
}

extension FileTransfers {
    /// Serialize control sequence numbers with chunks. A stalled socket
    /// never makes the inbound control loop wait for its own reply.
    func enqueue(_ packet: FilePacket, for job: FileJob, terminal: Bool = false) throws {
        guard state.available, state.peers.contains(job.info.peer), queue.count < 32 else {
            throw TransferError.busy
        }
        queue.append(FileWrite(jobID: job.info.id, peer: job.info.peer, packet: packet, terminal: terminal))
        if writer == nil {
            writer = Task { [weak self] in await self?.drain() }
        }
    }

    private func drain() async {
        defer { writer = nil }
        while state.available && !queue.isEmpty && !Task.isCancelled {
            let write = queue.removeFirst()
            guard state.peers.contains(write.peer), write.terminal || jobs[write.jobID] != nil else { continue }
            do {
                if !write.terminal, let job = jobs[write.jobID] {
                    try validate(job)
                    if case .chunk = write.packet { job.awaitingRelay = true }
                }
                try await transport(write.peer, write.packet)
            } catch {
                guard let job = jobs[write.jobID], job.ready == nil else { continue }
                finish(job, .failed(.unavailable), notify: false)
            }
        }
    }
}
