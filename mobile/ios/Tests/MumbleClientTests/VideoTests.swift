// SPDX-License-Identifier: BSD-3-Clause

import Foundation
import MumbleModel
import MumbleProto
import MumbleProtocol
import MumbleTransport
import Testing
@testable import MumbleClient

@Suite("Opt-in H.264 shares", .timeLimit(.minutes(1)))
struct VideoTests {
    // A synthetic, single 16 x 16 H.264 baseline IDR with SPS/PPS.
    private let idr = Data(base64Encoded: "AAAAAWdCwAraewEQAAADABAAAAMAIPEiagAAAAFozg/IAAABZYiEOhGKAAIY8cAAQPY4AAh5YA==")!
    private func part(_ number: UInt64, index: UInt32 = 0, count: UInt32 = 1,
                      data: Data? = nil) -> MumbleUDP_Video {
        var packet = MumbleUDP_Video()
        packet.senderSession = 7
        packet.width = 16
        packet.height = 16
        packet.fragmentIndex = index
        packet.fragmentCount = count
        packet.frameNumber = number
        packet.videoData = data ?? idr
        return packet
    }

    private func frame(_ number: UInt64, data: Data? = nil, width: Int = 16) -> VideoFrame {
        VideoFrame(number: number, width: width, height: 16, data: data ?? idr, path: .udp)
    }

    @Test func reassemblesOnlyTheSelectedSenderAndIgnoresDuplicates() {
        let assembler = VideoAssembler(session: 7)
        let first = part(4, count: 2, data: idr.prefix(10))
        let last = part(4, index: 1, count: 2, data: idr.dropFirst(10))
        var wrong = first
        wrong.senderSession = 42
        #expect(assembler.ingest(last) == nil)
        #expect(assembler.ingest(last) == nil)
        #expect(assembler.ingest(wrong) == nil)
        #expect(assembler.ingest(first)?.data == idr)
        #expect(assembler.ingest(first) == nil)
        #expect(assembler.ingest(part(3)) == nil)
        #expect(assembler.storedBytes == 0)
        #expect(assembler.incompleteFrames == 0)
    }

    @Test func boundsAndDiscardsMalformedFrames() {
        let assembler = VideoAssembler(session: 7)
        let now = ContinuousClock.now
        var invalid = part(1)
        invalid.codec = .UNRECOGNIZED(123)
        #expect(assembler.ingest(invalid) == nil)
        invalid = part(2)
        invalid.width = .max
        #expect(assembler.ingest(invalid) == nil)
        #expect(assembler.ingest(part(3, count: .max)) == nil)
        #expect(assembler.ingest(part(4, index: 1)) == nil)
        #expect(assembler.ingest(part(5, data: Data())) == nil)
        #expect(assembler.ingest(part(6, count: 2)) == nil)
        #expect(assembler.ingest(part(6, index: 1, count: 3)) == nil)
        #expect(assembler.incompleteFrames == 0)
        for number in 10...40 { _ = assembler.ingest(part(UInt64(number), count: 2), now: now) }
        #expect(assembler.incompleteFrames == 8)
        #expect(assembler.ingest(part(41, count: 2), now: now + .seconds(2)) == nil)
        #expect(assembler.incompleteFrames == 1)
        #expect(assembler.storedBytes == idr.count)
        let bytes = Data(repeating: 1, count: 1400)
        for index in 0..<1500 {
            _ = assembler.ingest(part(42, index: UInt32(index), count: 1500, data: bytes), now: now + .seconds(2))
        }
        #expect(assembler.storedBytes == idr.count)
        #expect(assembler.ingest(part(42)) == nil)
        #expect(assembler.ingest(part(43))?.data == idr)
        #expect(assembler.storedBytes == 0)
    }

    @Test func lossRequiresANewIDRAndInvalidNALsFailClosed() async throws {
        let stream = H264Stream()
        let predicted = Data([0, 0, 1, 0x41, 1])
        #expect(await stream.convert(frame(1, data: predicted)) == nil)
        let start = try #require(await stream.convert(frame(2)))
        #expect(start.isIDR)
        #expect(start.bytes[4] == 0x65)
        #expect(await stream.convert(frame(3, data: predicted))?.isIDR == false)
        #expect(await stream.convert(frame(5, data: predicted)) == nil)
        #expect(await stream.convert(frame(6)) != nil)
        #expect(await stream.convert(frame(7, data: Data([0, 0, 1, 0xe5, 0x01]))) == nil)
        #expect(await stream.convert(frame(8, data: Data([0, 0, 1]))) == nil)
        #expect(await stream.convert(frame(9, data: Data([0, 0, 1, 0x65, 0x01]))) == nil)
    }

    @Test func bothTransportsDeliverVideoOnlyWhenSelected() async throws {
        let voice = VoiceChannel(datagram: nil)
        let server = FakeVoiceServer()
        await voice.handleCryptSetup(server.setup)
        let (stream, continuation) = AsyncStream.makeStream(of: VideoFrame.self)
        let token = UUID()
        let one = [2] + (try part(1).serializedBytes())
        let two = [2] + (try part(2).serializedBytes())
        let three = [2] + (try part(3).serializedBytes())
        await voice.handleTunnel(one)
        await voice.selectVideo(session: 7, token: token, frames: continuation)
        await voice.handleTunnel(two)
        await voice.stopVideo(token: UUID())
        let encrypted = try #require(server.crypt.encrypt(three))
        await voice.receiveDatagram(encrypted)
        await voice.stopVideo(token: token)
        await voice.handleTunnel([2] + (try part(4).serializedBytes()))
        var received = [VideoFrame]()
        for await frame in stream { received.append(frame) }
        #expect(received.map(\.number) == [2, 3])
        #expect(received.map(\.path) == [.tunnel, .udp])
        #expect(await voice.status().udpPacketsReceived == 0)
        #expect(await voice.status().tunnelPacketsReceived == 0)
        await voice.close()
    }

    @Test(arguments: [UInt32(1), UInt32(7)])
    func returningToAChannelRequiresFreshConsent(moving: UInt32) throws {
        var model = ServerState()
        var viewer = MumbleProto_UserState()
        viewer.session = 1
        viewer.name = "Viewer"
        var sender = MumbleProto_UserState()
        sender.session = 7
        sender.name = "Desktop"
        sender.screenSharing = true
        var sync = MumbleProto_ServerSync()
        sync.session = 1
        for message in [ControlMessage.userState(viewer), .userState(sender), .serverSync(sync)] {
            _ = model.apply(message)
        }
        let old = try #require(model.videoShares.first)
        var move = MumbleProto_UserState()
        move.session = moving
        move.channelID = 1
        _ = model.apply(.userState(move))
        #expect(model.videoShares.isEmpty)
        move.channelID = 0
        _ = model.apply(.userState(move))
        #expect(!old.isCurrent(in: model))
        let current = try #require(model.videoShares.first)
        #expect(current.isCurrent(in: model))
    }

    @Test(arguments: [1, 2]) func preferencesStayPrivateAndExpireWithTheShare(version: UInt32) async throws {
        let transport = InMemoryTransport()
        let client = MumbleClient(controlTransport: transport, datagramTransport: nil,
                                  configuration: .init(username: "Viewer"))
        try await client.connect()
        var root = MumbleProto_ChannelState()
        root.channelID = 0
        root.name = "Root"
        var own = MumbleProto_UserState()
        own.session = 1
        own.name = "Viewer"
        var sender = MumbleProto_UserState()
        sender.session = 7
        sender.name = "Sender"
        sender.screenSharing = true
        var sync = MumbleProto_ServerSync()
        sync.session = 1
        var config = MumbleProto_ServerConfig()
        config.videoRelayVersion = version
        var update = MumbleProto_ServerConfig()
        update.maxBandwidth = 96000
        let login: [ControlMessage] = [.channelState(root), .userState(own), .userState(sender),
                                      .serverConfig(config), .serverConfig(update), .serverSync(sync)]
        for item in login { await transport.deliver(try item.encoded()) }
        try await client.waitUntilSynchronized()
        let share = try #require(await client.session.state.videoShares.first)
        let first = try await client.watch(share)
        await #expect(throws: VideoSubscriptionError.busy) { try await client.watch(share) }
        await client.stopWatching(first.token)
        let subscription = try await client.watch(share)
        await client.stopWatching(first.token)
        await #expect(throws: VideoSubscriptionError.busy) { try await client.watch(share) }
        sender.screenSharing = false
        await transport.deliver(try ControlMessage.userState(sender).encoded())
        var iterator = subscription.frames.makeAsyncIterator()
        #expect(await iterator.next() == nil)
        await #expect(throws: VideoSubscriptionError.unavailable) { try await client.watch(share) }
        await client.disconnect()
        var decoder = ControlFrameDecoder()
        var changes = [MumbleProto_UserState]()
        var loginOptOut = false
        for await bytes in transport.outgoing {
            for frame in try decoder.feed(bytes) {
                switch try ControlMessage(frame: frame) {
                case .authenticate(let auth): loginOptOut = auth.hasReceiveVideo && !auth.receiveVideo
                case .userState(let state) where state.hasReceiveVideo: changes.append(state)
                default: break
                }
            }
        }
        #expect(loginOptOut)
        #expect(changes.map(\.receiveVideo) == (version >= 2 ? [true, false, true, false] : []))
        if version >= 2 {
            #expect(changes.first?.session == 1)
            #expect(changes.first?.videoSourceSession == 7)
            #expect(changes.last?.hasVideoSourceSession == false)
        }
    }
}

#if canImport(VideoToolbox)
import CoreMedia
import VideoToolbox
import os

extension VideoTests {
    @Test func decodeDesktopAnnexBWithVideoToolbox() async throws {
        let stream = H264Stream()
        var samples = VideoSamples()
        let fakeSize = try #require(await stream.convert(frame(0, width: 4096)))
        let rejected = samples.make(fakeSize)
        #expect(rejected == nil)
        let unit = try #require(await stream.convert(frame(1)))
        let prepared = samples.make(unit)
        let sample = try #require(prepared)
        let format = try #require(CMSampleBufferGetFormatDescription(sample))
        var decoder: VTDecompressionSession?
        let created = VTDecompressionSessionCreate(allocator: nil, formatDescription: format,
                                                    decoderSpecification: nil, imageBufferAttributes: nil,
                                                    outputCallback: nil, decompressionSessionOut: &decoder)
        #expect(created == noErr)
        let session = try #require(decoder)
        defer { VTDecompressionSessionInvalidate(session) }
        let decoded = OSAllocatedUnfairLock(initialState: false)
        let result = VTDecompressionSessionDecodeFrame(session, sampleBuffer: sample, flags: [], infoFlagsOut: nil) {
            status, _, buffer, _, _ in
            if let buffer, status == noErr, CVPixelBufferGetWidth(buffer) == 16, CVPixelBufferGetHeight(buffer) == 16 {
                decoded.withLock { $0 = true }
            }
        }
        #expect(result == noErr)
        #expect(VTDecompressionSessionWaitForAsynchronousFrames(session) == noErr)
        #expect(decoded.withLock { $0 })
    }
}
#endif
