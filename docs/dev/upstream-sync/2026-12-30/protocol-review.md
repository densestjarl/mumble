# Protocol and capability review

Descriptor/transport-ID audits compare master d559a302d and stable v1.5.939. Existing field names/numbers/types/labels/defaults, enum values and transport IDs are preserved; additions are optional/repeated, with no required extension fields. TCP FileTransferControl=27, FileData=28 and UDP Video=2 are collision-free.

`Mumble.proto`, `MumbleUDP.proto`, fork-only `PROTOCOL.md`, `MumbleProtocol.h`, `Version.cpp`, `Version.h`, and `ProtoUtils.h` are unchanged from the prior reviewed sync head d6aba8da0. Neither official reference has PROTOCOL.md. The complete master diff is retained. Standard version advertisement and the 1.5 protobuf boundary are unchanged.

Optional ServerConfig relay-version fields gate file/video controls; official servers omit them. MainWindow::msgServerConfig updates video capability only when its field is present and passes file relay configuration to the manager. ServerHandler still uses MumbleProto::setVersion with the standard Version::get value. GUI fixtures verify unsupported controls disable against official servers and enable against the fork, plus self-only extension-state authorization on fork servers.

Direct diff against current official master confirms `Version.cpp`, `Version.h`, and `ProtoUtils.h` are identical. ServerHandler sends release plus MumbleProto::setVersion(mpv, Version::get()) using the standard helper. Video support resets on each disconnect/reconnect; optional extension capability fields remain the only feature advertisements.
