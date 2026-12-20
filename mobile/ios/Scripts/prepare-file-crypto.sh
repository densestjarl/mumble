#!/usr/bin/env bash
# Build the pinned portable libraries outside the signed app bundle.
set -euo pipefail
cd "$(dirname "$0")/.."

if [[ ! -f ../../3rdparty/liboqs/CMakeLists.txt || ! -f ../../3rdparty/argon2/include/argon2.h ]]; then
    echo 'From the repository root, run git submodule update --init -- 3rdparty/liboqs 3rdparty/argon2' >&2
    exit 1
fi

build_library() {
    local output=".build/file-crypto/$1"
    shift
    # Ninja tracks edits to the CMake sources and headers on later builds.
    if [[ ! -f "$output/build.ninja" || "$0" -nt "$output/build.ninja" ]]; then
        cmake -S Native -B "$output" -G Ninja -DCMAKE_BUILD_TYPE=Release "$@"
    fi
    cmake --build "$output" --target file-crypto --parallel "${CMAKE_BUILD_PARALLEL_LEVEL:-3}"
}

if [[ "$(uname -s)" == Darwin ]]; then
    # Keep the SDK and compiler from the same Xcode installation.
    build_library host -DCMAKE_OSX_DEPLOYMENT_TARGET=14.0 \
        -DCMAKE_OSX_SYSROOT="$(xcrun --sdk macosx --show-sdk-path)"
    build_library iphoneos -DCMAKE_SYSTEM_NAME=iOS -DCMAKE_OSX_SYSROOT="$(xcrun --sdk iphoneos --show-sdk-path)" \
        -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_DEPLOYMENT_TARGET=17.0 \
        -DCMAKE_TRY_COMPILE_TARGET_TYPE=STATIC_LIBRARY
else
    build_library host
fi
