# Upstream sync evidence: 2026-12-16

COMPAT BREAK (existing upstream database downgrade limitation): official stable v1.5.939 cannot load schema-11 databases created by either the fork or official master. Mixed client/server sessions pass. No merge is performed by this task.

Fork master `a694a159b9f913784716a121b28e11209c9442d5` starts 184 ahead / 117 behind official master `db58a0fda9aab93c04d7db8f3d2f8ef77f2b5226`. PR #65 was squash-merged, so 114 commits in that ancestry count were already integrated. This merge adds the three new commits `cc696944a..db58a0fda` ([incremental range](new-merge-range.txt), [ancestry range](ancestry-merge-range.txt)). Both origin/master and upstream/master are ancestors of merge `786545a40c23d6ee77562734c30d1d25e446be4f`.

The resulting code diff exactly matches upstream's new log-file initialization fix: support non-ASCII Windows paths and continue startup if the log file cannot be opened ([diff](merge.diff.gz), [scope check](scope-check.json)). Twelve repeated conflicts retain the fork's reviewed implementations: CI/packaging controls, CodeQL, per-user macOS IPC directory, repeatable signing, connection admission/backpressure, safe file-save policy, network-thread crypt dispatch and locking, video routing, fork repository update checks, and self-only extension-state validation. [Resolution details](conflict-resolutions.md). AI-friendly contributor policy, agent tooling, media/file-transfer features, authentication, protocol and server/database behavior remain unchanged from origin/master.

Full Linux Debug non-unity client/server/plugins/tests build with warnings-as-errors: PASS. The 12 plugin warnings exactly match the previous run; no new warnings ([comparison](build-warning-comparison.json), [build](build.log.gz)). Official master reference build: PASS, zero warnings. Stable reference cache reused only after both binary hashes matched the previous manifest. [Fork manifest](fork-manifest.json), [master manifest](ref-master-manifest.json), [stable manifest](ref-stable-manifest.json), [commands](validation-commands.txt).

Full CTest including SQLite and online tests: 44 passed, 3 failed, 1 disabled. Failures: TestChatWebM, TestFileTransferEngine, TestServerResolver. See [summary](ctest-summary.json), [log](ctest.log.gz), [JUnit](ctest.xml.gz), and [baseline analysis](baseline-analysis.md). Assertions and failing tests were not disabled.

| Compatibility check | Result | Evidence |
|---|---|---|
| Additive protobuf and transport IDs vs master | PASS | [audit](protocol-master.json) |
| Additive protobuf and transport IDs vs stable | PASS | [audit](protocol-stable.json) |
| PROTOCOL.md, version negotiation, feature gates | PASS | [review](protocol-review.md), [diff](protocol.diff.gz) |
| Official master client → fork server | PASS, 125.35 s | [result](interop/master-client/result.json), [screenshot](interop/master-client/soak-complete.png) |
| Fork client → official master server | PASS, 125.65 s | [result](interop/master-server/result.json), [screenshot](interop/master-server/soak-complete.png) |
| Official stable client → fork server | PASS, 125.51 s | [result](interop/stable-client/result.json), [screenshot](interop/stable-client/soak-complete.png) |
| Fork client → official stable server | PASS, 125.74 s | [result](interop/stable-server/result.json), [screenshot](interop/stable-server/soak-complete.png) |
| Fork-to-fork controls | PASS, 125.62 s | [result](interop/fork-positive/result.json), [screenshot](interop/fork-positive/soak-complete.png) |
| Official master DB/config → fork | PASS | [result](database/master-to-fork/result.json), [log](database/master-to-fork/server.log.gz) |
| Fork DB/config → official master | PASS | [result](database/fork-to-master/result.json), [log](database/fork-to-master/server.log.gz) |
| Official stable DB/config → fork | PASS | [result](database/stable-to-fork/result.json), [log](database/stable-to-fork/server.log.gz) |
| Fork DB/config → official stable | **FAIL: schema 11 → 9** | [result](database/fork-to-stable/result.json), [log](database/fork-to-stable/server.log.gz) |
| Official master DB/config → stable control | **FAIL: schema 11 → 9** | [result](database/master-to-stable/result.json), [log](database/master-to-stable/server.log.gz) |

Every GUI session connects, verifies the user list, joins/moves channels, sends text both directions and receives text after a 125+ second soak, without unexpected disconnects, crashes, protocol errors or shutdown timeouts. Fork-only video/file controls disable against official servers and enable against fork servers. No file identity prompt appears. Fork-server fixtures also verify self-only extension state rejects attempts against another user. Logs and final screenshots accompany each result. SIGTERM at fixture completion is deliberate cleanup.

Stable's database downgrade failure reproduces with unmodified official master; it is existing upstream behavior, not caused by this merge. Both directions with official master and stable-to-fork loading pass, including stored authentication/channel checks and SQLite integrity. A safe rollback restores a consistent pre-upgrade schema-9 backup with the matching stable binary/config/TLS state. In-place downgrade needs a separately reviewed data migration; changing only the schema marker is unsafe and exceeds a small merge fix.

Windows/macOS execution, static Linux packaging, MySQL/PostgreSQL service tests and physical audio/video quality were not run locally. Platform CI remains necessary. Published evidence excludes fixture databases, keys, certificates and settings. Only clean temporary source worktrees created by this run are removed; reference binary caches remain.
