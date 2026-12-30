# Chat-media data-URL encoding — 2026-11-30

`Log::videoToImg` and the image/GIF path previously allocated substrings and UTF-16 temporaries for every 72 base64 characters. Wrap once into an exactly sized buffer, then percent-encode ASCII in one batch. Release the original base64 buffer before allocating the escaped representation. The output retains the same MIME tags, escaping, line breaks, lack of trailing newline and strict final-HTML size limits.

## Measurements

Same Linux Debug, non-unity GCC 13.3 / Qt 6.4.2 configuration; three serial alternating baseline/candidate pairs, each taking five QtTest median observations. These are actual `Log::videoToImg` calls on a WebM-prefixed byte fixture. They measure HTML/data-URL construction, not demux, decoding, playback or the complete application UI. The 64 KiB fixture fits the normal inline-media budget; 1 MiB represents a larger configured budget. No network-volume reduction is claimed.

| Payload | Before ms, median (range) | After ms, median (range) | Reduction |
| --- | ---: | ---: | --- |
| 64KiB | 0.398438 (0.394531–0.414062) | 0.138672 (0.138672–0.150391) | 65.2% |
| 1MiB | 7.000000 (7.000000–7.375000) | 2.437500 (2.437500–2.437500) | 65.2% |
| 32B | 0.000641 (0.000641–0.000656) | 0.000618 (0.000610–0.000687) | Ranges overlap; no claim |

The large-payload ranges do not overlap. The 32-byte control overlaps and is deliberately excluded from the gain claim. [Summary](chat-media-benchmark.json), [all QtTest XML/text samples](chat-media-samples.json.gz), [environment](environment.json).

## Verification and build/test controls

All 14 compatibility rows pass on both revisions in every paired sample: empty data, padding, 72-character wrap boundaries, all byte values, explicit `+`/`/`/`=` escaping, decoded round trips, and strict video-budget equality/+1 behavior. Normal tests skip the timing rows unless `MUMBLE_BENCHMARK_MEDIA=1` is set. No existing assertions or test cases were disabled.

| Control | Before | After |
| --- | ---: | ---: |
| Full clean build | 317.80 s | Not repeated; no clean-build claim |
| Full build after a single Log.cpp edit | 125.02 s | 125.99 s |
| Median no-op build (3 runs) | 0.10 s | 0.08 s |
| Full CTest, 2 jobs | 240.60 s | 249.34 s |
| Passed / baseline-failed / pre-disabled suites | 42 / 2 / 1 | 42 / 2 / 1 |

No build or CTest speedup is claimed. Build/test controls are single observations except the no-op samples. The single-file baseline touches Log.cpp; the candidate builds the actual Log.cpp edit. Both trigger the existing broad UI-generation rebuild covered by open PR #67. Build/test work in open PRs #63, #67, #72 and #80 was excluded, as were video packetization/reassembly PRs #66/#71.

Both full builds passed with project warnings-as-errors and assertions enabled. The same pre-existing conversion warnings in positional-audio plugins remain. The initial opt-in measurement helper had a pedantic dlsym-cast error; it was fixed without relaxing warnings, and the successful 317.80 s clean rebuild is the reported clean baseline. The validation build also enabled the separate opt-in screen pipeline fixture; those two extra targets are not part of this PR's optimization.

CTest reproduces TestChatWebM's four headless playback/audio-clock cases and TestFileTransferEngine::selectedPinSurvivesCacheRemoval's empty QList assertion. The standalone engine's other cases passed separately on baseline (61 invocations). SQLite is enabled; MySQL/PostgreSQL service tests and online tests are omitted. OverlayTest was already disabled. Windows/macOS remain for CI.

[Build/test times and failed-suite names](chat-media-validation.json), [clean build](baseline-clean-build.log.gz), [baseline edit build](baseline-incremental-build.log.gz), [candidate build](media-build.log.gz), [baseline CTest](baseline-ctest.log.gz), [candidate CTest](media-ctest.log.gz), [remaining engine cases](baseline-engine-remaining.log.gz).

## Reproduction

Use a disposable checkout and the same build directory/configuration on both revisions. The fixture-only baseline is `7e6ef27da421dfbd9f7b9ab6c569774cf4e6954f`; its production sources equal origin/master `bc1ef1ed40072d163a781284ea859996e775b104`. Use the Debug configuration in AGENTS.md, non-unity/no LTO, with online and MySQL/PostgreSQL tests off. Cached SOCI/spdlog/RNNoise model sources may be reused through FETCHCONTENT_SOURCE_DIR settings; no compiler cache was used here.

```sh
# Build the fixture-only baseline first, then copy the runner outside build/.
cmake --build build -j 4
cp build/tests/TestGuiRunner /tmp/TestGuiRunner-baseline
# Switch to this PR's revision, retaining the same CMake configuration.
cmake --build build -j 4
cp build/tests/TestGuiRunner /tmp/TestGuiRunner-candidate
python3 scripts/performance/measure_chat_media.py \
  --baseline /tmp/TestGuiRunner-baseline --candidate /tmp/TestGuiRunner-candidate \
  --output /tmp/chat-media-comparison --repeat 3
QT_QPA_PLATFORM=offscreen ctest --test-dir build -j 2 --output-on-failure
```

Bigger opportunities are the existing UI build-graph fix, shared transfer-test compilation, and headless playback-clock repair. This change does not establish a playback, streaming, or full-UI latency gain.
