// SPDX-License-Identifier: BSD-3-Clause

import MumbleKit
import SwiftUI

/// Keep simultaneous thumbnail decodes from multiplying peak memory when
/// a conversation containing many attachments is opened.
actor ImageLoader {
    static let shared = ImageLoader()

    func prepare(_ data: Data, for configuration: ServerConfiguration) throws -> ChatMedia {
        try ChatImage.prepare(data, for: configuration)
    }

    func load(_ media: ChatMedia, expanded: Bool) throws -> ChatImage {
        try Task.checkCancellation()
        return try ChatImage(media: media, expanded: expanded)
    }
}

struct InlineAttachment: View {
    let media: ChatMedia
    @State private var expanded = false

    var body: some View {
        Button { expanded = true } label: { thumbnail }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(verbatim: media.title))
            .accessibilityHint("Open attachment")
            .fullScreenCover(isPresented: $expanded) { AttachmentViewer(media: media) }
    }

    @ViewBuilder private var thumbnail: some View {
        if media.kind == .webM {
            HStack(spacing: 12) {
                Image(systemName: "play.circle.fill").font(.largeTitle)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: media.title).font(.headline)
                    Text(ByteCountFormatter.string(fromByteCount: Int64(media.data.count), countStyle: .file))
                        .font(.caption)
                }
            }
            .padding(14)
            .background(.tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 16))
        } else {
            AttachmentImage(media: media, expanded: false)
                .frame(maxWidth: 240, maxHeight: 220)
                .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
                .overlay(alignment: .bottomLeading) {
                    if media.kind == .gif {
                        Label("GIF", systemImage: "play.fill")
                            .font(.caption2.bold()).padding(6)
                            .background(.ultraThinMaterial, in: Capsule()).padding(8)
                    }
                }
        }
    }
}

struct AttachmentViewer: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var model
    let media: ChatMedia
    var recipient: Conversation?
    @State private var sending = false
    @State private var failure: String?

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                if media.kind == .webM {
                    WebMPlayer(data: media.data)
                    Text(recipient == nil
                         ? "Playback depends on the video codec. You can share the clip to another app."
                         : "Playback depends on the video codec.")
                        .font(.footnote).foregroundStyle(.secondary)
                        .multilineTextAlignment(.center).padding(.horizontal)
                } else {
                    AttachmentImage(media: media, expanded: true)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                if let recipient {
                    confirmation(for: recipient)
                }
            }
            .navigationTitle(media.title)
            .navigationBarTitleDisplayMode(.inline)
            .interactiveDismissDisabled(sending)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }.disabled(sending)
                }
                if media.kind == .webM && recipient == nil {
                    ToolbarItem(placement: .primaryAction) {
                        ShareLink(item: WebMClip(data: media.data), preview: SharePreview(media.title))
                    }
                }
            }
        }
    }

    private func confirmation(for recipient: Conversation) -> some View {
        VStack(spacing: 10) {
            Label(recipient.title(in: model), systemImage: recipient.symbol)
                .font(.headline).lineLimit(2)
            if !model.canSend(in: recipient) {
                Text("This conversation is no longer available.").foregroundStyle(.red)
            } else {
                Group {
                    if case .tree = recipient.destination?.target {
                        Text("Visible to the channel and its subchannels")
                    } else {
                        Text(recipient.isDirect ? "Private message" : "Visible to the channel")
                    }
                }
                .font(.subheadline).foregroundStyle(.secondary)
                if media.kind == .webM || media.kind == .gif {
                    Text("This file will include its original metadata.").font(.footnote)
                }
            }
            if let failure { Text(verbatim: failure).foregroundStyle(.red).font(.footnote) }
            Button {
                failure = nil
                sending = true
                Task {
                    defer { sending = false }
                    do {
                        try await model.sendMedia(media, in: recipient)
                        dismiss()
                    } catch {
                        failure = error.localizedDescription
                    }
                }
            } label: {
                Label("Send attachment", systemImage: "paperplane.fill")
                    .frame(maxWidth: .infinity, minHeight: 36)
            }
            .buttonStyle(.borderedProminent)
            .tint(Color("ActionFill"))
            .disabled(sending || !model.canSend(in: recipient))
        }
        .padding()
        .background(.bar)
    }
}

private struct AttachmentImage: View {
    let media: ChatMedia
    let expanded: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase
    @State private var image: ChatImage?
    @State private var failed = false
    @State private var paused = false

    var body: some View {
        VStack {
            if let image {
                if expanded {
                    ZoomableContent {
                        TimelineView(.animation(minimumInterval: 1 / 25,
                                                paused: image.frames.count == 1 || paused || phase != .active)) { context in
                            let frame = image.frame(at: context.date.timeIntervalSinceReferenceDate)
                            Image(decorative: frame, scale: 1).resizable().scaledToFit()
                        }
                    }
                    if image.frames.count > 1 {
                        Button { paused.toggle() } label: {
                            Label(paused ? "Play" : "Pause", systemImage: paused ? "play.fill" : "pause.fill")
                        }
                    }
                } else {
                    Image(decorative: image.frames[0], scale: 1).resizable().scaledToFit()
                }
            } else if failed {
                Label("Preview unavailable", systemImage: "photo.badge.exclamationmark").padding()
            } else {
                ProgressView().frame(minWidth: 80, minHeight: 80)
            }
        }
        .task {
            paused = reduceMotion
            do {
                let result = try await ImageLoader.shared.load(media, expanded: expanded)
                if !Task.isCancelled { image = result }
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
        .onDisappear { image = nil }
    }
}

/// Pinch to zoom, pan the enlarged content, double-tap to reset.
struct ZoomableContent<Content: View>: View {
    @ViewBuilder let content: () -> Content
    @State private var scale: CGFloat = 1
    @GestureState private var pinch: CGFloat = 1

    var body: some View {
        GeometryReader { proxy in
            let zoom = min(5, max(1, scale * pinch))
            ScrollView([.vertical, .horizontal], showsIndicators: false) {
                content()
                    .frame(width: proxy.size.width * zoom, height: proxy.size.height * zoom)
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) { scale = scale == 1 ? 2 : 1 }
            }
            .simultaneousGesture(
                MagnifyGesture()
                    .updating($pinch) { value, state, _ in state = value.magnification }
                    .onEnded { scale = min(5, max(1, scale * $0.magnification)) }
            )
        }
    }
}
