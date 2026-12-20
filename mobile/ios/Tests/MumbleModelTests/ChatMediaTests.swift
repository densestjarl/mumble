// SPDX-License-Identifier: BSD-3-Clause

import Foundation
import Testing
@testable import MumbleModel

@Suite("Desktop chat attachments")
struct ChatMediaTests {
    // The synthetic, 16x16 samples are encoded with the Qt implementation
    // of Log::embedDataUrl. No personal images or network fixtures.
    func fixture(_ name: String) throws -> String {
        let url = try #require(Bundle.module.url(forResource: name, withExtension: "html", subdirectory: "Fixtures"))
        return try String(contentsOf: url, encoding: .utf8)
    }

    @Test(arguments: ["png", "gif", "webm"])
    func desktopRoundTrip(name: String) throws {
        let html = try fixture(name)
        let content = TextMessageFormatter.chatContent(fromHTML: "<b>Hello</b>" + html + "World!")
        let media = try #require(content.media.first)
        #expect(content.media.count == 1)
        #expect(content.text == "Hello\nWorld!")
        #expect(media.kind.rawValue == (name == "webm" ? "video/webm" : "image/" + name))
        var limits = ServerConfiguration()
        limits.allowHTML = true
        #expect(try media.html(for: limits) == html)
        let caseVariant = html.replacingOccurrences(of: "data:image/png", with: "DATA:IMAGE/PNG")
        #expect(TextMessageFormatter.chatContent(fromHTML: caseVariant).media == [media])
    }

    @Test func rejectRemoteUnrecognizedAndMalformedSources() throws {
        let html = try fixture("png")
        for invalid in [
            "<img src='https://example.com/image.png' alt='Outside' />",
            "<img src='file:///some/photo' />",
            "<img src='data:image/svg+xml;base64,PHN2Zy8+' />",
            html.replacingOccurrences(of: "image/png", with: "video/webm"),
            html.replacingOccurrences(of: "%2F", with: "%252F"),
            html.replacingOccurrences(of: "%2F", with: "!"),
            html.replacingOccurrences(of: "%2F", with: "%ZZ"),
            "<script>" + html + "</script>",
            "<style>" + html + "</style>",
        ] {
            #expect(TextMessageFormatter.chatContent(fromHTML: invalid).media.isEmpty)
        }
        #expect(throws: ChatMediaError.invalid) {
            try ChatMedia(kind: .webM, data: Data([0x1a, 0x45, 0xdf, 0xa3]))
        }
        let valid = try fixture("gif")
        let output = TextMessageFormatter.chatContent(fromHTML: String(repeating: valid, count: 8))
        #expect(output.media.count == ChatMedia.maximumCount)
        #expect(!output.text.isEmpty)
    }

    @Test func finalHTMLAndServerPolicyAreEnforced() throws {
        let html = try fixture("png")
        let media = try #require(TextMessageFormatter.chatContent(fromHTML: html).media.first)
        var limits = ServerConfiguration()
        #expect(throws: ChatMediaError.disabled) { try media.html(for: limits) }
        limits.allowHTML = false
        #expect(throws: ChatMediaError.disabled) { try media.html(for: limits) }
        limits.allowHTML = true
        limits.imageMessageLength = UInt32(html.utf8.count - 1)
        #expect(throws: ChatMediaError.tooLarge) { try media.html(for: limits) }
        limits.imageMessageLength = UInt32(html.utf8.count)
        #expect(try media.html(for: limits) == html)
        limits.messageLength = 1
        #expect(throws: ChatMediaError.tooLarge) { try media.html(for: limits) }
        limits.messageLength = 0
        limits.imageMessageLength = 0
        #expect(try media.html(for: limits) == html)
        #expect(throws: ChatMediaError.tooLarge) {
            try ChatMedia(kind: .jpeg, data: Data(count: ChatMedia.maximumBytes + 1))
        }
    }
}

#if canImport(ImageIO)
import ImageIO
import UniformTypeIdentifiers

extension ChatMediaTests {
    @Test func appleDecodesDesktopImagesAndBoundsFrames() throws {
        let png = try #require(TextMessageFormatter.chatContent(fromHTML: try fixture("png")).media.first)
        let gif = try #require(TextMessageFormatter.chatContent(fromHTML: try fixture("gif")).media.first)
        #expect(try ChatImage(media: png).frame(at: 0).width == 16)
        #expect(try ChatImage(media: gif).frames.count == 1)
        let expanded = try ChatImage(media: gif, expanded: true)
        #expect(expanded.frames.count == 2)
        #expect(expanded.duration > 0)
        #expect(expanded.frame(at: 0) === expanded.frames[0])
        #expect(expanded.frame(at: expanded.delays[0]) === expanded.frames[1])
        var enormous = gif.data
        enormous.replaceSubrange(6...9, with: [0xff, 0xff, 0xff, 0xff])
        #expect(throws: ChatMediaError.self) {
            try ChatImage(media: ChatMedia(kind: .gif, data: enormous), expanded: true)
        }
    }

    @Test func photoImportRemovesSourceMetadataAndPreservesAnimations() throws {
        var policy = ServerConfiguration()
        policy.allowHTML = true
        let png = try #require(TextMessageFormatter.chatContent(fromHTML: try fixture("png")).media.first)
        let image = try ChatImage(media: png).frames[0]
        let jpeg = NSMutableData()
        let file = try #require(CGImageDestinationCreateWithData(jpeg, UTType.jpeg.identifier as CFString, 1, nil))
        let tiff = [kCGImagePropertyTIFFArtist: "Synthetic Private Metadata"]
        CGImageDestinationAddImage(file, image, [kCGImagePropertyTIFFDictionary: tiff] as CFDictionary)
        #expect(CGImageDestinationFinalize(file))
        let token = Data("Synthetic Private Metadata".utf8)
        #expect((jpeg as Data).range(of: token) != nil)
        let prepared = try ChatImage.prepare(jpeg as Data, for: policy)
        #expect(prepared.data.range(of: token) == nil)
        #expect(prepared.kind == .jpeg)
        #expect(try ChatImage(media: prepared).frames[0].height == 16)
        for name in ["gif", "webm"] {
            let original = try #require(TextMessageFormatter.chatContent(fromHTML: try fixture(name)).media.first)
            #expect(try ChatImage.prepare(original.data, for: policy) == original)
        }
    }
}
#endif
