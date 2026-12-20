// SPDX-License-Identifier: BSD-3-Clause

import MumbleClient
import MumbleModel
import MumbleProto
import MumbleProtocol
import MumbleTransport
import Testing

@Suite("Joining by full channel path", .timeLimit(.minutes(1)))
struct ChannelInviteTests {
    private func room(_ id: UInt32, _ name: String, parent: UInt32 = 0, restricted: Bool = false) -> ControlMessage {
        var channel = MumbleProto_ChannelState()
        channel.channelID = id
        if id != 0 { channel.parent = parent }
        channel.name = name
        channel.canEnter = !restricted
        return .channelState(channel)
    }

    private var login: [ControlMessage] {
        var own = MumbleProto_UserState()
        own.session = 14
        own.name = "Listener"
        var sync = MumbleProto_ServerSync()
        sync.session = 14
        return [room(0, "Root"), room(1, "First"), room(2, "Second"),
                room(3, "Lobby", parent: 1), room(4, "Lobby", parent: 2),
                room(5, "Invite only", restricted: true), .userState(own), .serverSync(sync)]
    }

    @Test func resolveExactlyOrFail() throws {
        var state = ServerState()
        state.apply(login)
        #expect(try state.invitedChannel(path: ["second", "Lobby"]).id == 4)
        #expect(throws: ChannelInviteError.unavailable) { try state.invitedChannel(path: ["First", "Missing"]) }
        #expect(throws: ChannelInviteError.denied) { try state.invitedChannel(path: ["Invite only"]) }
        state.apply(room(6, "lobby", parent: 1))
        #expect(throws: ChannelInviteError.ambiguous) { try state.invitedChannel(path: ["First", "Lobby"]) }
    }

    @Test(arguments: [true, false]) func waitForServerConfirmation(allowed: Bool) async throws {
        let transport = InMemoryTransport()
        let client = MumbleClient(controlTransport: transport, datagramTransport: nil,
                                  configuration: .init(username: "Listener"))
        try await client.connect()
        for item in login { await transport.deliver(try item.encoded()) }
        try await client.waitUntilSynchronized()

        let result = Task { try await client.joinInvite(path: ["Second", "Lobby"]) }
        var decoder = ControlFrameDecoder()
        request: for await chunk in transport.outgoing {
            for frame in try decoder.feed(chunk) {
                if case .userState(let move) = try ControlMessage(frame: frame), move.hasChannelID {
                    #expect(move.channelID == 4)
                    #expect(await client.session.state.ownUser?.channelID == 0)
                    if allowed {
                        await transport.deliver(try ControlMessage.userState(move).encoded())
                    } else {
                        var denied = MumbleProto_PermissionDenied()
                        denied.channelID = 4
                        await transport.deliver(try ControlMessage.permissionDenied(denied).encoded())
                    }
                    break request
                }
            }
        }
        if allowed {
            #expect(try await result.value.id == 4)
        } else {
            await #expect(throws: ChannelInviteError.denied) { try await result.value }
            #expect(await client.session.state.ownUser?.channelID == 0)
        }
        await client.disconnect()
    }

    @Test(arguments: [ChannelInviteError.disconnected, .unavailable, .denied])
    func aLostTransportOrDestinationCannotConfirmAMove(expected: ChannelInviteError) async throws {
        let transport = InMemoryTransport()
        let client = MumbleClient(controlTransport: transport, datagramTransport: nil,
                                  configuration: .init(username: "Listener"))
        try await client.connect()
        for item in login { await transport.deliver(try item.encoded()) }
        try await client.waitUntilSynchronized()

        let result = Task { try await client.joinInvite(path: ["Second", "Lobby"], timeout: .seconds(2)) }
        var decoder = ControlFrameDecoder()
        request: for await chunk in transport.outgoing {
            for frame in try decoder.feed(chunk) {
                guard case .userState(var move) = try ControlMessage(frame: frame), move.hasChannelID else { continue }
                switch expected {
                case .disconnected:
                    await transport.finish()
                case .unavailable:
                    var removed = MumbleProto_ChannelRemove()
                    removed.channelID = 4
                    await transport.deliver(try ControlMessage.channelRemove(removed).encoded())
                    await transport.deliver(try room(4, "Lobby", parent: 2).encoded())
                    await transport.deliver(try ControlMessage.userState(move).encoded())
                default:
                    move.channelID = 3
                    await transport.deliver(try ControlMessage.userState(move).encoded())
                }
                break request
            }
        }
        await #expect(throws: expected) { try await result.value }
        await client.disconnect()
    }

    @Test func noReplyDoesNotCountAsAJoin() async throws {
        let transport = InMemoryTransport()
        let client = MumbleClient(controlTransport: transport, datagramTransport: nil,
                                  configuration: .init(username: "Listener"))
        try await client.connect()
        for item in login { await transport.deliver(try item.encoded()) }
        try await client.waitUntilSynchronized()
        await #expect(throws: ChannelInviteError.timedOut) {
            try await client.joinInvite(path: ["First"], timeout: .milliseconds(50))
        }
        await client.disconnect()
    }
}
