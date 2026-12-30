#!/usr/bin/env bash
# Regenerate the public Swift bindings from the desktop and server schemas.
set -euo pipefail
cd "$(dirname "$0")/.."

plugin="${PROTOC_GEN_SWIFT:-}"
if [[ -z "$plugin" ]]; then
    swift build -c release --force-resolved-versions --product protoc-gen-swift
    plugin="$(swift build -c release --show-bin-path)/protoc-gen-swift"
fi

protoc \
    --plugin=protoc-gen-swift="$plugin" \
    --swift_opt=Visibility=Public \
    --swift_out=Sources/MumbleProto \
    --proto_path=../../src \
    Mumble.proto MumbleUDP.proto

# Protoc copies trailing spaces from the schema's comments into Swift.
for source in Sources/MumbleProto/{Mumble,MumbleUDP}.pb.swift; do
    sed 's/[[:blank:]]*$//' "$source" > "$source.clean"
    mv "$source.clean" "$source"
done
