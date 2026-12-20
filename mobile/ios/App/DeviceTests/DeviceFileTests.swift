// SPDX-License-Identifier: BSD-3-Clause

import Foundation
import Security
import Testing
import UIKit
import Vision
@testable import MumbleFiles
@testable import NobleChat

@Suite("Files on a signed device", .serialized)
struct DeviceFileTests {
    @Test func identityAndContactSurviveReopening() throws {
        // Never use the app's real service or enumerate existing items.
        let service = "NobleChat.DeviceTests.\(UUID().uuidString)"
        let scope: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecUseDataProtectionKeychain as String: true
        ]
        defer { SecItemDelete(scope as CFDictionary) }
        let first = FileTrust(storage: DeviceSecrets(service: service))
        let original = try first.identity()
        let contact = try FileContact(serverCertificate: Data("fixture".utf8), username: "Test peer")
        let pin = try first.confirm(Data(repeating: 17, count: 48), for: contact, expected: nil, approved: true)
        let reopened = FileTrust(storage: DeviceSecrets(service: service))
        let restored = try reopened.identity()
        let identical = original.fingerprint == restored.fingerprint
        #expect(identical)
        try reopened.require(pin, for: contact)
        try reopened.reset(contact, expected: pin)
        #expect(try first.pin(for: contact) == nil)

        var query = scope
        query[kSecAttrAccount as String] = "identity"
        query[kSecReturnAttributes as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        try #require(status == errSecSuccess)
        let attributes = try #require(result as? [String: Any])
        let policy = try #require(attributes[kSecAttrAccessible as String] as? String)
        #expect(policy == (kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String))
    }

    @Test func publishedFileUsesCompleteProtection() throws {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: folder) }
        let bytes = Data("synthetic test document".utf8)
        let layout = try FileLayout(name: "sample.txt", mime: "text/plain", size: bytes.count,
                                    chunkSize: 65536, limit: bytes.count)
        try TransferDiskFile.publish(layout, in: folder) { try $0.write(bytes, at: 0) }
        let url = folder.appendingPathComponent(layout.name)
        let attributes = try fm.attributesOfItem(atPath: url.path)
        #expect(attributes[.protectionKey] as? FileProtectionType == .complete)
        #expect(try Data(contentsOf: url) == bytes)
        #expect(throws: TransferError.alreadyExists) {
            try TransferDiskFile.publish(layout, in: folder) { _ in Issue.record("Existing file was opened") }
        }
    }

    @Test @MainActor func displayedQRCodeContainsTheDesktopRecord() throws {
        let number = try FileSafetyNumber(local: Data(0..<48), peer: Data(48..<96))
        let code = try #require(FileSafetyView.qrImage(number.qrPayload))
        // Render at integer scale with a white quiet zone. No camera or
        // photo library access is needed to exercise Apple's QR reader.
        let side = CGFloat(code.width + 8) * 6
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { renderer in
            renderer.cgContext.interpolationQuality = .none
            UIColor.white.setFill()
            renderer.fill(CGRect(x: 0, y: 0, width: side, height: side))
            UIImage(cgImage: code).draw(in: CGRect(x: 24, y: 24, width: side - 48, height: side - 48))
        }
        let raster = try #require(image.cgImage)
        let scan = VNDetectBarcodesRequest()
        scan.symbologies = [.qr]
        try VNImageRequestHandler(cgImage: raster).perform([scan])
        let detected = try #require(scan.results?.first)
        #expect(detected.payloadData == number.qrPayload)
    }
}
