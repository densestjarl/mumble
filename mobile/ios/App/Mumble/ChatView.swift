// Copyright (C) 2026 Stephan Eichmeier, DL4STE
// SPDX-License-Identifier: BSD-3-Clause

import MumbleKit
import SwiftUI

extension Conversation {
    @MainActor func title(in model: AppModel) -> String {
        guard let destination else { return String(localized: "Server notices") }
        let current = model.conversation(for: destination.target)
        let name = current == self ? current?.destination?.name ?? destination.name : destination.name
        switch destination.target {
        case .channel(let id), .tree(let id):
            let title = name.isEmpty ? String(localized: "Channel \(Int(id))") : name
            if case .tree = destination.target {
                return String(localized: "\(title) and subchannels")
            }
            return title
        case .users: return name
        }
    }

    var symbol: String {
        switch destination?.target {
        case .users: "person.fill"
        case .channel: "number"
        case .tree: "point.3.connected.trianglepath.dotted"
        case nil: "info.circle"
        }
    }

    var isDirect: Bool {
        if case .users = destination?.target { return true }
        return false
    }
}

/// Only the current connection's conversations are writable. Retired drafts
/// remain available to read or discard until the user leaves the server.
struct ConversationsView: View {
    @Environment(AppModel.self) private var model

    private var current: Conversation? {
        model.server.ownUser.flatMap { model.conversation(for: .channel($0.channelID)) }
    }

    private var people: [Conversation] {
        let recent = Set(model.chat.recent)
        return model.server.users.values
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            .compactMap { model.conversation(for: .users([$0.session])) }
            .filter { !recent.contains($0) }
    }

    var body: some View {
        List {
            if let current, let own = model.server.ownUser {
                Section("Voice channel") {
                    row(current)
                    if let tree = model.conversation(for: .tree(own.channelID)),
                       !model.server.children(of: own.channelID).isEmpty {
                        row(tree)
                    }
                }
            }
            let recent = model.chat.recent.filter { conversation in
                guard conversation != current else { return false }
                if let own = model.server.ownUser, !model.server.children(of: own.channelID).isEmpty {
                    return conversation != model.conversation(for: .tree(own.channelID))
                }
                return true
            }
            if !recent.isEmpty {
                Section("Recent") {
                    ForEach(recent, id: \.self) { row($0) }
                }
            }
            if !people.isEmpty {
                Section("Start a private conversation") {
                    ForEach(people, id: \.self) { row($0) }
                }
            }
        }
        .navigationTitle("Messages")
        .toolbar { ToolbarItem(placement: .topBarTrailing) { EncryptedFilesButton() } }
        .navigationDestination(for: Conversation.self) { ChatView(conversation: $0) }
        .safeAreaInset(edge: .bottom) { ChatVoiceBar() }
    }

    private func row(_ conversation: Conversation) -> some View {
        let draft = model.chat.draft(in: conversation)
        let count = model.chat.unread(in: conversation)
        return NavigationLink(value: conversation) {
            HStack(spacing: 12) {
                Image(systemName: conversation.symbol)
                    .foregroundStyle(.tint)
                    .frame(width: 38, height: 38)
                    .background(.tint.opacity(0.12), in: Circle())
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: conversation.title(in: model)).font(.headline)
                    if conversation.destination != nil && !model.canSend(in: conversation) {
                        Text("Read only").foregroundStyle(.secondary).font(.caption)
                    }
                    if !draft.isEmpty {
                        Text("Draft").font(.caption).foregroundStyle(.orange)
                    } else if let last = model.chat.messages(in: conversation).last {
                        Text(verbatim: last.summary).lineLimit(1).foregroundStyle(.secondary).font(.subheadline)
                    }
                }
                Spacer()
                if count > 0 {
                    Text(count, format: .number)
                        .font(.caption.bold()).monospacedDigit()
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(.tint.opacity(0.15), in: Capsule())
                        .accessibilityLabel(Text("\(count) unread"))
                }
            }
        }
    }
}

struct ChatView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @State private var isOnScreen = false
    let conversation: Conversation

    private var draft: Binding<String> {
        Binding(get: { model.chat.draft(in: conversation) },
                set: { model.chat.setDraft($0, in: conversation) })
    }

    var body: some View {
        let messages = model.chat.messages(in: conversation)
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 12) {
                    ForEach(messages) { message in
                        MessageBubble(message: message).id(message.id)
                    }
                }
                .padding()
            }
            .scrollDismissesKeyboard(.interactively)
            .defaultScrollAnchor(.bottom)
            .overlay {
                if messages.isEmpty {
                    ContentUnavailableView("No Messages Yet", systemImage: conversation.symbol)
                }
            }
            .onChange(of: messages.last?.id) {
                if let last = messages.last {
                    withAnimation { proxy.scrollTo(last.id, anchor: .bottom) }
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                ChatVoiceBar()
                if conversation.destination != nil {
                    Divider()
                    composer
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                }
            }
            .background(.bar)
        }
        .navigationTitle(conversation.title(in: model))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { EncryptedFilesButton(conversation: conversation) }
            ToolbarItem(placement: .principal) {
                let title = conversation.title(in: model)
                Label(title, systemImage: conversation.symbol)
                    .labelStyle(.titleAndIcon).font(.headline).lineLimit(1)
                    .accessibilityLabel(conversation.isDirect ? Text("Private message to \(title)") : Text(verbatim: title))
                    .accessibilityAddTraits(.isHeader)
            }
        }
        .onAppear {
            isOnScreen = true
            if scenePhase == .active { model.chat.show(conversation) }
        }
        .onChange(of: scenePhase) {
            if isOnScreen && scenePhase == .active { model.chat.show(conversation) }
            else { model.chat.hide(conversation) }
        }
        .onDisappear {
            isOnScreen = false
            model.chat.hide(conversation)
        }
    }

    private var composer: some View {
        let available = model.canSend(in: conversation)
        return VStack(alignment: .leading, spacing: 4) {
            if available, let error = model.chat.errors[conversation] {
                Text(verbatim: error).foregroundStyle(.red).font(.caption)
            }
            HStack(alignment: .bottom, spacing: 8) {
                // Keep the picker, preview and error presenter mounted even
                // when the recipient leaves during selection or delivery.
                ChatAttachmentButton(conversation: conversation)
                if available {
                    TextField(conversation.isDirect ? "Private message" : "Message", text: draft, axis: .vertical)
                        .lineLimit(1...4)
                        .textFieldStyle(.roundedBorder)
                        .submitLabel(.send)
                        .onSubmit { model.sendDraft(in: conversation) }
                    Button { model.sendDraft(in: conversation) } label: {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.title).frame(width: 44, height: 44)
                    }
                    .disabled(draft.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                              || model.chat.isSending(in: conversation))
                    .accessibilityLabel("Send")
                } else {
                    unavailableDraft
                }
            }
        }
    }

    private var unavailableDraft: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(conversation.isDirect ? "Recipient unavailable" : "Channel unavailable", systemImage: "lock.fill")
                .font(.subheadline.bold())
            if !draft.wrappedValue.isEmpty {
                Text("This draft has not been sent. Open a new conversation to choose a recipient.")
                    .font(.caption).foregroundStyle(.secondary)
                ScrollView { Text(verbatim: draft.wrappedValue).textSelection(.enabled) }
                    .frame(maxHeight: 72)
                Button("Discard draft", role: .destructive) { draft.wrappedValue = "" }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct MessageBubble: View {
    let message: ChatMessage

    var body: some View {
        HStack {
            if message.isOwn { Spacer(minLength: 28) }
            VStack(alignment: message.isOwn ? .trailing : .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(message.isOwn ? String(localized: "Me") : message.senderName).fontWeight(.semibold)
                    Text(message.date, style: .time).foregroundStyle(.secondary)
                }
                .font(.caption)
                if !message.text.isEmpty {
                    Text(verbatim: message.text)
                        .textSelection(.enabled)
                        .padding(.horizontal, 13)
                        .padding(.vertical, 9)
                        .background(message.isOwn ? Color.accentColor.opacity(0.17) : Color(uiColor: .secondarySystemBackground),
                                    in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
                ForEach(message.media.indices, id: \.self) { index in
                    InlineAttachment(media: message.media[index])
                }
            }
            if !message.isOwn { Spacer(minLength: 28) }
        }
        .accessibilityElement(children: message.media.isEmpty ? .combine : .contain)
    }
}
