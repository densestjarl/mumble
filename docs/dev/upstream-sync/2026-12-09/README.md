# Upstream sync evidence: 2026-12-09

**COMPAT BREAK (existing, inherited upstream behavior):** stable v1.5.939 cannot load schema-11 databases written by either the fork or official master. All mixed client/server GUI sessions pass. Database downgrade requires the remedy below; do not merge as part of this task.

## Revisions and conflict resolutions

Fork master `bc1ef1ed4` was **173 ahead / 114 behind** official master `cc696944a04c516802c85ceb020747a796c8e8cb`. Existing PR #65 is reused; no competing active sync run was found. Merge `7db31c2a4` adds `0d30a6da8..cc696944a` (14 commits; [new range](new-merge-range.txt)). The cumulative upstream range is `c7a8993ca..cc696944a` (114 commits; [full range](merge-range.txt)). Fork master and previous PR head `10d4ad320` are ancestors. See [revisions](revisions.json).

Two non-trivial resolutions ([resolved diff](resolution-review.diff.gz)):

- `JSONSerialization.cpp`: use upstream's `Settings::VERSION` while retaining the fork's safe file-save folder-history policy marker. Upstream's missing-version fallback and malformed-settings handling land normally.
- `murmur/Messages.cpp`: use upstream's earlier self-only UserState rejection, including listening volume adjustments, and retain screen-sharing/file-transfer capability and receipt fields in that rejection. Remove the obsolete late check. Upstream's token/hash sanitization and Ice texture fixes land normally.

The regression harness sends each fork self-only field against another user together with a channel move, waits for an ordered ping response, and verifies neither the flag nor channel changed. Every fork-server fixture passes this check. Earlier crypto locking and review fixes remain intact. Fork video/screen sharing, chat media, file transfer, AI features, agent tooling and AI-friendly contributor policy are preserved. No rebase, force-push, master update or upstream write occurs.

## Build and tests

Full Linux Debug client/server/plugins/tests build, non-unity, warnings-as-errors and assertions enabled: **PASS**. The 12 plugin warnings match the previous run, with no new warnings ([comparison](build-warning-comparison.json), [build](build.log.gz), [online-test rebuild](build-online.log.gz)). Official master and stable reference builds both pass with **zero warnings**. The documented fork build cache and stable reference cache were missing, so fresh caches were built. Reference builds remain under `~/.cache/mumble-upstream-ref/<sha>` ([fork manifest](fork-build-manifest.json), [master manifest](ref-master-manifest.json), [stable manifest](ref-stable-manifest.json), [commands](validation-commands.txt)).

Full CTest, including SQLite and online tests: **42 passed, 3 baseline failures, 1 disabled** ([summary](ctest-summary.json), [log](ctest.log), [JUnit](ctest.xml.gz)). The seven failing assertion sites exactly match the preceding run ([comparison](baseline-failure-comparison.json)); related sources are unchanged ([source comparison](baseline-source-comparison.json)).

- TestFileTransferEngine: existing empty-QList assertion in selectedPinSurvivesCacheRemoval.
- TestChatWebM: existing audio clock, loop and two EOF timing assertions.
- TestServerResolver: two external SRV fixtures return NXDOMAIN ([DNS](dns-diagnostics.log.gz)).

No assertions or failing tests were disabled. TestServerHandlerCrypt, TestConnectionOutputQueue, TestSettingsJSONSerialization, protocol/database suites and TestFileTransferE2E pass.

## Compatibility matrix

| Check | Result | Evidence |
|---|---|---|
| Additive protobuf fields/IDs vs official master | PASS | [audit](protocol-master.json) |
| Additive protobuf fields/IDs vs stable v1.5.939 | PASS | [audit](protocol-stable.json) |
| PROTOCOL.md, version negotiation and capability gating | PASS | [review](protocol-review.md), [diff](protocol.diff.gz) |
| Official master client → fork server | PASS, 125.58 s | [result](interop/master-client/result.json), [screenshot](interop/master-client/soak-complete.png) |
| Fork client → official master server | PASS, 125.68 s | [result](interop/master-server/result.json), [screenshot](interop/master-server/soak-complete.png) |
| Official v1.5.939 client → fork server | PASS, 125.61 s | [result](interop/stable-client/result.json), [screenshot](interop/stable-client/soak-complete.png) |
| Fork client → official v1.5.939 server | PASS, 125.34 s | [result](interop/stable-server/result.json), [screenshot](interop/stable-server/soak-complete.png) |
| Fork-to-fork capability controls | PASS, 125.57 s | [result](interop/fork-positive/result.json), [screenshot](interop/fork-positive/soak-complete.png) |
| Official master DB/config → fork | PASS | [result](database/master-to-fork/result.json), [log](database/master-to-fork/server.log.gz) |
| Fork DB/config → official master | PASS | [result](database/fork-to-master/result.json), [log](database/fork-to-master/server.log.gz) |
| Official stable DB/config → fork | PASS | [result](database/stable-to-fork/result.json), [log](database/stable-to-fork/server.log.gz) |
| Fork DB/config → official stable | **FAIL: schema 11 → 9** | [result](database/fork-to-stable/result.json), [log](database/fork-to-stable/server.log.gz) |
| Official master DB → official stable control | **FAIL: schema 11 → 9** | [result](database/master-to-stable/result.json), [log](database/master-to-stable/server.log.gz) |

Every GUI session verifies both users, channel joins/moves, text in both directions, then final text after 125+ seconds without observer protocol errors, disconnects, crashes or shutdown timeouts. Fork video/file controls remain disabled against official servers. Fork-to-fork controls enable, with automatic file identity setup and capability/receipt announcements. No identity prompts appear. Final screenshots were inspected. SIGTERM after verification is intentional cleanup. The initial harness attempt used a self-directed text barrier that Mumble does not echo; it was corrected to ping replies and the complete matrix rerun after both reference builds finished.

Protocol additions are optional/repeated, existing tags/types are unchanged, and TCP/UDP IDs do not collide. This upstream increment changes no protocol or version-encoding files. Source diffs are additions only: PROTOCOL.md +265, Mumble.proto +53, MumbleUDP.proto +40.

## Database limitation and proposed remedy

Current official master and the fork use schema 11 with meta_key/meta_value; stable uses schema 9 with keystring/value ([schemas](database-schemas.json)). Stable fails with no such column: value on both fork-created and official-master-created databases. This reproduces the existing upstream downgrade limitation; this merge introduces no schema change. Both directions with official master pass, and stable-to-fork passes, including stored authentication/channel and SQLite integrity.

Restore a consistent pre-upgrade schema-9 backup together with its matching stable binary, config and TLS state for rollback. Supporting in-place downgrade needs a separately reviewed schema/data down-migration; changing the version marker alone would be unsafe. This exceeds a small, clearly correct merge fix.

## Coverage limits and cleanup

Windows/macOS execution, static Linux builds, MySQL/PostgreSQL service tests and physical audio/video quality were not exercised locally. Platform CI remains necessary. Evidence excludes fixture databases, keys, certificates and settings. Existing worktrees and uncommitted work are preserved; only clean temporary source worktrees created by this run are removed. Reference build caches and local detailed evidence are retained.
