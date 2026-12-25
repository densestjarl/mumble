# Conflict resolutions

The update merges 16 upstream commits db58a0fda..d6a6f5e72 into the existing PR head dc5c1c337, preserving all earlier review fixes. origin/master was already an ancestor.

- `.github/workflows/build.yml`: retain the fork's five-job matrix and cost controls, apply upstream macOS ARM runner update to macos-26. Keep macOS Intel coverage.
- `src/Connection.h`: retain read admission, bounded output, and rejected-message signals; migrate their protocol types to namespace mumble.
- `src/mumble/ServerHandler.cpp`: retain UDP recovery probes after automatic fallback, explicit TCP suppression, network-thread crypt setup with existing lock ownership, and file admission handling. Apply the namespace rename to fork additions as well as upstream code.
- `src/mumble/ServerHandler.h`: retain atomic connection identity, event budgets, crypt-state ownership, video handlers and file dispatch; migrate protocol declarations.
- `src/murmur/Server.cpp`: retain rate-limited video/file relay and read-only relay exemptions, with upstream namespace names. Existing voice-thread lock requirements stay intact.
- `src/murmur/Server.h`: retain video/file accounting and handler declarations with renamed protocol types.
- `src/tests/TestMumbleProtocol/TestMumbleProtocol.cpp`: retain additive-field and video coverage; accept upstream namespace rename and nodiscard fixes.

Apply the same namespace migration to fork-only source, tests, benchmarks and hosting/performance tools so the rename remains complete. namespace-scope.json verifies that files absent from the upstream increment have only namespace/token-preserving formatting changes. Changed lines were formatted with the repository clang-format settings. Contributor policy and agent tools remain unchanged.

# Runtime regression fixed after merging

Upstream's namespace rename changes the string-based ServerUser signal connection in Server.cpp to Protocol::TCPMessageType while Connection.h declares mumble::Protocol::TCPMessageType. Qt fails to find the signal at runtime, so every login times out. The fork fix uses the fully qualified name in both SIGNAL and SLOT, matching their declarations and retaining the existing synchronous delivery and sender semantics. Existing TestFileTransferE2E and TestFileTransferMainWindow plus GUI interop exercise this path; pre-fix failures and final rerun are retained separately. Official reference binaries remain unmodified.
