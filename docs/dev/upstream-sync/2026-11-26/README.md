# Upstream sync evidence: 2026-11-26

**COMPAT BREAK (existing, not introduced by this merge):** official stable v1.5.939 cannot open the fork's schema-11 database. Official master fails the same downgrade control. All four mixed client/server protocol and GUI sessions pass.

## Revisions

Writes went only to `densestjarl/mumble`, the repository that the old `gavmac11/mumble` URL redirects to, as authorized by the user. Official `mumble-voip/mumble` was used read-only. Fork master `bc1ef1ed4` was **173 ahead / 89 behind** upstream `fd5dad42c617556e550fbe916eb55a768d16f4c3`. Existing sync PR #65 was reused. Its head `9db2f782a` already contained fork master and was 49 commits behind upstream. Merge `1541ac507` brings in `08ac9b7ee..fd5dad42c` ([commits](new-merge-range.txt)). The cumulative PR range is `c7a8993ca..fd5dad42c` (89 commits, [first-parent list](merge-range.txt)). This was an ordinary two-parent merge with no rebase or force-push ([revisions](revisions.json)).

## Conflict resolutions

See the [resolved diff](resolution-review.diff).

- `src/Connection.cpp`: upstream (#7405) moved the TCP frame-length check into the header parse so an invalid body is never buffered. The fork already rejected oversize frames before buffering. One check remains, at upstream's location, with the fork's `"Host tried to send huge or invalid packet"` warning (asserted by `TestConnectionOutputQueue`). The fork's read admission, deferral and rejection logic is unchanged.
- `src/mumble/VersionCheck.cpp`: the fork's release updater is kept. Upstream's new `arch` query parameter (#7464) only affects the legacy update-check request that the fork replaced.

Everything else merged automatically. This includes upstream's msgACL group update and validation, the password and SuperUser authentication fixes, refusing to start without a certificate, ICE `meta->db` use, the PostgreSQL schema and extension fixes, the MinGW and Windows build fixes, the UserModel copy-iteration fix, and translations. Fork video/screen sharing, chat media, file transfer, AI tooling and the AI-friendly contributor policy are preserved.

## Build and tests

Linux Debug, non-unity client/server/plugins/tests build with warnings-as-errors and assertions on: PASS. The 12 plugin conversion warnings (8 unique) match the previous baseline, and nothing is new ([comparison](build-warning-comparison.json), [build log](build.log.gz)). CTest: **42 passed, 3 failed, 1 disabled** ([summary](ctest-summary.json), [log](ctest.log)). The failures match the recorded baseline signatures: `TestFileTransferEngine::selectedPinSurvivesCacheRemoval` (empty-QList assert), the `TestChatWebM` audio-clock/EOF checks, and `TestServerResolver`, whose SRV fixtures return NXDOMAIN ([DNS](dns-diagnostics.log)). Their sources are identical to fork master ([comparison](baseline-source-comparison.json)). `TestConnectionOutputQueue`, the database tests and `TestFileTransferE2E` pass.

## Compatibility matrix

| Check | Result | Evidence |
|---|---|---|
| Protocol descriptors/IDs vs official master | PASS | [audit](protocol-master.json) |
| Protocol descriptors/IDs vs stable v1.5.939 | PASS | [audit](protocol-stable.json) |
| PROTOCOL.md, version negotiation, capability gating | PASS | [review](protocol-review.md), [diff](protocol.diff) |
| Official master client → fork server | PASS, 125.71 s | [result](interop/master-client/result.json), [screenshot](interop/master-client/soak-complete.png) |
| Fork client → official master server | PASS, 125.76 s | [result](interop/master-server/result.json), [screenshot](interop/master-server/soak-complete.png) |
| Official v1.5.939 client → fork server | PASS, 125.62 s | [result](interop/stable-client/result.json), [screenshot](interop/stable-client/soak-complete.png) |
| Fork client → official v1.5.939 server | PASS, 125.86 s | [result](interop/stable-server/result.json), [screenshot](interop/stable-server/soak-complete.png) |
| Fork-to-fork identity and capability controls | PASS, 125.35 s | [result](interop/fork-positive/result.json), [screenshot](interop/fork-positive/soak-complete.png) |
| Official master DB/config → fork | PASS | [result](database/master-to-fork/result.json), [log](database/master-to-fork/server.log.gz) |
| Fork DB/config → official master | PASS | [result](database/fork-to-master/result.json), [log](database/fork-to-master/server.log.gz) |
| Official stable DB/config → fork | PASS | [result](database/stable-to-fork/result.json), [log](database/stable-to-fork/server.log.gz) |
| Fork DB/config → official stable | **FAIL: schema 11 → 9** | [result](database/fork-to-stable/result.json), [log](database/fork-to-stable/server.log.gz) |
| Official master DB → official stable (control) | **FAIL: schema 11 → 9** | [result](database/master-to-stable/result.json), [log](database/master-to-stable/server.log.gz) |

Each GUI session showed both users, joined Interop, exchanged text both ways, was moved to Root and back, and received a final message after 125+ seconds. Observer errors and shutdown timeouts were zero. On official servers, fork clients kept extension (video/file) controls disabled with no identity prompt. Fork-to-fork enabled them and announced file capability. All five final screenshots were inspected.

## Official reference provenance

Official master was built from a clean checkout at `fd5dad42c`: Debug, non-unity client/server, warnings-as-errors on, plugins/tests/LTO off. It built with zero warnings ([manifest](ref-master-manifest.json), [configure](ref-master-configure.log.gz), [build](ref-master-build.log.gz)). The latest official release is still v1.5.939 (`dfbac8d3d`). Its cached build was reused after both binary hashes were verified ([verification](ref-stable-manifest.json)). Builds are cached by SHA in `~/.cache/mumble-upstream-ref/`.

## Existing database downgrade limitation

Fork and official master both write schema 11 (`meta_key`/`meta_value`). Stable schema 9 expects `keystring`/`value` and fails with `no such column: value` ([schemas](database-schemas.json)). This is upstream behavior that the merge did not change. The proposed remedy is unchanged: roll back by restoring a consistent pre-upgrade schema-9 snapshot. A real down-migration would need separate review. No automatic downgrade was added.

## Not exercised locally

Windows/macOS execution, the static Linux CI lane, MySQL/PostgreSQL service tests (relevant to upstream's PostgreSQL fixes), and physical media capture/quality. Published evidence excludes fixture databases, keys, certificates and settings.
