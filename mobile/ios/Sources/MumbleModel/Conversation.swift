// SPDX-License-Identifier: BSD-3-Clause

import Foundation

/// A numeric session or channel ID can be reused even before a reconnect.
/// A conversation stays attached to the particular membership we saw.
public struct ChatDestination: Hashable, Sendable {
    public let target: TextMessageTarget
    public let name: String
    private let generation: UInt64

    // A rename does not create a new channel. User identity changes and
    // channel recreation increment the corresponding generation.
    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.target == rhs.target && lhs.generation == rhs.generation
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(target)
        hasher.combine(generation)
    }

    public init?(_ target: TextMessageTarget, in state: ServerState) {
        self.target = target
        switch target {
        case .users(let sessions):
            guard sessions.count == 1, let id = sessions.first, id != state.ownSession,
                  let user = state.users[id], let generation = state.userGenerations[id] else { return nil }
            self.name = user.name
            self.generation = generation
        case .channel(let id), .tree(let id):
            guard let channel = state.channels[id], let generation = state.channelGenerations[id] else { return nil }
            self.name = channel.name
            self.generation = generation
        }
    }
}

public struct Conversation: Hashable, Sendable {
    /// Notices belong to the server session, across reconnects.
    public let connection: UUID?
    public let destination: ChatDestination?

    public init(connection: UUID, destination: ChatDestination?) {
        self.connection = destination == nil ? nil : connection
        self.destination = destination
    }

    public func canSend(in state: ServerState, connection: UUID?) -> Bool {
        guard self.connection == connection, state.isSynchronized, let destination else { return false }
        return ChatDestination(destination.target, in: state) == destination
    }
}

/// The send operation owns a snapshot of both the destination and the draft.
/// A delayed result can only complete its own request.
public struct PendingText: Sendable, Identifiable {
    public let id = UUID()
    public let conversation: Conversation
    public let text: String

    fileprivate init(conversation: Conversation, text: String) {
        self.conversation = conversation
        self.text = text
    }
}

public struct ConversationHistory: Sendable {
    private struct Entry: Sendable {
        let conversation: Conversation
        let message: ChatMessage
        var unread: Bool
    }

    private var entries: [Entry] = []
    private var drafts: [Conversation: String] = [:]
    private var draftOrder: [Conversation] = []
    private var pending: [Conversation: UUID] = [:]
    public private(set) var errors: [Conversation: String] = [:]
    public private(set) var visible: Conversation?
    private let limit: Int
    private let byteLimit: Int
    private var bytes = 0

    public init(limit: Int = 500, byteLimit: Int = 8 * 1024 * 1024) {
        self.limit = max(1, limit)
        self.byteLimit = max(1, byteLimit)
    }

    public var unreadCount: Int { entries.lazy.filter(\.unread).count }

    public func unread(in conversation: Conversation) -> Int {
        entries.lazy.filter { $0.conversation == conversation && $0.unread }.count
    }

    public var recent: [Conversation] {
        var seen = Set<Conversation>()
        var result = entries.reversed().compactMap { seen.insert($0.conversation).inserted ? $0.conversation : nil }
        result += draftOrder.reversed().filter { seen.insert($0).inserted }
        return result
    }

    public func messages(in conversation: Conversation) -> [ChatMessage] {
        entries.compactMap { $0.conversation == conversation ? $0.message : nil }
    }

    public mutating func show(_ conversation: Conversation) {
        visible = conversation
        for i in entries.indices where entries[i].conversation == conversation {
            entries[i].unread = false
        }
    }

    public mutating func hide(_ conversation: Conversation) {
        if visible == conversation { visible = nil }
    }

    public mutating func append(_ message: ChatMessage, to conversation: Conversation) {
        entries.append(Entry(conversation: conversation, message: message, unread: !message.isOwn && conversation != visible))
        bytes += message.html.utf8.count
        while entries.count > limit || (bytes > byteLimit && entries.count > 1) {
            bytes -= entries.removeFirst().message.html.utf8.count
        }
    }

    public func draft(in conversation: Conversation) -> String { drafts[conversation] ?? "" }

    public mutating func setDraft(_ text: String, in conversation: Conversation) {
        if draftOrder.last != conversation || text.isEmpty {
            draftOrder.removeAll { $0 == conversation }
            if !text.isEmpty { draftOrder.append(conversation) }
        }
        drafts[conversation] = text.isEmpty ? nil : text
        errors[conversation] = nil
    }

    public func isSending(in conversation: Conversation) -> Bool { pending[conversation] != nil }

    public mutating func begin(_ conversation: Conversation, in state: ServerState, connection: UUID?) -> PendingText? {
        guard !isSending(in: conversation), conversation.canSend(in: state, connection: connection),
              let text = drafts[conversation], !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return nil }
        let request = PendingText(conversation: conversation, text: text)
        pending[conversation] = request.id
        errors[conversation] = nil
        return request
    }

    public mutating func finish(_ request: PendingText, message: ChatMessage) {
        let conversation = request.conversation
        guard pending[conversation] == request.id else { return }
        pending[conversation] = nil
        if drafts[conversation] == request.text { setDraft("", in: conversation) }
        append(message, to: conversation)
    }

    public mutating func fail(_ request: PendingText, reason: String) {
        guard pending[request.conversation] == request.id else { return }
        pending[request.conversation] = nil
        errors[request.conversation] = reason
    }

    public mutating func cancelPending() {
        pending.removeAll()
    }
}
