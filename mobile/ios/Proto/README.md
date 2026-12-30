# Protocol definitions

The Swift, desktop and server targets use the same [control](../../../src/Mumble.proto) and [UDP](../../../src/MumbleUDP.proto) definitions. The Mumble Developers' BSD 3-Clause license is in [LICENSE.mumble](LICENSE.mumble).

Generated Swift sources are checked into [Sources/MumbleProto](../Sources/MumbleProto). From `mobile/ios`, run `Scripts/generate-proto.sh` after changing either schema. This needs `protoc` and the Swift package's pinned SwiftProtobuf generator. Set `PROTOC_GEN_SWIFT` to an existing generator for the same revision to reuse a local build.
