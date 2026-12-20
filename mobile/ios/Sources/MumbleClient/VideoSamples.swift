// SPDX-License-Identifier: BSD-3-Clause

#if canImport(CoreMedia)
import CoreMedia
import Foundation

/// Build display-immediate samples. The format is validated against the
/// actual H.264 parameter sets before passing any bytes to a decoder.
public struct VideoSamples {
    private var format: CMVideoFormatDescription?
    private var sps = Data()
    private var pps = Data()

    public init() {}

    public mutating func make(_ sample: H264Sample) -> CMSampleBuffer? {
        let candidate: CMVideoFormatDescription?
        if sps == sample.sps && pps == sample.pps {
            candidate = format
        } else {
            guard sample.isIDR else { return nil }
            candidate = Self.description(sample)
        }
        guard let format = candidate else { return nil }
        let size = CMVideoFormatDescriptionGetDimensions(format)
        let visible = CMVideoFormatDescriptionGetPresentationDimensions(format, usePixelAspectRatio: false,
                                                                         useCleanAperture: true)
        guard size.width > 0, size.height > 0, size.width <= 4096, size.height <= 4096,
              Int64(size.width) * Int64(size.height) <= 4096 * 2176,
              visible.width == CGFloat(sample.width), visible.height == CGFloat(sample.height) else { return nil }

        // Commit a changed format only after validating its actual dimensions.
        self.format = format
        sps = sample.sps
        pps = sample.pps
        var storage: CMBlockBuffer?
        let length = sample.bytes.count
        guard CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: length,
                                                  blockAllocator: kCFAllocatorDefault, customBlockSource: nil,
                                                  offsetToData: 0, dataLength: length, flags: 0,
                                                  blockBufferOut: &storage) == noErr, let storage else { return nil }
        let copied = sample.bytes.withUnsafeBytes { raw -> Bool in
            guard let address = raw.baseAddress else { return false }
            return CMBlockBufferReplaceDataBytes(with: address, blockBuffer: storage,
                                                   offsetIntoDestination: 0, dataLength: length) == noErr
        }
        guard copied else { return nil }
        var buffer: CMSampleBuffer?
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()),
                                        decodeTimeStamp: .invalid)
        var bytes = length
        guard CMSampleBufferCreateReady(allocator: nil, dataBuffer: storage, formatDescription: format, sampleCount: 1,
                                         sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 1,
                                         sampleSizeArray: &bytes, sampleBufferOut: &buffer) == noErr, let buffer,
              let attachments = CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: true)
                as? [NSMutableDictionary], let first = attachments.first else { return nil }
        first[kCMSampleAttachmentKey_DisplayImmediately] = true
        first[kCMSampleAttachmentKey_NotSync] = !sample.isIDR
        return buffer
    }

    private static func description(_ sample: H264Sample) -> CMVideoFormatDescription? {
        var format: CMVideoFormatDescription?
        let valid = sample.sps.withUnsafeBytes { sps in
            sample.pps.withUnsafeBytes { pps in
                guard let first = sps.bindMemory(to: UInt8.self).baseAddress,
                      let second = pps.bindMemory(to: UInt8.self).baseAddress else { return false }
                return CMVideoFormatDescriptionCreateFromH264ParameterSets(
                    allocator: nil, parameterSetCount: 2, parameterSetPointers: [first, second],
                    parameterSetSizes: [sps.count, pps.count], nalUnitHeaderLength: 4,
                    formatDescriptionOut: &format
                ) == noErr
            }
        }
        return valid ? format : nil
    }
}
#endif
