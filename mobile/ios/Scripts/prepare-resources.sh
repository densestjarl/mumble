#!/usr/bin/env bash
# Run before XcodeGen scans the source directory, even for direct generation.
set -euo pipefail
cd "$(dirname "$0")/../App"

{
    printf 'Noble Chat and Mumble\n\n'
    cat ../LICENSE
    printf '\n\nlibopus\n\n'
    cat ../Sources/COpus/opus/COPYING
    printf '\n\nSwift packages\n\n'
    cat ../SwiftNotices.txt
    printf '\n\nBoringSSL (Swift Crypto, revision 0226f30467f540a3f62ef48d453f93927da199b6)\n'
    cat ../BoringSSL.LICENSE
} > Mumble/Acknowledgements.txt
