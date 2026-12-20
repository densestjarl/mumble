// SPDX-License-Identifier: BSD-3-Clause

import MumbleKit
import SwiftUI
import UniformTypeIdentifiers

struct SendFileView: View {
    let peer: FilePeer
    let service: FileTransfers
    let maximumBytes: Int
    let sent: (UUID) -> Void

    @State private var verification: ContactVerification?
    @State private var resetRequest: ContactVerification?
    @State private var checked = false
    @State private var choosing = false
    @State private var selected: URL?
    @State private var usePassword = false
    @State private var password = ""
    @State private var sending = false
    @State private var failure: TransferError?

    var body: some View {
        Form {
            Section {
                Label(peer.name, systemImage: "person.crop.circle").font(.headline)
                LabeledContent("Maximum size") { Text(maximumBytes.formatted(.byteCount(style: .file))) }
                if let selected {
                    Text(verbatim: selected.lastPathComponent)
                        .lineLimit(3).truncationMode(.middle)
                }
                Button("Choose file", systemImage: "doc.badge.plus") { choosing = true }
                    .disabled(maximumBytes == 0)
            } footer: {
                Text("Only this person receives the original file, including its metadata.")
            }

            Section {
                Toggle("Add a password", isOn: $usePassword)
                    .onChange(of: usePassword) { password = "" }
                if usePassword {
                    SecureField("File password", text: $password)
                }
            } footer: {
                if usePassword {
                    Text("Use 8–1,024 UTF-8 bytes. Share the password another way.")
                }
            }

            Section {
                if let failure { Text(failure.fileMessage).foregroundStyle(.red) }
                Button {
                    send()
                } label: {
                    Label("Send to \(peer.name)", systemImage: "lock.fill")
                }
                .buttonStyle(.borderedProminent)
                .disabled(!checked || selected == nil || maximumBytes == 0 ||
                          (usePassword && !FilePassword.accepts(password)))
            } footer: {
                if checked && verification == nil {
                    Text("You’ll compare safety numbers before the file is sent.")
                }
            }

            if let verification {
                FileSafetyView(verification: verification).id(verification.id)
                Section {
                    Button("Reset verification", role: .destructive) { resetRequest = verification }
                        .confirmationDialog("Reset verification for \(peer.name)?", isPresented: Binding(
                            get: { resetRequest != nil },
                            set: { if !$0 { resetRequest = nil } }
                        ), titleVisibility: .visible, presenting: resetRequest) { displayed in
                            Button("Reset verification", role: .destructive) { reset(displayed) }
                            Button("Cancel", role: .cancel) {}
                        } message: { _ in
                            Text("Confirm the identity change with this person another way first. This cancels their transfers and discards their unsaved files. Verify again on the next transfer.")
                        }
                }
            } else if !checked {
                Button("Check contact again") { Task { await checkTrust() } }
            }
        }
        .disabled(sending)
        .navigationTitle("Send privately")
        .navigationBarTitleDisplayMode(.inline)
        .task { await checkTrust() }
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.item]) { result in
            switch result {
            case .success(let url):
                selected = url
                failure = nil
            case .failure:
                selected = nil
                failure = .storage
            }
        }
    }

    private func checkTrust() async {
        checked = false
        do {
            let displayed = try await service.verifiedContact(peer)
            guard !Task.isCancelled else { return }
            verification = displayed
            checked = true
            failure = nil
        } catch {
            failure = error as? TransferError ?? .storage
        }
    }

    private func reset(_ displayed: ContactVerification) {
        sending = true
        Task {
            defer { sending = false }
            do {
                try await service.reset(displayed)
                verification = nil
                password = ""
                selected = nil
                failure = nil
            } catch {
                verification = nil
                checked = false
                failure = error as? TransferError ?? .storage
            }
        }
    }

    private func send() {
        guard let selected, checked, !sending else { return }
        sending = true
        let secret = usePassword ? try? FilePassword(password) : nil
        password = ""
        if usePassword && secret == nil {
            sending = false
            return
        }
        let mime = UTType(filenameExtension: selected.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
        Task {
            defer { sending = false }
            do {
                let id = try await service.send(selected, to: peer, mime: mime, password: secret)
                sent(id)
            } catch {
                failure = error as? TransferError ?? .storage
            }
        }
    }
}
