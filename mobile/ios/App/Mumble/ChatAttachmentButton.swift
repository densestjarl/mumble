// SPDX-License-Identifier: BSD-3-Clause

import CoreTransferable
import MumbleKit
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    static var chatWebM: UTType {
        UTType(filenameExtension: "webm") ?? UTType(importedAs: "org.webmproject.webm", conformingTo: .movie)
    }
}

private struct PickedImage: Transferable {
    let data: Data
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .image) { item in
            PickedImage(data: try ChatImage.readFile(item.file))
        }
    }
}

private struct AttachmentDraft: Identifiable {
    let id = UUID()
    let media: ChatMedia
    let conversation: Conversation
}

struct ChatAttachmentButton: View {
    @Environment(AppModel.self) private var model
    let conversation: Conversation
    @State private var showPhotos = false
    @State private var showFiles = false
    @State private var selection: PhotosPickerItem?
    @State private var selectionTask: Task<Void, Never>?
    @State private var draft: AttachmentDraft?
    @State private var failure: String?

    var body: some View {
        Menu {
            if model.server.configuration.allowHTML == true {
                Button("Photo Library", systemImage: "photo.on.rectangle") { showPhotos = true }
                Button("Image, GIF or WebM", systemImage: "folder") { showFiles = true }
            } else {
                Text("Inline media disabled by server")
            }
        } label: {
            if selectionTask != nil {
                ProgressView()
            } else {
                Image(systemName: "plus.circle").font(.title2)
            }
        }
        .frame(width: 44, height: 44)
        .disabled(selectionTask != nil)
        .accessibilityLabel("Attach media")
        .photosPicker(isPresented: $showPhotos, selection: $selection, matching: .images, preferredItemEncoding: .current)
        .onChange(of: selection) {
            guard let item = selection else { return }
            selection = nil
            prepare {
                guard let image = try await item.loadTransferable(type: PickedImage.self) else {
                    throw ChatMediaError.invalid
                }
                return image.data
            }
        }
        .fileImporter(isPresented: $showFiles, allowedContentTypes: [.image, .chatWebM]) { result in
            prepare {
                let url = try result.get()
                let accessed = url.startAccessingSecurityScopedResource()
                defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                return try ChatImage.readFile(url)
            }
        }
        .sheet(item: $draft) { draft in
            AttachmentViewer(media: draft.media, recipient: draft.conversation)
        }
        .alert("Can’t attach media", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK", role: .cancel) { failure = nil }
        } message: {
            Text(verbatim: failure ?? "")
        }
        .onDisappear { selectionTask?.cancel() }
    }

    private func prepare(_ load: @escaping @Sendable () async throws -> Data) {
        let original = conversation
        let policy = model.server.configuration
        selectionTask = Task {
            defer { selectionTask = nil }
            do {
                let data = try await load()
                try Task.checkCancellation()
                let media = try await Task.detached { try ChatImage.prepare(data, for: policy) }.value
                try Task.checkCancellation()
                guard model.canSend(in: original) else { throw ClientError.recipientUnavailable }
                draft = AttachmentDraft(media: media, conversation: original)
            } catch is CancellationError {
                return
            } catch {
                if !Task.isCancelled { failure = error.localizedDescription }
            }
        }
    }
}
