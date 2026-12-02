# Protocol and capability review

The descriptor/transport-ID audits pass against official master fd5dad42c617556e550fbe916eb55a768d16f4c3 and stable v1.5.939 (dfbac8d3d9c967003e74b4ffc5610f7d45e8f666). Existing field names, tags, types, labels, defaults and enum values are unchanged. Fields added to existing and new messages are optional or repeated, and no required fields were added. TCP FileTransferControl=27 and FileData=28 and protobuf UDP Video=2 do not collide with either reference.

Upstream `08ac9b7ee..fd5dad42c` changes none of `src/Mumble.proto`, `src/MumbleUDP.proto` or `docs/dev/network-protocol/`. Official master still has no root PROTOCOL.md. The fork's protocol diff against official master contains insertions only (378 added, 0 removed; see [protocol.diff](protocol.diff)).

The merge changes no ProtoUtils, Version, MumbleProtocol, client MainWindow/Messages or FileTransferManager code, so the standard version_v1/version_v2 encodings and the 1.5 UDP framing boundary are unchanged. Fork-only capability stays advertised only through optional ServerConfig fields (video_relay_version, file_transfer_relay_version). Official servers omit both, and fork clients keep video/file controls disabled (verified again by the mixed GUI fixtures).

The incoming server changes are upstream's ACL group validation in msgACL (it drops ACL entries naming non-existent groups), upstream's password and SuperUser authentication fixes, its refusal to start without a certificate, and the PostgreSQL extension and schema fixes. Neither side changes the wire format. The server DB schema version stays at 11. Upstream's group-update change (update instead of purge on msgACL) uses existing tables and columns.

The Connection.cpp conflict keeps the existing 0x7fffff TCP frame limit. The check now runs in the header parse, before any body is buffered. The fork's read-admission, deferral and rejection logic is unchanged.
