// SPDX-License-Identifier: BSD-3-Clause

import MumbleKit
import SwiftUI
import UniformTypeIdentifiers

extension TransferError {
    var fileMessage: LocalizedStringKey {
        switch self {
        case .invalid: "File verification failed. Ask the sender to try again."
        case .changedIdentity: "This contact’s identity changed. The transfer was blocked. Check with them another way before resetting verification."
        case .unavailable: "The connection or channel changed, or the contact is no longer available."
        case .tooLarge: "This file exceeds the transfer limit."
        case .unsafeName: "Choose a visible file name without slashes, colons or control characters."
        case .busy: "Finish or close another transfer first."
        case .timedOut: "The transfer timed out. Start a new one to try again."
        case .rejected: "The contact or server declined the transfer."
        case .storage: "Check that the device is unlocked, the location is accessible and there’s enough free space."
        case .alreadyExists: "A file with this name already exists. Choose another name or folder."
        case .sourceChanged: "The file changed while it was being prepared. Choose it again."
        }
    }
}

private extension FileTransfer {
    var status: LocalizedStringKey {
        switch phase {
        case .preparing: "Preparing file…"
        case .handshaking: "Waiting for contact…"
        case .comparing, .verify: "Compare safety numbers"
        case .password: "Password needed"
        case .transferring: incoming ? "Receiving…" : "Sending…"
        case .checking: "Checking file…"
        case .awaitingReceipt: "Waiting for verified delivery…"
        case .delivered: "Delivered"
        case .ready: "Ready to save"
        case .saving: "Saving…"
        case .saved: "Saved"
        case .discarded: "Discarded"
        case .cancelled: "Cancelled"
        case .failed(.changedIdentity): "Identity changed"
        case .failed: "Transfer failed"
        }
    }
}

struct FileTransferSummary: View {
    let transfer: FileTransfer

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label {
                if transfer.incoming { Text("From \(transfer.peer.name)") }
                else { Text("To \(transfer.peer.name)") }
            } icon: {
                Image(systemName: transfer.incoming ? "arrow.down.left" : "arrow.up.right")
            }
            .font(.headline)
            if let name = transfer.name {
                Text(verbatim: name).font(.subheadline).lineLimit(2).truncationMode(.middle)
            }
            statusBar
            if transfer.phase == .transferring, transfer.size > 0 {
                ProgressView(value: Double(transfer.bytes), total: Double(transfer.size))
            }
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .combine)
    }

    private var statusBar: some View {
        HStack {
            Text(transfer.status)
                .foregroundStyle(transfer.phase.needsAction ? Color.accentColor : Color.secondary)
            Spacer(minLength: 4)
            if transfer.protected {
                Image(systemName: "key.fill").accessibilityLabel("Password protected")
            }
            if transfer.size > 0 {
                Text(transfer.size.formatted(.byteCount(style: .file))).foregroundStyle(.secondary)
            }
        }
        .font(.footnote)
    }
}

struct FileTransferDetail: View {
    @Environment(\.dismiss) private var dismiss
    let transfer: FileTransfer
    let service: FileTransfers
    let canReviewContact: Bool
    let reviewContact: () -> Void
    @State private var confirmDiscard = false
    @State private var exportName = ""
    @State private var chooseFolder = false
    @State private var pickerFailed = false

    var body: some View {
        Form {
            Section { FileTransferSummary(transfer: transfer) }
            switch transfer.phase {
            case .handshaking where !transfer.incoming:
                Text("If your contact is waiting for a number, ask them to choose “Let sender compare” on desktop. On older versions, ask them to send the first file.")
            case .comparing(let number):
                Section {
                    Text("Compare every group over a trusted connection. If they match, ask your contact to confirm first. Cancel if anything differs.")
                    FileSafetyCode(number: number)
                } footer: {
                    Text("Waiting for your contact to confirm. No file has been sent.")
                }
            case .verify(let verification):
                FileSafetyView(verification: verification, transfer: transfer) {
                    Task { await service.approve(verification) }
                }
                .id(verification.id)
            case .password(let remaining):
                FilePasswordPrompt(remaining: remaining) { password in
                    Task { await service.unlock(transfer.id, password: password) }
                }
            case .ready:
                saveOptions
            case .delivered:
                Text("Your contact’s device verified the whole file. The receipt does not indicate whether they saved or opened it.")
            case .failed(let error):
                Section {
                    Text(error.fileMessage).foregroundStyle(.red)
                    if error == .changedIdentity && canReviewContact {
                        Button("Review saved verification", action: reviewContact)
                    }
                }
            default: EmptyView()
            }
            Section {
                if transfer.phase.isFinished {
                    Button("Dismiss transfer") {
                        dismiss()
                        Task { await service.dismiss(transfer.id) }
                    }
                } else if transfer.phase == .ready {
                    Button("Discard download", role: .destructive) { confirmDiscard = true }
                        .confirmationDialog("Discard this download?", isPresented: $confirmDiscard, titleVisibility: .visible) {
                            Button("Discard download", role: .destructive) { cancel() }
                            Button("Cancel", role: .cancel) {}
                        }
                } else if transfer.phase != .saving {
                    Button("Cancel transfer", role: .destructive) { cancel() }
                }
            }
        }
        .navigationTitle("File transfer")
        .navigationBarTitleDisplayMode(.inline)
        // The form survives phase changes while the Files UI is open.
        .fileImporter(isPresented: $chooseFolder, allowedContentTypes: [.folder]) { result in
            guard transfer.phase == .ready else { return }
            switch result {
            case .success(let folder):
                let chosenName = exportName
                Task { await service.save(transfer.id, in: folder, as: chosenName) }
            case .failure: pickerFailed = true
            }
        }
        .onChange(of: transfer.phase == .ready) {
            if transfer.phase != .ready {
                chooseFolder = false
                confirmDiscard = false
                pickerFailed = false
            }
        }
    }

    private var saveOptions: some View {
        Section {
            TextField("Save as", text: $exportName)
                .autocorrectionDisabled().textInputAutocapitalization(.never)
                .onAppear { if exportName.isEmpty { exportName = transfer.suggestedName ?? "" } }
            Button("Choose folder and save", systemImage: "folder") {
                pickerFailed = false
                chooseFolder = true
            }
            .disabled(exportName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            if let error = transfer.saveError {
                Text(error.fileMessage).foregroundStyle(.red)
            } else if pickerFailed {
                Text(TransferError.storage.fileMessage).foregroundStyle(.red)
            }
        } footer: {
            Text("Only save files you expect. Existing files are never overwritten.")
        }
    }

    private func cancel() {
        Task { await service.cancel(transfer.id) }
    }
}

private struct FilePasswordPrompt: View {
    let remaining: Int
    let unlock: (FilePassword) -> Void
    @State private var text = ""

    var body: some View {
        Section {
            SecureField("File password", text: $text)
            Button("Unlock file") {
                guard let password = try? FilePassword(text) else { return }
                text = ""
                unlock(password)
            }
            .disabled(!FilePassword.accepts(text))
        } footer: {
            if remaining == 1 { Text("Password did not match. One attempt left.") }
            else if remaining < 5 { Text("Password did not match. \(remaining) attempts left.") }
            else { Text("Enter the password shared by the sender. You have five attempts.") }
            if !text.isEmpty && !FilePassword.accepts(text) {
                Text("The password must be 8–1,024 UTF-8 bytes.")
            }
        }
    }
}
