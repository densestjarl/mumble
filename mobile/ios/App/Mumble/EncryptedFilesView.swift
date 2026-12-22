// SPDX-License-Identifier: BSD-3-Clause

import MumbleKit
import SwiftUI

private extension AppModel {
    var presentableFileCenter: FileTransferCenter? {
        connectionState == .connected && pendingChannel == nil ? fileCenter : nil
    }
}

extension View {
    func encryptedFiles(conversation: Conversation? = nil) -> some View {
        modifier(EncryptedFilesPresentation(conversation: conversation))
    }
}

/// Keep the sheet on the screen's content. The toolbar button itself
/// disappears when an invite or reconnect changes the active session.
private struct EncryptedFilesPresentation: ViewModifier {
    @Environment(AppModel.self) private var model
    @State private var presented: FileTransferCenter?
    let conversation: Conversation?

    func body(content: Content) -> some View {
        content
            .toolbar {
                if let center = model.presentableFileCenter {
                    ToolbarItem(placement: .topBarTrailing) { button(for: center) }
                }
            }
            .sheet(item: $presented) { selected in
                EncryptedFilesView(center: selected, conversation: conversation)
            }
            .onChange(of: model.presentableFileCenter?.id) {
                if presented !== model.presentableFileCenter { presented = nil }
            }
    }

    private func button(for center: FileTransferCenter) -> some View {
        Button { presented = center } label: {
            Image(systemName: center.hasOpenTransfers ? "lock.doc.fill" : "lock.doc")
                .overlay(alignment: .topTrailing) {
                    if center.needsAction > 0 {
                        Text(verbatim: "\(center.needsAction)")
                            .font(.caption2.bold()).foregroundStyle(.white)
                            .padding(.horizontal, 4).background(.red, in: Capsule())
                            .offset(x: 8, y: -7)
                    }
                }
        }
        .accessibilityLabel("Encrypted files")
        .accessibilityValue(center.needsAction > 0 ? Text("\(center.needsAction) pending") : Text(verbatim: ""))
    }
}

private enum FilePage: Hashable {
    case person(FilePeer)
    case transfer(UUID)
}

private struct EncryptedFilesView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let center: FileTransferCenter
    let conversation: Conversation?
    @State private var path: [FilePage] = []
    @State private var confirmDisable = false

    var body: some View {
        NavigationStack(path: $path) {
            List {
                if let error = center.error {
                    Text(error.fileMessage).foregroundStyle(.red)
                }
                if !model.server.configuration.supportsFileTransfers {
                    ContentUnavailableView("Encrypted files unavailable", systemImage: "lock.slash",
                        description: Text("This server does not support private file transfers."))
                } else if center.changing || (center.service != nil && center.state == nil) {
                    ProgressView("Updating file transfers…")
                } else if center.service != nil {
                    enabled
                } else {
                    introduction
                }
            }
            .navigationTitle("Encrypted files")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .navigationDestination(for: FilePage.self) { page in
                if let service = center.service {
                    switch page {
                    case .person(let peer):
                        if center.peers.contains(peer), let state = center.state {
                            SendFileView(peer: peer, service: service, maximumBytes: state.maximumBytes) { id in
                                if path.last == page, center.service === service { path = [.transfer(id)] }
                            }
                        } else {
                            ContentUnavailableView("Recipient unavailable", systemImage: "person.slash")
                        }
                    case .transfer(let id):
                        if let transfer = center.transfers.first(where: { $0.id == id }) {
                            FileTransferDetail(transfer: transfer, service: service,
                                               canReviewContact: center.peers.contains(transfer.peer)) {
                                path.append(.person(transfer.peer))
                            }
                            .id(transfer.id)
                        } else {
                            ContentUnavailableView("Transfer closed", systemImage: "doc")
                        }
                    }
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { ChatVoiceBar() }
        .onChange(of: model.presentableFileCenter?.id, initial: true) {
            if model.presentableFileCenter !== center { dismiss() }
        }
        .onChange(of: center.service == nil) {
            if center.service == nil { path.removeAll() }
        }
        .confirmationDialog("Turn off encrypted files?", isPresented: $confirmDisable, titleVisibility: .visible) {
            Button("Stop transfers and discard unsaved files", role: .destructive) { center.setEnabled(false) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This ends open transfers and removes downloads you haven’t saved.")
        }
    }

    private var introduction: some View {
        Section {
            Label("Send a file to one person", systemImage: "lock.shield")
                .font(.headline)
            Text("File names and contents are encrypted end to end. The server can see who exchanges data, when and how much.")
            Text("Compare a safety number with new contacts. This device remembers verified contacts in the Keychain.")
            Button("Enable for this connection") { center.setEnabled(true) }
                .buttonStyle(.borderedProminent)
        } footer: {
            Text("People in your channel can offer files while this is on. Reconnecting turns it off.")
        }
    }

    @ViewBuilder private var enabled: some View {
        let active = center.transfers.filter { !$0.phase.isFinished }
        let history = center.transfers.filter { $0.phase.isFinished }
        if !active.isEmpty {
            Section("Transfers") {
                rows(active.filter { $0.phase.needsAction })
                rows(active.filter { !$0.phase.needsAction })
            }
        }
        Section {
            if let conversation, conversation.isDirect {
                if let peer = model.server.fileRecipient(in: conversation, connection: center.id),
                   center.peers.contains(peer) {
                    recipient(peer)
                } else {
                    Text("This contact is unavailable for encrypted files.").foregroundStyle(.secondary)
                }
            } else if center.peers.isEmpty {
                Text("No one else in this channel has encrypted files on.").foregroundStyle(.secondary)
            } else {
                ForEach(center.peers) { peer in recipient(peer) }
            }
        } header: {
            Text("Send privately")
        } footer: {
            Text("Both people must stay in the same voice channel. Save downloads before leaving or disconnecting.")
        }
        if !history.isEmpty {
            Section("Recent transfers") { rows(history) }
        }
        Section {
            Button("Turn off encrypted files", role: .destructive) {
                if center.hasOpenTransfers { confirmDisable = true }
                else { center.setEnabled(false) }
            }
        }
    }

    private func recipient(_ peer: FilePeer) -> some View {
        NavigationLink(value: FilePage.person(peer)) {
            Label(peer.name, systemImage: "person.crop.circle").lineLimit(2)
        }
    }

    private func rows(_ transfers: [FileTransfer]) -> some View {
        ForEach(transfers) { transfer in
            NavigationLink(value: FilePage.transfer(transfer.id)) {
                FileTransferSummary(transfer: transfer)
            }
        }
    }
}
