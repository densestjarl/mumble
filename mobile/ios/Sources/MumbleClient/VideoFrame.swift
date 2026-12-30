// SPDX-License-Identifier: BSD-3-Clause

import Foundation
import MumbleProto

/// Complete H.264 Annex B access unit. No decoding runs on the voice actor.
public struct VideoFrame: Sendable, Equatable {
    public let number: UInt64
    public let width: Int
    public let height: Int
    public let data: Data
    public let path: VoicePath
}

/// One per selected stream, isolated to VoiceChannel. Packet metadata and
/// out-of-order fragment counts are untrusted, including over the TCP tunnel.
final class VideoAssembler {
    private final class Pending {
        let width: UInt32
        let height: UInt32
        let created: ContinuousClock.Instant
        var fragments: [Data?]
        var received = 0
        var bytes = 0

        init(_ part: MumbleUDP_Video, at time: ContinuousClock.Instant) {
            width = part.width
            height = part.height
            created = time
            fragments = Array(repeating: nil, count: Int(part.fragmentCount))
        }
    }

    let session: UInt32
    private var lastCompleted: UInt64?
    private var pending: [UInt64: Pending] = [:]
    private var rejected = [UInt64]()
    private(set) var storedBytes = 0
    var incompleteFrames: Int { pending.count }

    init(session: UInt32) {
        self.session = session
    }

    private func discard(_ number: UInt64) {
        if let old = pending.removeValue(forKey: number) { storedBytes -= old.bytes }
    }

    private func reject(_ number: UInt64) {
        discard(number)
        // Ignore any later pieces of a frame that already failed validation.
        // Retain at most one reordering window of rejected frame numbers.
        if rejected.count == 8 { rejected.removeFirst() }
        rejected.append(number)
    }

    func ingest(_ part: MumbleUDP_Video, path: VoicePath = .tunnel, now: ContinuousClock.Instant = .now) -> VideoFrame? {
        let number = part.frameNumber
        guard part.senderSession == session, part.codec == .h264,
              part.width > 0, part.width <= 4096, part.height > 0, part.height <= 4096,
              part.width * part.height <= 4096 * 2160,
              part.fragmentCount > 0, part.fragmentCount <= 4096,
              part.fragmentIndex < part.fragmentCount,
              !part.videoData.isEmpty, part.videoData.count <= 1400,
              !rejected.contains(number), lastCompleted.map({ number > $0 }) ?? true else { return nil }

        for (key, item) in pending where now - item.created > .seconds(1) { discard(key) }
        if pending[number] == nil {
            if pending.count >= 8, let oldest = pending.keys.min() {
                guard number > oldest else { return nil }
                discard(oldest)
            }
            pending[number] = Pending(part, at: now)
        }
        guard let frame = pending[number] else { return nil }
        guard frame.width == part.width, frame.height == part.height,
              frame.fragments.count == part.fragmentCount else {
            reject(number)
            return nil
        }
        let index = Int(part.fragmentIndex)
        if let existing = frame.fragments[index] {
            if existing != part.videoData { reject(number) }
            return nil
        }
        let size = part.videoData.count
        guard frame.bytes + size <= 2 * 1024 * 1024, storedBytes + size <= 4 * 1024 * 1024 else {
            reject(number)
            return nil
        }
        frame.fragments[index] = part.videoData
        frame.bytes += size
        storedBytes += size
        frame.received += 1
        guard frame.received == frame.fragments.count else { return nil }

        var bytes = Data(capacity: frame.bytes)
        for fragment in frame.fragments {
            guard let fragment else { return nil }
            bytes.append(fragment)
        }
        lastCompleted = number
        rejected.removeAll { $0 <= number }
        for key in pending.keys where key <= number { discard(key) }
        return VideoFrame(number: number, width: Int(part.width), height: Int(part.height), data: bytes, path: path)
    }
}
