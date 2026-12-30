# Protocol and capability review

Audits against official master db58a0fda and stable v1.5.939 pass. Existing field names, numbers, types, labels, defaults and enum values are preserved; additions are optional/repeated. TCP FileTransferControl=27, FileData=28 and protobuf UDP Video=2 do not collide with official IDs. See the descriptor reports and protocol.diff.

This upstream increment changes no Mumble.proto, MumbleUDP.proto, MumbleProtocol.h, PROTOCOL.md, Version.cpp, Version.h or ProtoUtils.h. Standard version_v1/version_v2 encodings and the 1.5 UDP framing boundary remain unchanged. PROTOCOL.md is fork-only documentation; both protobuf diffs contain additions only.

Fork relay capabilities remain optional ServerConfig video_relay_version and file_transfer_relay_version fields. Official servers omit these fields. GUI checks verify the fork's video/file controls remain disabled against official servers and enabled against the fork, and that no identity prompt appears. Fork-to-fork checks also verify the file capability/delivery-receipt announcements.

The resolved merge retains upstream's early self-only UserState rejection, including listening_volume_adjustment, and extends it to screen_sharing/file_transfer_capable/file_transfer_delivery_receipts. Existing crypt-thread locking fixes and network-thread dispatch remain intact. The contributor policy and agent tooling are unchanged from the previous PR head.
