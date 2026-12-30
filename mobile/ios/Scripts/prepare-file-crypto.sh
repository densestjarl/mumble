#!/usr/bin/env bash
# Build the pinned portable libraries outside the signed app bundle.
set -euo pipefail
cd "$(dirname "$0")/.."

if [[ ! -f ../../3rdparty/liboqs/CMakeLists.txt || ! -f ../../3rdparty/argon2/include/argon2.h ]]; then
    echo 'From the repository root, run git submodule update --init -- 3rdparty/liboqs 3rdparty/argon2' >&2
    exit 1
fi

build_library() {
    local output="Native/.build/$1"
    shift
    # Reconfigure when the selected SDK or architecture changes.
    if [[ ! -f "$output/build.ninja" || "$0" -nt "$output/build.ninja" ]] ||
       ! printf '%s\n' "$@" | cmp -s - "$output/configuration"; then
        cmake -S Native -B "$output" -G Ninja -DCMAKE_BUILD_TYPE=Release "$@"
        printf '%s\n' "$@" > "$output/configuration"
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
    slices=(host iphoneos)
    # Optional SDK slice for developers using Xcode Previews on this Mac.
    # Compiling static libraries never boots a runtime.
    if [[ "${NOBLE_BUILD_PREVIEWS:-0}" == 1 ]]; then
        build_library iphonesimulator -DCMAKE_SYSTEM_NAME=iOS \
            -DCMAKE_OSX_SYSROOT="$(xcrun --sdk iphonesimulator --show-sdk-path)" \
            -DCMAKE_OSX_ARCHITECTURES="$(uname -m)" -DCMAKE_OSX_DEPLOYMENT_TARGET=17.0 \
            -DCMAKE_TRY_COMPILE_TARGET_TYPE=STATIC_LIBRARY
        slices+=(iphonesimulator)
    fi

    target=Native/.build/CFileCrypto.xcframework
    headers=Native/.build/headers
    mkdir -p "$headers"
    cp Sources/CFileCrypto/include/CFileCrypto.h "$headers/"
    echo 'module CFileCrypto { header "CFileCrypto.h" export * }' > "$headers/module.modulemap"
    inputs=()
    for slice in "${slices[@]}"; do
        lib="Native/.build/$slice/lib"
        xcrun libtool -static -no_warning_for_no_symbols -o "$lib/libCFileCrypto.a" \
            "$lib/libfilewrapper.a" "$lib/libnobleoqs.a" "$lib/libnobleargon.a"
        inputs+=(-library "$lib/libCFileCrypto.a" -headers "$headers")
    done
    stage=$(mktemp -d Native/.build/pack.XXXXXXXX)
    trap 'rm -rf "$stage"' EXIT
    xcodebuild -create-xcframework "${inputs[@]}" -output "$stage/CFileCrypto.xcframework"
    rm -rf "$target"
    mv "$stage/CFileCrypto.xcframework" "$target"
else
    build_library host
fi
