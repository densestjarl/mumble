# Merge resolutions

Merged upstream `d6a6f5e72..d559a302d` (10 commits) into existing PR #85 without rewriting history. Origin master is already an ancestor.

- `src/murmur/Messages.cpp`: retain fork `<climits>` for its size bounds and incoming `<cmath>` for finite listener-volume validation. Preserve both behaviors.
- `src/murmur/Server.cpp`: use upstream typed `ServerUser::message` → `Server::message` connection, superseding the prior fully qualified string-based signal fix. Incoming two-argument slot signature and `qobject_cast` sender lookup are retained. Both objects live on the main thread; automatic Qt signal delivery remains synchronous. Fork admission limits, lifecycle locks, crypto dispatch, and file/video relay code remain intact. Read `docs/dev/MurmurLocking.md` before resolving.
- Remove one incoming trailing space in the Portuguese translation. No translation text otherwise changes.

Automatic merges retain upstream version-write voice lock, listener finite-value filtering, transactional Ice ban validation, and client BanEditor lifetime fix. No contributor-policy, agent-tooling, protocol/schema, version-negotiation, or persisted-setting edits.

`git clang-format --diff --extensions cpp,h d6aba8da0` found one spacing adjustment in incoming Ice ban validation. Applied it in a focused FORMAT commit; no unrelated formatting.
