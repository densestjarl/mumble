// SPDX-License-Identifier: BSD-3-Clause

import Foundation

/// One AVCC sample, with parameter sets carried out of band as Core Media
/// expects. The desktop encoder produces one Annex B access unit per frame.
public struct H264Sample: Sendable {
    public let width: Int
    public let height: Int
    public let isIDR: Bool
    let sps: Data
    let pps: Data
    let bytes: Data
}

/// Parse off the main and voice actors. Never depend on the remote keyframe
/// flag to resume decoding after a gap: look for an actual IDR NAL unit.
public actor H264Stream {
    private var previous: UInt64?
    private var parameters: (sps: Data, pps: Data, width: Int, height: Int)?

    public init() {}

    public func reset() {
        previous = nil
        parameters = nil
    }

    public func convert(_ frame: VideoFrame) -> H264Sample? {
        if let previous, frame.number != previous &+ 1 { reset() }
        previous = frame.number
        guard let sample = parse(frame) else {
            reset()
            return nil
        }
        return sample
    }

    private func parse(_ frame: VideoFrame) -> H264Sample? {
        let bytes = Array(frame.data)
        var starts: [(offset: Int, end: Int)] = []
        var zeros = 0
        for (index, byte) in bytes.enumerated() {
            if byte == 0 {
                zeros += 1
                continue
            }
            if byte == 1 && zeros >= 2 {
                guard starts.count < 256 else { return nil }
                if starts.isEmpty && index != zeros { return nil }
                starts.append((index + 1, index - zeros))
            }
            zeros = 0
        }

        var sps: Data?
        var pps: Data?
        var pictureType: UInt8?
        var output = Data(capacity: bytes.count)
        for (i, unit) in starts.enumerated() {
            let end = i + 1 < starts.count ? starts[i + 1].end : bytes.count - zeros
            guard unit.offset < end, bytes[unit.offset] & 0x80 == 0 else { return nil }
            let type = bytes[unit.offset] & 0x1f
            let nal = bytes[unit.offset..<end]
            switch type {
            case 7:
                guard sps == nil, (4...4096).contains(nal.count) else { return nil }
                sps = Data(nal)
            case 8:
                guard pps == nil, (2...4096).contains(nal.count) else { return nil }
                pps = Data(nal)
            case 1, 5:
                guard pictureType == nil || type == pictureType, nal.count > 1 else { return nil }
                pictureType = type
                var size = UInt32(nal.count).bigEndian
                withUnsafeBytes(of: &size) { output.append(contentsOf: $0) }
                output.append(contentsOf: nal)
            case 6, 9, 12:
                // Supplemental information, access unit delimiter, filler.
                continue
            default: return nil
            }
        }
        guard let pictureType else { return nil }
        if let sps, let pps, pictureType == 5 {
            parameters = (sps, pps, frame.width, frame.height)
        } else if sps != nil || pps != nil {
            return nil
        }
        guard let parameters, parameters.width == frame.width, parameters.height == frame.height else { return nil }
        return H264Sample(width: frame.width, height: frame.height, isIDR: pictureType == 5,
                          sps: parameters.sps, pps: parameters.pps, bytes: output)
    }
}
