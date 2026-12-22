// SPDX-License-Identifier: BSD-3-Clause

import MumbleKit
import SwiftUI
import UniformTypeIdentifiers

struct SendFileView: View {
    let peer: FilePeer
    let service: FileTransfers
    let center: FileTransferCenter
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

    // Keep the presentation host alive when the exact channel membership
    // disappears while the system picker or reset dialog is open.
    private var available: Bool { center.service === service && center.peers.contains(peer) }
    private var maximumBytes: Int { center.state?.maximumBytes ?? 0 }

    var body: some View {
        Form {
            if available {
                options
            } else {
                ContentUnavailableView("Recipient unavailable", systemImage: "person.slash")
            }
        }
        .disabled(sending)
        .navigationTitle("Send privately")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: available) {
            if available { await checkTrust() }
        }
        .onChange(of: available) {
            guard !available else { return }
            choosing = false
            resetRequest = nil
            selected = nil
            password = ""
            verification = nil
            checked = false
            failure = nil
        }
        .confirmationDialog("Reset verification for \(peer.name)?", isPresented: Binding(
            get: { resetRequest != nil },
            set: { if !$0 { resetRequest = nil } }
        ), titleVisibility: .visible, presenting: resetRequest) { displayed in
            Button("Reset verification", role: .destructive) { reset(displayed) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Confirm the identity change with this person another way first. This cancels their transfers and discards their unsaved files. Verify again on the next transfer.")
        }
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.item]) { result in
            guard available else { return }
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

    @ViewBuilder private var options: some View {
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
            }
        } else if !checked {
            Button("Check contact again") { Task { await checkTrust() } }
        }
    }

    private func checkTrust() async {
        checked = false
        do {
            let displayed = try await service.verifiedContact(peer)
            guard !Task.isCancelled, available else { return }
            verification = displayed
            checked = true
            failure = nil
        } catch {
            guard !Task.isCancelled, available else { return }
            failure = error as? TransferError ?? .storage
        }
    }

    private func reset(_ displayed: ContactVerification) {
        guard available, displayed == verification else { return }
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
        guard available, let selected, checked, !sending else { return }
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
