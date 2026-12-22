// SPDX-License-Identifier: BSD-3-Clause

import Foundation
import MumbleProto
import Testing
@testable import MumbleModel

@Suite("Noble Chat conversations")
struct ConversationTests {
    private let connection = UUID()
    private var state: ServerState {
        var state = ServerState()
        state.apply(basicLogin)
        return state
    }

    private func thread(_ target: TextMessageTarget, in state: ServerState) throws -> Conversation {
        let destination = try #require(ChatDestination(target, in: state))
        return Conversation(connection: connection, destination: destination)
    }

    @Test func oneReadOnlyNoticeThreadSurvivesAutomaticReconnects() {
        let first = Conversation(connection: connection, destination: nil)
        let second = Conversation(connection: UUID(), destination: nil)
        let notice = ChatMessage(senderSession: nil, senderName: "Server", text: "Welcome", html: "Welcome",
                                 kind: .server, isOwn: false)
        var history = ConversationHistory()
        history.append(notice, to: first)
        history.show(first)
        history.append(notice, to: second)
        #expect(history.recent == [first])
        #expect(history.messages(in: first).count == 2)
        #expect(history.unreadCount == 0)
        #expect(!first.canSend(in: state, connection: nil))
    }

    @Test func channelRenameKeepsDraftAndOrderButRecreatedChannelDoesNot() throws {
        var snapshot = state
        let first = try thread(.channel(1), in: snapshot)
        let second = try thread(.channel(2), in: snapshot)
        var history = ConversationHistory()
        history.setDraft("old", in: first)
        history.setDraft("two", in: second)
        #expect(history.recent == [second, first])
        snapshot.apply(channel(1, parent: 0, name: "Updated"))
        let renamed = try thread(.channel(1), in: snapshot)
        #expect(first == renamed)
        #expect(first.canSend(in: snapshot, connection: connection))
        #expect(history.draft(in: renamed) == "old")
        history.setDraft("new", in: renamed)
        #expect(history.recent == [renamed, second])
        snapshot.apply(channelRemove(1))
        snapshot.apply(channel(1, parent: 0, name: "Updated"))
        #expect(!renamed.canSend(in: snapshot, connection: connection))
        history.setDraft("", in: first)
        #expect(history.recent == [second])
    }

    @Test func departedPeerAndReusedSessionNeverReceiveTheDraft() throws {
        var snapshot = state
        let direct = try thread(.users([7]), in: snapshot)
        var history = ConversationHistory()
        history.setDraft("private", in: direct)
        snapshot.apply(userRemove(7))
        for _ in 0..<2 {
            let request = history.begin(direct, in: snapshot, connection: connection)
            #expect(request == nil)
        }
        snapshot.apply(user(7, name: "DB0XYZ", channel: 1))
        let replacement = try thread(.users([7]), in: snapshot)
        #expect(replacement != direct)
        #expect(!direct.canSend(in: snapshot, connection: connection))
        #expect(history.draft(in: direct) == "private")
        #expect(history.draft(in: replacement).isEmpty)
        let room = try thread(.channel(0), in: snapshot)
        #expect(history.draft(in: room).isEmpty)
        #expect(!direct.canSend(in: state, connection: UUID()))
    }

    @Test func messagesAreBoundWhenReceived() throws {
        var snapshot = state
        let original = try thread(.users([7]), in: snapshot)
        var packet = MumbleProto_TextMessage()
        packet.session = [5]
        packet.actor = 7
        packet.message = "secret"
        let events = snapshot.apply(.textMessage(packet))
        snapshot.apply(userRemove(7))
        snapshot.apply(user(7, name: "New participant"))
        guard case .textMessage(let text)? = events.first else {
            Issue.record("Message event missing")
            return
        }
        #expect(text.destination == original.destination)
        #expect(ChatMessage(received: text, state: snapshot).senderName == "DB0XYZ")
        #expect(!original.canSend(in: snapshot, connection: connection))
    }

    @Test func channelMovesAndTreeMessagesDoNotRetargetDrafts() throws {
        var snapshot = state
        let room = try thread(.channel(1), in: snapshot)
        let tree = try thread(.tree(1), in: snapshot)
        let peer = try thread(.users([7]), in: snapshot)
        #expect(ChatDestination(.users([]), in: snapshot) == nil)
        #expect(ChatDestination(.users([7, 5]), in: snapshot) == nil)
        var history = ConversationHistory()
        history.setDraft("one", in: room)
        history.setDraft("all", in: tree)
        snapshot.apply(user(5, channel: 2))
        snapshot.apply(user(7, channel: 2))
        #expect(peer.canSend(in: snapshot, connection: connection))
        let request = history.begin(room, in: snapshot, connection: connection)
        #expect(request?.conversation.destination?.target == .channel(1))
        #expect(request?.text == "one")
        #expect(history.draft(in: tree) == "all")
        snapshot.apply(channelRemove(1))
        snapshot.apply(channel(1, parent: 0, name: "Relais"))
        #expect(!room.canSend(in: snapshot, connection: connection))
        #expect(!tree.canSend(in: snapshot, connection: connection))
    }

    @Test func failedOrStaleSendsCannotClearNewText() throws {
        let snapshot = state
        let direct = try thread(.users([7]), in: snapshot)
        var history = ConversationHistory()
        history.setDraft("hello", in: direct)
        let firstAttempt = history.begin(direct, in: snapshot, connection: connection)
        let first = try #require(firstAttempt)
        let duplicate = history.begin(direct, in: snapshot, connection: connection)
        #expect(duplicate == nil)
        history.fail(first, reason: "offline")
        #expect(history.draft(in: direct) == "hello")
        #expect(history.errors[direct] == "offline")
        let retryAttempt = history.begin(direct, in: snapshot, connection: connection)
        let retry = try #require(retryAttempt)
        history.setDraft("next", in: direct)
        let delivered = ChatMessage(own: "hello", html: "hello", target: .users([7]), state: snapshot)
        history.finish(first, message: delivered)
        #expect(history.isSending(in: direct))
        history.finish(retry, message: delivered)
        #expect(history.draft(in: direct) == "next")
        #expect(history.messages(in: direct) == [delivered])
    }

    @Test func unreadCountsAndHistoryBelongToEachConversation() throws {
        let snapshot = state
        let direct = try thread(.users([7]), in: snapshot)
        let channel = try thread(.channel(0), in: snapshot)
        var history = ConversationHistory(limit: 2)
        let message = ChatMessage(senderSession: 7, senderName: "DB0XYZ", text: "hello", html: "hello",
                                  kind: .privateMessage(peer: 7), isOwn: false)
        history.show(channel)
        history.append(message, to: direct)
        #expect(history.unread(in: direct) == 1)
        #expect(history.messages(in: channel).isEmpty)
        history.show(direct)
        history.hide(channel)
        #expect(history.visible == direct)
        #expect(history.unreadCount == 0)
        history.hide(direct)
        for _ in 0..<3 { history.append(message, to: direct) }
        #expect(history.unreadCount == 2)
        #expect(history.recent == [direct])
    }
}
