# Protocol and capability review

Descriptor and transport-ID audits pass against official master `0d30a6da86c4b2ffd42db13bba62abbed0618ff6` and stable v1.5.939 (`dfbac8d3d9c967003e74b4ffc5610f7d45e8f666`). Existing field names, numbers, types, labels, defaults and enum values remain unchanged. New fields are optional or repeated; no required fields were added. TCP FileTransferControl=27, FileData=28 and protobuf UDP Video=2 have no collisions.

The fork's protocol diff against official master is insertions only: 265 lines in PROTOCOL.md (absent upstream), 53 in Mumble.proto, and 40 in MumbleUDP.proto. See [protocol.diff](protocol.diff). This upstream increment changes no proto files, protocol documentation, Version.cpp, Version.h or ProtoUtils.h.

The standard version_v1/version_v2 encodings and 1.5 UDP framing boundary are unchanged. The merge retains the fork's network-thread CryptSetup dispatch and qmCrypt ownership rather than reinstating GUI-thread mutation of crypto state. qmUdp is acquired before qmCrypt when both are needed. Resync sends and packet dispatch occur after releasing qmCrypt, preserving existing deadlock avoidance. The encryption buffer remains below qmUdp and now allocates only for actual UDP sends, matching upstream. The server's buffer is now thread_local as upstream requires, while per-user encryption stays protected by qmCrypt.

Fork capability negotiation remains in optional ServerConfig video_relay_version and file_transfer_relay_version fields. Official servers omit these fields. Mixed GUI fixtures check that fork video/file controls stay disabled and file-transfer identity prompts do not appear; the fork-to-fork fixture checks the positive path.

The default port constant moves from Net.h to MumbleConstants.h with value 64738 and the existing build override. No wire format, authentication, version encoding, or schema version changes in this increment. AI-friendly contributor policy and agent tooling are unchanged from the existing PR head.
