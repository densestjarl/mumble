# Video relay preferences

The server announces `ServerConfig.video_relay_version`. Version 1 supports the protobuf video datagrams in [MumbleUDP.proto](../../src/MumbleUDP.proto). Version 2 adds the private receive preferences in [Mumble.proto](../../src/Mumble.proto). The sender, codec, fragment and transport formats are unchanged.

## Client behavior

A client that needs to conserve data sends `Authenticate.receive_video = false` during the initial login. This takes effect before the user can receive a frame. Other clients can omit this field to keep receiving shares in their channel. Clients below the protobuf UDP version remain ineligible.

A version 2 server accepts these combinations in a self-targeted `UserState` message.

| receive_video | video_source_session | Effect |
| --- | --- | --- |
| omitted | omitted | Keep the current preference. |
| false | omitted | Stop receiving video. |
| true | current sharer's session | Receive only that active share in the same channel. |
| true | omitted | Receive all eligible channel shares. |

The server rejects an update that includes a source without a receive preference, or targets another user with either private field. An invalid selection disables reception. A single-share selection expires if either participant changes channels or the share stops. A combined channel move and selection targets the destination channel. The default receive-all and explicit receive-none settings persist across moves. The server strips both fields before broadcasting other changes. It continues to send `screen_sharing` announcements and voice independently.

An over-limit state update is discarded except for a request to stop the caller's own incoming video. A client should stop on dismissal, on leaving the channel or when backgrounded. The preference has no effect on a version 1 server. A client can discard unwanted packets locally there, but the traffic still crosses the network. Never send private subscription updates to servers that have not advertised version 2.

## Server behavior

UDP and the TCP tunnel share one eligibility predicate for bandwidth accounting and delivery. The server assigns a fresh identifier to each active share so session number reuse cannot revive a previous selection. It holds the voice lock while updating or reading these fields. See [MurmurLocking.md](MurmurLocking.md).

Run [check_video.py](../../scripts/compatibility/check_video.py) against a locally built server. It uses loopback TLS peers and temporary databases to check opt-out at login, voice delivery, sender selection, channel moves, restarting a share, field privacy, mixed updates, egress accounting, rate limits and compatibility.
