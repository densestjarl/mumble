// SPDX-License-Identifier: BSD-3-Clause

import Foundation

/// The file protocol uses only unsigned integers, byte/text strings,
/// booleans and maps keyed by small, positive field numbers. Keep the
/// accepted CBOR grammar narrow and bound work before allocating storage.
enum Record: Equatable, Sendable {
    typealias Fields = [UInt8: Record]

    case uint(UInt64)
    case bytes(Data)
    case text(String)
    case bool(Bool)
    case map(Fields)

    static let maximumSize = 64 * 1024

    var encoded: Data {
        switch self {
        case let .uint(value): return Self.head(0, value)
        case let .bytes(value): return Self.head(2, UInt64(value.count)) + value
        case let .text(value): return Self.head(3, UInt64(value.utf8.count)) + Data(value.utf8)
        case let .bool(value): return Data([value ? 0xf5 : 0xf4])
        case let .map(fields):
            var data = Self.head(5, UInt64(fields.count))
            for (key, value) in fields.sorted(by: { $0.key < $1.key }) {
                data += Self.head(0, UInt64(key))
                data += value.encoded
            }
            return data
        }
    }

    private static func head(_ major: UInt8, _ value: UInt64) -> Data {
        let prefix = major << 5
        switch value {
        case ...23: return Data([prefix | UInt8(value)])
        case ...255: return Data([prefix | 24, UInt8(value)])
        case ...65535: return Data([prefix | 25]) + .bigEndian(UInt16(value))
        case ...0xffff_ffff: return Data([prefix | 26]) + .bigEndian(UInt32(value))
        default: return Data([prefix | 27]) + .bigEndian(value)
        }
    }

    static func decode(_ data: Data) throws -> Record {
        guard !data.isEmpty, data.count <= maximumSize else { throw TransferError.invalid }
        var reader = Reader(input: data)
        let record = try reader.read(depth: 0)
        // This also rejects non-minimal length and integer encodings.
        guard reader.input.isEmpty, record.encoded == data else { throw TransferError.invalid }
        return record
    }

    private struct Reader {
        var input: Data

        mutating func read(depth: Int) throws -> Record {
            guard depth <= 2, let header = input.popFirst() else { throw TransferError.invalid }
            if header == 0xf4 || header == 0xf5 { return .bool(header == 0xf5) }
            let code = header & 31
            guard code < 28 else { throw TransferError.invalid }
            var value = UInt64(code)
            if code >= 24 {
                let width = 1 << (code - 24)
                guard input.count >= width else { throw TransferError.invalid }
                value = input.prefix(width).reduce(0) { $0 << 8 | UInt64($1) }
                input = input.dropFirst(width)
            }
            switch header >> 5 {
            case 0: return .uint(value)
            case 2, 3:
                guard value <= input.count else { throw TransferError.invalid }
                let bytes = Data(input.prefix(Int(value)))
                input = input.dropFirst(Int(value))
                if header >> 5 == 2 { return .bytes(bytes) }
                guard let text = String(data: bytes, encoding: .utf8) else { throw TransferError.invalid }
                return .text(text)
            case 5:
                guard depth < 2, value <= 17 else { throw TransferError.invalid }
                var fields = Fields()
                var last: UInt8 = 0
                for _ in 0..<value {
                    guard let key = input.popFirst(), key > last, key <= 17 else { throw TransferError.invalid }
                    last = key
                    fields[key] = try read(depth: depth + 1)
                }
                return .map(fields)
            default: throw TransferError.invalid
            }
        }
    }
}

extension Dictionary where Key == UInt8, Value == Record {
    func bytes(_ key: UInt8, count: Int) throws -> Data {
        guard case .bytes(let data) = self[key], data.count == count else { throw TransferError.invalid }
        return data
    }

    func number(_ key: UInt8) throws -> UInt64 {
        guard case .uint(let value) = self[key] else { throw TransferError.invalid }
        return value
    }

    func checkSuite() throws {
        guard self[1] == .uint(1), self[2] == .text(Suite.name) else { throw TransferError.invalid }
    }
}

/// The decimal fallback and binary QR payload must match the desktop
/// client regardless of who initiated the transfer.
public struct FileSafetyNumber: Equatable, Sendable {
    public let digits: String
    public let qrPayload: Data

    init(local: Data, peer: Data) throws {
        guard local.count == 48, peer.count == 48 else { throw TransferError.invalid }
        let (low, high) = local.lexicographicallyPrecedes(peer) ? (local, peer) : (peer, local)
        let size = Data.bigEndian(UInt16(48))
        let hash = Suite.digest(Data("PQShield-safety-number-v1".utf8), Data(Suite.name.utf8), size, low, size, high)
        qrPayload = Record.map([1: .uint(1), 2: .text(Suite.name), 3: .bytes(low), 4: .bytes(high), 5: .bytes(hash)]).encoded
        // Display the first 192 bits as twelve zero-padded groups of five.
        var groups = [Int](repeating: 0, count: 12)
        for byte in hash.prefix(24) {
            var carry = Int(byte)
            for i in groups.indices.reversed() {
                let value = groups[i] * 256 + carry
                groups[i] = value % 100_000
                carry = value / 100_000
            }
        }
        digits = groups.map { String(format: "%05d", $0) }.joined(separator: " ")
    }
}
