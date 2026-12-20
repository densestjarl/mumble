#!/usr/bin/env bash
# Seed the generated Xcode workspace from the package lock used by swift test.
set -euo pipefail
cd "$(dirname "$0")/../App"
cat ../LICENSE ../Sources/COpus/opus/COPYING ../SwiftNotices.txt > Mumble/Acknowledgements.txt
xcodegen generate
swiftpm=NobleChat.xcodeproj/project.xcworkspace/xcshareddata/swiftpm
mkdir -p "$swiftpm"
cp ../Package.resolved "$swiftpm/"
