# Squash ancestry conflict resolutions

PR #65 was squash-merged, so Git sees 114 already integrated upstream commits as unmerged. All 12 conflicted files retain origin/master versions after comparison with the previous official-master snapshot cc696944a. The new upstream range modifies only src/mumble/main.cpp and applies cleanly. The final code diff from origin/master exactly matches cc696944a..db58a0fda.

- .github/workflows/build.sh and build.yml: retain fork packaging controls, platform matrix, cache limits and reduced CI workload.
- .github/workflows/code-ql.yml: retain the fork security workflow rather than accept the repeated upstream deletion.
- ipcutils/IPCUtils.cpp: retain the reviewed per-user macOS runtime directory and include ordering.
- macx/scripts/osxdist.py: retain repeatable ad-hoc signing with --force.
- src/Connection.cpp: retain input admission/backpressure and invalid-packet safeguards.
- src/mumble/JSONSerialization.cpp: retain safe file-save folder-history marker alongside Settings::VERSION.
- src/mumble/Messages.cpp and ServerHandler.cpp/.h: retain network-thread CryptSetup dispatch, qmCrypt lock order/lifetime protection, and video handling.
- src/mumble/VersionCheck.cpp: retain the fork repository update checks and merged repository-move fix.
- src/murmur/Messages.cpp: retain early self-only UserState rejection including file-transfer and screen-sharing fields.

No contributor policy, agent tooling, media, authentication, protocol or database behavior is removed. MurmurLocking.md was reviewed before resolving server code. No server code differs from origin/master.
