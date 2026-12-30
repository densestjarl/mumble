// SPDX-License-Identifier: BSD-3-Clause

#if canImport(ImageIO)
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Bounded thumbnails for the conversation and a larger, user-initiated
/// preview. Animation keeps a single budget across all decoded frames.
public struct ChatImage: Sendable {
    public let frames: [CGImage]
    public let delays: [TimeInterval]
    public var duration: TimeInterval { delays.reduce(0, +) }

    public func frame(at elapsed: TimeInterval) -> CGImage {
        guard frames.count > 1 else { return frames[0] }
        var time = elapsed.truncatingRemainder(dividingBy: duration)
        for (index, delay) in delays.enumerated() {
            if time < delay { return frames[index] }
            time -= delay
        }
        return frames[0]
    }

    public init(media: ChatMedia, expanded: Bool = false) throws {
        let type: UTType = switch media.kind {
        case .gif: .gif
        case .jpeg: .jpeg
        case .png: .png
        case .webM: throw ChatMediaError.invalid
        }
        let source = try Self.source(media.data, allowed: [type])
        let count = CGImageSourceGetCount(source)
        guard count > 0, count <= 100, count == 1 || type == .gif else { throw ChatMediaError.imageBudget }
        if type == .gif {
            let header = Array(media.data.prefix(10))
            let width = Int(header[6]) + (Int(header[7]) << 8)
            let height = Int(header[8]) + (Int(header[9]) << 8)
            guard width > 0, height > 0, width * height <= 24_000_000 / count else { throw ChatMediaError.imageBudget }
        }
        let frameCount = expanded ? count : 1
        let maxSide = expanded ? min(1600, Int((4_000_000.0 / Double(frameCount)).squareRoot())) : 480
        var frames: [CGImage] = []
        var delays: [TimeInterval] = []
        var remaining = expanded ? 20 * 1024 * 1024 : 2 * 1024 * 1024
        for index in 0..<frameCount {
            try Task.checkCancellation()
            let (frame, properties) = try Self.thumbnail(source, index: index, maxSide: maxSide,
                                                         pixelLimit: 24_000_000 / count)
            guard frame.bytesPerRow <= remaining / max(1, frame.height) else { throw ChatMediaError.imageBudget }
            remaining -= frame.bytesPerRow * frame.height
            frames.append(frame)
            let gif = properties[kCGImagePropertyGIFDictionary] as? [CFString: Any]
            let delay = gif?[kCGImagePropertyGIFUnclampedDelayTime] as? Double
                ?? gif?[kCGImagePropertyGIFDelayTime] as? Double ?? 0.1
            delays.append(min(10, max(0.04, delay)))
        }
        self.frames = frames
        self.delays = delays
    }

    private static func source(_ data: Data, allowed: [UTType]) throws -> CGImageSource {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, options),
              let type = CGImageSourceGetType(source), allowed.contains(where: { $0.identifier == type as String }),
              CGImageSourceGetStatus(source) == .statusComplete else { throw ChatMediaError.invalid }
        return source
    }

    private static func thumbnail(_ source: CGImageSource, index: Int, maxSide: Int,
                                  pixelLimit: Int) throws -> (CGImage, [CFString: Any]) {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, max(width, height) <= 16_384, width <= pixelLimit / height else {
            throw ChatMediaError.imageBudget
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxSide,
        ]
        guard let frame = CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary),
              max(frame.width, frame.height) <= maxSide else { throw ChatMediaError.invalid }
        return (frame, properties)
    }

    public static let maximumImportBytes = 32 * 1024 * 1024

    public static func readFile(_ url: URL) throws -> Data {
        try Task.checkCancellation()
        // A picker can return a URL with file attributes cached before
        // the provider finished replacing or downloading its contents.
        var url = url
        url.removeAllCachedResourceValues()
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard values.isRegularFile == true, let size = values.fileSize, size > 0 else { throw ChatMediaError.invalid }
        guard size <= maximumImportBytes else { throw ChatMediaError.tooLarge }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        guard let data = try file.read(upToCount: size + 1), data.count == size else {
            throw ChatMediaError.invalid
        }
        return data
    }

    /// Photos are oriented, downsampled and re-encoded from pixels. Never
    /// copy source EXIF or GPS. Preserve animations and WebM byte-for-byte.
    public static func prepare(_ data: Data, for configuration: ServerConfiguration) throws -> ChatMedia {
        try Task.checkCancellation()
        _ = try ChatMedia.validate(htmlBytes: 0, for: configuration)
        guard data.count <= maximumImportBytes else { throw ChatMediaError.tooLarge }
        if data.starts(with: [0x1a, 0x45, 0xdf, 0xa3]) || data.starts(with: "GIF".utf8) {
            let media = try ChatMedia(kind: data.first == 0x1a ? .webM : .gif, data: data)
            _ = try media.html(for: configuration)
            if media.kind == .gif { _ = try ChatImage(media: media, expanded: true) }
            return media
        }
        let source = try source(data, allowed: [.heic, .heif, .jpeg, .png, .webP])
        for size in [1600, 1024, 640, 320] {
            try Task.checkCancellation()
            let (image, _) = try thumbnail(source, index: 0, maxSide: size, pixelLimit: 50_000_000)
            for quality in [0.82, 0.55] {
                try Task.checkCancellation()
                let encoded = NSMutableData()
                guard let destination = CGImageDestinationCreateWithData(
                    encoded, UTType.jpeg.identifier as CFString, 1, nil
                ) else { throw ChatMediaError.invalid }
                CGImageDestinationAddImage(destination, image,
                                           [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
                guard CGImageDestinationFinalize(destination) else { throw ChatMediaError.invalid }
                do {
                    let media = try ChatMedia(kind: .jpeg, data: encoded as Data)
                    _ = try media.html(for: configuration)
                    return media
                } catch ChatMediaError.tooLarge {
                    continue
                }
            }
        }
        throw ChatMediaError.tooLarge
    }
}
#endif
