# Upstream sync evidence: 2026-12-02

**COMPAT BREAK (existing, inherited upstream behavior):** stable v1.5.939 cannot open a schema-11 database created by the fork. Official master reproduces the same downgrade failure. Mixed client/server protocol and GUI compatibility passes in all four combinations. No automatic database downgrade is attempted.

## Revisions and scope

Fork master `bc1ef1ed40072d163a781284ea859996e775b104` was **173 ahead / 100 behind** official master `0d30a6da86c4b2ffd42db13bba62abbed0618ff6`. Existing PR #65 is reused. Its previous head `ef01fa9aceeb9a42b24c39105505c3d3fa8cd153` already contains fork master. No competing active sync run was found.

Merge `1a1813b8a8be784e003f5b4075405d508432c9da` adds `fd5dad42c..0d30a6da8` (11 commits; [list](new-merge-range.txt)). The cumulative upstream range is `c7a8993ca..0d30a6da8` (100 commits; [list](merge-range.txt)). The previous PR head, fork master and current upstream are all ancestors. There is no rebase, force-push or master update. See [revisions](revisions.json).

All writes target `densestjarl/mumble`. Official `mumble-voip/mumble` is used read-only. Main and existing worktrees are untouched. The fresh worktree initializes recursive submodules and reuses the documented build cache through a temporary source-path symlink. See [commands](validation-commands.txt).

## Conflict resolutions

Three files conflict around upstream #7415's crypto locking changes. See [resolved diff](resolution-review.diff).

- `src/mumble/Messages.cpp`: keep the fork's empty GUI CryptSetup handler. The network thread consumes CryptSetup before dispatch, preventing late GUI updates of replaced crypto state.
- `src/mumble/ServerHandler.h`: retain protected crypto state, the separate `qmCrypt` mutex, and `processCryptSetup`. Do not expose crypto state or `qmUdp` to the GUI as upstream's alternate implementation does.
- `src/mumble/ServerHandler.cpp`: retain `qmCrypt` guards, lifetime/null checks, network-thread setup, and unlock-before-send/dispatch behavior. Preserve video dispatch. Adopt upstream's encryption-buffer placement inside the UDP branch, below `qmUdp`. Lock ordering remains `qmUdp` then `qmCrypt` whenever both are needed. The existing TestServerHandlerCrypt regression suite covers setup/resync without GUI dispatch and stats during disconnect.

The server's encryption buffer becomes `thread_local` as upstream requires; per-user encryption remains locked by `qmCrypt`. Default-port constants/Net cleanup, QMap include and escaped name-pattern hyphens merge automatically. The default port, build override, authentication and database schema are unchanged. Earlier Connection.cpp and VersionCheck.cpp resolutions remain intact; see the [previous report](../2026-11-26/README.md).

Fork video/screen sharing, chat media, file transfer, AI features, agent tooling and the AI-friendly contributor policy remain intact.

## Build and tests

Full Linux Debug, non-unity client/server/plugins/tests build, warnings-as-errors and assertions enabled: **PASS**. The 12 plugin warnings match the previous build exactly; no new warnings ([comparison](build-warning-comparison.json), [build](build.log.gz), [configure](configure.log.gz)).

CTest: **42 passed, 3 failed, 1 disabled** ([summary](ctest-summary.json), [log](ctest.log), [JUnit](ctest.xml)). The failures reproduce the previously recorded baseline signatures:

- TestFileTransferEngine: `selectedPinSurvivesCacheRemoval` hits an empty-QList assertion.
- TestChatWebM: audio clock, looping and EOF timing checks.
- TestServerResolver: external SRV fixtures return NXDOMAIN, verified again with dig ([DNS](dns-diagnostics.log)).

The test, transfer and media sources are unchanged from fork master ([source comparison](baseline-source-comparison.json)). Resolver changes are includes only. No failing tests or meaningful assertions were removed. TestServerHandlerCrypt, TestConnectionOutputQueue, TestMumbleProtocol, database suites and TestFileTransferE2E pass.

## Compatibility matrix

| Check | Result | Evidence |
|---|---|---|
| Protocol descriptors/IDs vs official master | PASS | [audit](protocol-master.json) |
| Protocol descriptors/IDs vs stable v1.5.939 | PASS | [audit](protocol-stable.json) |
| PROTOCOL.md, version negotiation and capability gating | PASS | [review](protocol-review.md), [diff](protocol.diff) |
| Official master client → fork server | PASS, 125.37 s | [result](interop/master-client/result.json), [screenshot](interop/master-client/soak-complete.png) |
| Fork client → official master server | PASS, 125.70 s | [result](interop/master-server/result.json), [screenshot](interop/master-server/soak-complete.png) |
| Official v1.5.939 client → fork server | PASS, 125.65 s | [result](interop/stable-client/result.json), [screenshot](interop/stable-client/soak-complete.png) |
| Fork client → official v1.5.939 server | PASS, 125.39 s | [result](interop/stable-server/result.json), [screenshot](interop/stable-server/soak-complete.png) |
| Fork-to-fork capability controls | PASS, 125.63 s | [result](interop/fork-positive/result.json), [screenshot](interop/fork-positive/soak-complete.png) |
| Official master DB/config → fork | PASS | [result](database/master-to-fork/result.json), [log](database/master-to-fork/server.log.gz) |
| Fork DB/config → official master | PASS | [result](database/fork-to-master/result.json), [log](database/fork-to-master/server.log.gz) |
| Official stable DB/config → fork | PASS | [result](database/stable-to-fork/result.json), [log](database/stable-to-fork/server.log.gz) |
| Fork DB/config → official stable | **FAIL: schema 11 → 9** | [result](database/fork-to-stable/result.json), [log](database/fork-to-stable/server.log.gz) |
| Official master DB → official stable control | **FAIL: schema 11 → 9** | [result](database/master-to-stable/result.json), [log](database/master-to-stable/server.log.gz) |

Every GUI session shows both users, joins Interop, exchanges text in both directions, moves the GUI client to Root and back, and receives final text after 125+ seconds. No observer protocol errors, spontaneous crashes, disconnects or shutdown timeouts. SIGTERM after measurement is intentional fixture cleanup. On official servers, fork clients keep video/file controls disabled and show no identity prompt. Fork-to-fork enables the controls and announces file capability/delivery receipts, proving automatic identity setup succeeds without a prompt. All five final screenshots were inspected. These checks exercise connection and control traffic; they do not assess physical audio/video quality.

## Reference provenance and database limitation

Official master is built from a clean detached checkout of `0d30a6da8`, with Debug client/server, unity/plugins/tests/LTO off, and warnings-as-errors on. It builds with zero warnings ([manifest](ref-master-manifest.json), [configure](ref-master-configure.log.gz), [build](ref-master-build.log.gz)). GitHub's latest official release remains v1.5.939 (`dfbac8d3d`); both cached binary hashes match its manifest ([verification](ref-stable-manifest.json)). Reference caches remain under `~/.cache/mumble-upstream-ref/<sha>`.

Fork and official master write schema 11 (`meta_key`/`meta_value`); stable expects schema 9 (`keystring`/`value`; [schemas](database-schemas.json)) and fails with `no such column: value`. Official master → stable is the same failing control. The safe rollback remedy is restoring a consistent pre-upgrade schema-9 snapshot with the matching binary, config and TLS state. A real down-migration requires a separately reviewed migration, beyond a small merge fix.

## Coverage limits

Windows/macOS execution, static Linux builds, MySQL/PostgreSQL service tests and physical media quality were not exercised locally. CI remains necessary for those platform builds. Published evidence excludes fixture databases, private keys, certificates and settings.
