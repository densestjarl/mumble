// SPDX-License-Identifier: BSD-3-Clause

import Foundation
@testable import MumbleFiles
import MumbleModel
import MumbleProto
import MumbleProtocol
import MumbleTransport
import Testing
@testable import MumbleClient

@Suite("Negotiated file support")
struct FileRelayModelTests {
    private func login() -> [ControlMessage] {
        var own = MumbleProto_UserState()
        own.session = 1
        own.name = "Alice"
        var peer = MumbleProto_UserState()
        peer.session = 2
        peer.name = "Bob"
        peer.fileTransferCapable = true
        var sync = MumbleProto_ServerSync()
        sync.session = own.session
        return [.userState(own), .userState(peer), .serverSync(sync)]
    }

    @Test func conversationSelectionCannotMoveToAnotherPeer() throws {
        let connection = UUID()
        var server = ServerState()
        for message in login() { server.apply(message) }
        var config = MumbleProto_ServerConfig()
        config.fileTransferRelayVersion = 1
        server.apply(.serverConfig(config))
        let destination = try #require(ChatDestination(.users([2]), in: server))
        let chat = Conversation(connection: connection, destination: destination)
        #expect(server.fileRecipient(in: chat, connection: connection) == nil)

        var peer = MumbleProto_UserState()
        peer.session = 2
        peer.name = "Bob"
        peer.fileTransferCapable = true
        peer.fileTransferDeliveryReceipts = true
        server.apply(.userState(peer))
        let selected = try #require(server.fileRecipient(in: chat, connection: connection))
        #expect(selected.name == "Bob")
        #expect(server.fileRecipient(in: chat, connection: UUID()) == nil)
        let notices = Conversation(connection: connection, destination: nil)
        #expect(server.fileRecipient(in: notices, connection: connection) == nil)

        peer.channelID = 7
        server.apply(.userState(peer))
        #expect(server.fileRecipient(in: chat, connection: connection) == nil)
        peer.channelID = Channel.rootID
        server.apply(.userState(peer))
        let returned = try #require(server.fileRecipient(in: chat, connection: connection))
        #expect(returned != selected)
        var removed = MumbleProto_UserRemove()
        removed.session = peer.session
        server.apply(.userRemove(removed))
        server.apply(.userState(peer))
        #expect(server.filePeer(peer.session, connection: connection) != nil)
        #expect(server.fileRecipient(in: chat, connection: connection) == nil)
    }

    @Test func partialUpdatesAndContinuousMembership() throws {
        let connection = UUID()
        var server = ServerState()
        for message in login() { server.apply(message) }
        #expect(!server.configuration.supportsFileTransfers)
        var config = MumbleProto_ServerConfig()
        config.fileTransferRelayVersion = 1
        config.maxFileTransferSize = 32784
        config.fileTransferRate = 80000
        config.fileTransferAggregateRate = 40000
        server.apply(.serverConfig(config))
        var partial = MumbleProto_ServerConfig()
        partial.maxBandwidth = 96000
        server.apply(.serverConfig(partial))
        #expect(server.configuration.supportsFileTransfers)
        #expect(server.fileLimits.maximumPlaintext == 32752)
        #expect(server.fileLimits.rate == 36000)
        #expect(server.filePeer(1, connection: connection) == nil)
        #expect(server.filePeer(2, connection: connection) == nil)

        var update = MumbleProto_UserState()
        update.session = 2
        update.fileTransferDeliveryReceipts = true
        server.apply(.userState(update))
        let first = try #require(server.filePeer(2, connection: connection))
        update = MumbleProto_UserState()
        update.session = 2
        update.selfMute = true
        server.apply(.userState(update))
        #expect(server.filePeer(2, connection: connection) == first)
        for moving: UInt32 in [1, 2] {
            let before = try #require(server.filePeer(2, connection: connection))
            update.session = moving
            update.channelID = 42
            server.apply(.userState(update))
            #expect(server.filePeer(2, connection: connection) == nil)
            update.channelID = Channel.rootID
            server.apply(.userState(update))
            #expect(server.filePeer(2, connection: connection) != before)
        }
        let beforeRename = try #require(server.filePeer(2, connection: connection))
        update.name = "Robert"
        server.apply(.userState(update))
        #expect(server.filePeer(2, connection: connection)?.id != beforeRename.id)
        update.fileTransferCapable = false
        server.apply(.userState(update))
        #expect(server.filePeer(2, connection: connection) == nil)
        update.fileTransferCapable = true
        server.apply(.userState(update))
        let beforeRejoin = try #require(server.filePeer(2, connection: connection))
        var remove = MumbleProto_UserRemove()
        remove.session = 2
        server.apply(.userRemove(remove))
        update.fileTransferDeliveryReceipts = true
        server.apply(.userState(update))
        #expect(server.filePeer(2, connection: connection)?.id != beforeRejoin.id)
        partial.fileTransferRelayVersion = 0
        server.apply(.serverConfig(partial))
        #expect(server.filePeer(2, connection: connection) == nil)
    }

    @Test(arguments: [false, true]) func neverAdvertiseWithoutRelayAndTLSIdentity(relay: Bool) async throws {
        let transport = InMemoryTransport()
        let client = MumbleClient(controlTransport: transport, datagramTransport: nil,
                                  configuration: .init(username: "Alice"))
        try await client.connect()
        var config = MumbleProto_ServerConfig()
        if relay { config.fileTransferRelayVersion = 1 }
        for message in [ControlMessage.serverConfig(config)] + login() {
            await transport.deliver(try message.encoded())
        }
        try await client.waitUntilSynchronized()
        await #expect(throws: TransferError.unavailable) {
            _ = try await client.enableFileTransfers { _, _, _, _ in
                Issue.record("Storage should not be initialized on an unsupported connection")
                throw TransferError.storage
            }
        }
        #expect(await client.fileTransfers == nil)
        await client.disconnect()
    }
}
