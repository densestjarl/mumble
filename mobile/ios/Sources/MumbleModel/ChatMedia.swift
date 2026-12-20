// SPDX-License-Identifier: BSD-3-Clause

import Foundation

public enum ChatMediaError: Error, Equatable, LocalizedError {
    case disabled
    case tooLarge
    case invalid
    case imageBudget

    public var errorDescription: String? {
        switch self {
        case .disabled: String(localized: "This server does not allow inline media.", bundle: .module)
        case .tooLarge: String(localized: "This attachment is too large for chat.", bundle: .module)
        case .invalid: String(localized: "This media format is unsupported or damaged.", bundle: .module)
        case .imageBudget: String(localized: "The image is too large to preview safely.", bundle: .module)
        }
    }
}

/// Only embedded, typed bytes cross the chat UI boundary. HTML and remote
/// URLs are never passed to a web view or a networking API.
public struct ChatMedia: Sendable, Equatable {
    public enum Kind: String, Sendable, CaseIterable {
        case png = "image/png"
        case jpeg = "image/jpeg"
        case gif = "image/gif"
        case webM = "video/webm"
    }

    public static let maximumHTMLBytes = 2 * 1024 * 1024
    public static let maximumBytes = maximumHTMLBytes * 3 / 4
    public static let maximumCount = 4

    public let kind: Kind
    public let data: Data

    public var title: String {
        switch kind {
        case .webM: String(localized: "WebM video", bundle: .module)
        case .gif: "GIF"
        default: String(localized: "Photo", bundle: .module)
        }
    }

    public init(kind: Kind, data: Data) throws {
        guard data.count <= Self.maximumBytes else { throw ChatMediaError.tooLarge }
        // This is a type check only. ImageIO checks the actual image and
        // the decoded footprint before creating pixels on Apple platforms.
        let valid = switch kind {
        case .png:
            data.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]) && data.count >= 33
        case .jpeg:
            data.starts(with: [0xff, 0xd8, 0xff]) && data.count > 4
        case .gif:
            (data.starts(with: "GIF87a".utf8) || data.starts(with: "GIF89a".utf8)) && data.count >= 13
        case .webM:
            // EBML signature and the WebM DocType, not arbitrary Matroska.
            data.starts(with: [0x1a, 0x45, 0xdf, 0xa3])
                && data.prefix(256).range(of: Data([0x42, 0x82, 0x84] + Array("webm".utf8))) != nil
        }
        guard valid else { throw ChatMediaError.invalid }
        self.kind = kind
        self.data = data
    }

    init?(source: String) {
        guard !Task.isCancelled, source.utf8.count <= Self.maximumHTMLBytes,
              let comma = source.prefix(48).firstIndex(of: ",") else { return nil }
        let header = source[..<comma].lowercased()
        guard let kind = Kind.allCases.first(where: { header == "data:\($0.rawValue);base64" }),
              let body = source[source.index(after: comma)...].removingPercentEncoding else { return nil }
        // Qt wraps at 72 columns and percent-escapes +, / and =. Do not
        // ignore arbitrary invalid characters or decode a second time.
        let bytes = body.utf8.filter { $0 != 0x20 && $0 != 0x0a && $0 != 0x0d && $0 != 0x09 }
        guard !Task.isCancelled, let data = Data(base64Encoded: Data(bytes)), let media = try? Self(kind: kind, data: data) else {
            return nil
        }
        self = media
    }

    /// Match Log::embedDataUrl. Murmur measures the entire markup, and
    /// separately measures the document with the src attribute removed.
    @discardableResult
    public static func validate(htmlBytes: Int, for configuration: ServerConfiguration) throws -> Int {
        guard configuration.allowHTML == true else { throw ChatMediaError.disabled }
        let imageLimit = Int(configuration.imageMessageLength ?? 1_048_576)
        let limit = imageLimit == 0 ? Self.maximumHTMLBytes : min(Self.maximumHTMLBytes, imageLimit)
        let textLimit = Int(configuration.messageLength ?? 0)
        // QXmlStreamWriter includes both its XML declaration and final newline.
        let stripped = "<?xml version=\"1.0\"?><document><img/></document>\n"
        guard htmlBytes <= limit, textLimit == 0 || textLimit >= stripped.utf8.count else {
            throw ChatMediaError.tooLarge
        }

        return limit
    }

    public func html(for configuration: ServerConfiguration) throws -> String {
        try Task.checkCancellation()
        let limit = try Self.validate(htmlBytes: 0, for: configuration)
        var bytes = Array("<img src=\"data:\(kind.rawValue);base64,".utf8)
        let suffix = "\" />".utf8
        guard bytes.count + ((data.count + 2) / 3) * 4 + suffix.count <= limit else { throw ChatMediaError.tooLarge }
        bytes.reserveCapacity(min(limit, data.count * 3 / 2 + 64))
        for (i, byte) in data.base64EncodedData().enumerated() {
            if i.isMultiple(of: 16_384) { try Task.checkCancellation() }
            if i > 0 && i.isMultiple(of: 72) { bytes.append(0x0a) }
            switch byte {
            case 43: bytes.append(contentsOf: "%2B".utf8)
            case 47: bytes.append(contentsOf: "%2F".utf8)
            case 61: bytes.append(contentsOf: "%3D".utf8)
            default: bytes.append(byte)
            }
            guard bytes.count + suffix.count <= limit else { throw ChatMediaError.tooLarge }
        }
        bytes.append(contentsOf: suffix)
        return String(decoding: bytes, as: UTF8.self)
    }
}
