#!/usr/bin/env bash
# Run before XcodeGen scans the source directory, even for direct generation.
set -euo pipefail
cd "$(dirname "$0")/../App"
../Scripts/prepare-file-crypto.sh

{
    printf 'Noble Chat and Mumble\n\n'
    cat ../LICENSE
    printf '\n\nlibopus\n\n'
    cat ../Sources/COpus/opus/COPYING
    printf '\n\nSwift packages\n\n'
    cat ../SwiftNotices.txt
    printf '\n\nBoringSSL (Swift Crypto, revision 0226f30467f540a3f62ef48d453f93927da199b6)\n'
    cat ../BoringSSL.LICENSE
    printf '\n\nliboqs (ML-KEM-768 and ML-DSA-65)\n\n'
    cat ../../../3rdparty/liboqs/LICENSE.txt
    printf '\n\nArgon2\n\n'
    cat ../../../3rdparty/argon2/LICENSE
} > Mumble/Acknowledgements.txt
