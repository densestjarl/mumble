# Protocol and capability review

Descriptor and TCP/UDP transport-ID audits pass against official master d6a6f5e72 and stable v1.5.939. Existing field names/numbers/types/labels/defaults and enum values are unchanged. Added fields are optional/repeated. TCP FileTransferControl=27, FileData=28 and UDP Video=2 remain collision-free (protocol-master.json and protocol-stable.json).

Mumble.proto, MumbleUDP.proto, fork-only PROTOCOL.md, Version.cpp, Version.h and ProtoUtils.h are unchanged from the previously reviewed PR head. MumbleProtocol.h migrates C++ namespace Mumble to mumble; wire IDs and framing do not change. Standard version negotiation and the 1.5 protobuf boundary remain unchanged. Protocol diff is retained in protocol.diff.gz.

Optional ServerConfig relay-version fields gate file/video controls; official servers omit them. The GUI fixtures check disabled controls against official servers and enabled controls against the fork. The fork's self-only extension-state checks and existing network-thread crypto dispatch/locks remain intact.
