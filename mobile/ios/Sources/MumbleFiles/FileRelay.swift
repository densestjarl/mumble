// SPDX-License-Identifier: BSD-3-Clause

import Foundation

/// A continuous presence in this channel. The model changes 'membership'
/// when a user leaves or a session number is recycled.
public struct FilePeer: Identifiable, Sendable, Hashable {
    public let connection: UUID
    public let session: UInt32
    public let channel: UInt32
    public let name: String
    public let id: UUID
    let localChannelGeneration: UInt64

    package init(connection: UUID, session: UInt32, channel: UInt32, name: String, membership: UUID,
                 localChannelGeneration: UInt64 = 0) {
        self.connection = connection
        self.session = session
        self.channel = channel
        self.name = name
        id = membership
        self.localChannelGeneration = localChannelGeneration
    }
}

package struct FileLimits: Equatable, Sendable {
    let maximum: Int
    let rate: Int

    package init(maximum: UInt64, upload: UInt64, aggregate: UInt64) {
        self.maximum = maximum == 0 ? .max : Int(clamping: maximum)
        let offered = [upload, aggregate].filter { $0 > 0 }.min()
        // One selected recipient per send. Leave room for framing and
        // other traffic. An omitted or zero budget means unlimited.
        rate = offered.map { max(1, Int(clamping: $0) / 10 * 9) } ?? 0
    }

    var chunkSize: Int { rate == 0 ? 65536 : min(65536, max(16384, rate / 4)) }

    var maximumPlaintext: Int {
        // The relay counts the 16-byte tag on each admitted chunk.
        let complete = maximum / (chunkSize + 16)
        let remainder = max(0, maximum % (chunkSize + 16) - 16)
        return min(FileLayout.mobileLimit, complete * chunkSize + remainder)
    }

    func delay(bytes: Int) -> Duration {
        guard rate > 0 else { return .zero }
        return .seconds(Double(bytes) / Double(rate))
    }
}

package struct FileChunk: Sendable, Equatable {
    package let id: Data
    package let index: UInt64
    package let count: UInt64
    package let bytes: Data

    package init(id: Data, index: UInt64, count: UInt64, bytes: Data) {
        self.id = id
        self.index = index
        self.count = count
        self.bytes = bytes
    }
}

package enum FilePacket: Sendable, Equatable {
    case control(Data)
    case chunk(FileChunk)
}

package enum FileAdmission: Sendable, Equatable {
    case accepted
    case retry(milliseconds: UInt32)
    case refused
}

public struct ContactVerification: Identifiable, Sendable, Equatable {
    public let id = UUID()
    public let peer: FilePeer
    public let number: FileSafetyNumber
    let pin: FilePin?
}

public struct FileTransfer: Identifiable, Equatable, Sendable {
    public enum Phase: Equatable, Sendable {
        case preparing
        case handshaking
        /// The recipient has signed M2 but has not completed the handshake.
        /// This comparison has no approval token.
        case comparing(FileSafetyNumber)
        case verify(ContactVerification)
        case password(attemptsRemaining: Int)
        case transferring
        case checking
        case awaitingReceipt
        case delivered
        case ready
        case saving
        case saved
        case discarded
        case cancelled
        case failed(TransferError)

        public var needsAction: Bool {
            switch self {
            case .comparing, .verify, .password, .ready: true
            default: false
            }
        }

        public var isFinished: Bool {
            switch self {
            case .delivered, .saved, .discarded, .cancelled, .failed: true
            default: false
            }
        }
    }

    public let id = UUID()
    public let peer: FilePeer
    public let incoming: Bool
    public internal(set) var phase: Phase
    public internal(set) var name: String?
    public internal(set) var suggestedName: String?
    public internal(set) var size = 0
    public internal(set) var bytes = 0
    public internal(set) var protected = false
    public internal(set) var saveError: TransferError?
    var verificationDeadline: ContinuousClock.Instant?

    /// Use the service deadline even if the sheet opened late or reopened.
    public func verificationSeconds(at now: ContinuousClock.Instant = .now) -> Int? {
        guard case .verify = phase, let verificationDeadline else { return nil }
        let remaining = now.duration(to: verificationDeadline)
        guard remaining > .zero else { return 0 }
        let parts = remaining.components
        return Int(parts.seconds) + (parts.attoseconds > 0 ? 1 : 0)
    }
}

public struct FileTransferState: Sendable, Equatable {
    public internal(set) var peers: [FilePeer] = []
    public internal(set) var transfers: [FileTransfer] = []
    public internal(set) var maximumBytes = 0
    public internal(set) var available = true
}
