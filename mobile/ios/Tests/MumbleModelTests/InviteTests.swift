// SPDX-License-Identifier: BSD-3-Clause

import Foundation
import MumbleModel
import Testing

@Suite("Channel invitations")
struct InviteTests {
    @Test func webInvitePreservesTitleAndDestination() throws {
        let link = try MumbleURL(validating: "mumble://voice.example.com:5000/Lobby/Friday%20Night/?title=Game%20Night&version=1.2.0")
        let favorite = ServerFavorite(url: link)
        #expect(favorite.channelPath == ["Lobby", "Friday Night"])
        #expect(favorite.name == "Game Night")
        #expect(favorite.username.isEmpty)
        let data = try JSONEncoder().encode(favorite)
        #expect(try JSONDecoder().decode(ServerFavorite.self, from: data) == favorite)
        let old = Data(#"{"host":"host","port":64738,"name":"old","username":"me","accessTokens":[]}"#.utf8)
        #expect(try JSONDecoder().decode(ServerFavorite.self, from: old).channelPath == nil)
    }

    @Test func decodeOnceAndNeverExportCredentials() throws {
        let invite = try MumbleURL(validating: "noblechat://a%2520:%2525@voice.example/50%2525/A%2FB/?title=Music%20%26%20Games")
        #expect(invite.username == "a%20")
        #expect(invite.password == "%25")
        #expect(invite.channelPath == ["50%25", "A/B"])
        let favorite = ServerFavorite(url: invite)
        let url = try #require(MumbleURL.shareURL(for: favorite.address, title: favorite.name, path: invite.channelPath))
        let copy = try MumbleURL(validating: url.absoluteString)
        #expect(copy.username == nil)
        #expect(copy.password == nil)
        #expect(copy.title == "Music & Games")
        #expect(copy.channelPath == invite.channelPath)
    }

    @Test func ipv6AndPasswordOnlyLinks() throws {
        let link = try MumbleURL(validating: "mumble://:one%20time@[2001:db8::1]:4000/Meet/")
        #expect(link.username == nil)
        #expect(link.password == "one time")
        #expect(link.address.host == "2001:db8::1")
        let url = try #require(MumbleURL.shareURL(for: link.address, title: "Team", path: link.channelPath))
        #expect(try MumbleURL(validating: url.absoluteString).address == link.address)
    }

    @Test func shareUnicodeNamesAndMatchHostnames() throws {
        let path = ["Büro", "東京", "🎙️/50%"]
        let address = ServerAddress(host: "Voice.Example")
        let url = try #require(MumbleURL.shareURL(for: address, title: "Café", path: path))
        #expect(url.absoluteString.contains("/B%C3%BCro/"))
        let shared = try MumbleURL(validating: url.absoluteString)
        #expect(shared.channelPath == path)
        let lower = try #require(ServerAddress(parsing: "noblechat://voice.example/Room"))
        #expect(shared.address == lower)
        #expect(Set([address, lower]).count == 1)
        #expect(address != ServerAddress(host: "voice.example", port: 5000))
    }

    @Test func invalidDestinationsAreRejected() {
        for url in ["mumble://example/A%0AB", "mumble://example/..", "https://example/room", "mumble://example/%FF",
                    "mumble://abc%FF:pw@example", "mumble://abc:pw%FF@example",
                    "mumble://a%2Fb", "mumble://example/room?title=x%E2%80%AEy", "mumble://a:0/test"] {
            #expect(MumbleURL(url) == nil, "Accepted \(url)")
        }
    }
}
