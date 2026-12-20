// SPDX-License-Identifier: BSD-3-Clause

import CoreImage.CIFilterBuiltins
import MumbleKit
import SwiftUI

/// The QR code carries the same binary safety record as the desktop client.
/// The text is always available, including when QR rendering fails.
struct FileSafetyView: View {
    let verification: ContactVerification
    var transfer: FileTransfer?
    var approve: (() -> Void)?
    @State private var confirming = false

    var body: some View {
        Section {
            if approve != nil {
                Text("Compare every group with \(verification.peer.name) in person or over another trusted connection. Cancel if anything differs.")
            }
            if approve != nil, transfer?.incoming == false {
                Text("On desktop, your contact can right-click your name and choose “Show file safety number” or “Verify file identity”.")
            }
            FileSafetyCode(number: verification.number)
            if let approve, let transfer {
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    let seconds = transfer.verificationSeconds() ?? 0
                    HStack {
                        Button("Numbers match") { confirming = true }
                            .buttonStyle(.borderedProminent).disabled(seconds == 0)
                        Spacer()
                        Text("\(seconds) s left").monospacedDigit().foregroundStyle(.secondary)
                    }
                }
                    .confirmationDialog("Verify \(verification.peer.name)?", isPresented: $confirming, titleVisibility: .visible) {
                        Button("Verify and continue", action: approve)
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text("Confirm only if you compared the full safety number with this person.")
                    }
            }
        } header: {
            if approve == nil { Text("Saved safety number") }
            else { Text("Verify contact") }
        } footer: {
            if approve != nil { Text("If time runs out, start the transfer again.") }
        }
    }

    static func qrImage(_ bytes: Data) -> CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = bytes
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        return CIContext().createCGImage(output, from: output.extent)
    }
}

struct FileSafetyCode: View {
    let number: FileSafetyNumber
    @State private var code: CGImage?
    @State private var showCode = false

    var body: some View {
        Text(verbatim: number.digits)
            .font(.body.monospaced().weight(.medium))
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .environment(\.layoutDirection, .leftToRight)
            .speechSpellsOutCharacters()
        DisclosureGroup("Show QR code", isExpanded: $showCode) {
            if showCode {
                if let code {
                    Image(decorative: code, scale: 1)
                        .resizable().interpolation(.none).scaledToFit()
                        .frame(maxWidth: 260).padding(20).background(.white)
                        .frame(maxWidth: .infinity)
                } else {
                    Text("QR code unavailable. Compare the numbers above.")
                }
            }
        }
        .onChange(of: showCode) {
            if showCode && code == nil { code = FileSafetyView.qrImage(number.qrPayload) }
        }
    }
}
