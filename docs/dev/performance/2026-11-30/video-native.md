# Native screen pixels — 2026-11-30

The X11 timer path normalized a captured image to RGBA, converted it to RGB888, then converted it back to RGBA before YUV/H.264 encoding. Keep the Unix grab's native QImage and map RGB32/ARGB32, RGB888 and RGBA to FFmpeg's matching input formats. RGB32 uses FFmpeg's endian-dependent alias. Premultiplied/other formats retain Qt's RGBA fallback. Profile scaling, encoder buffers, keyframes, protocol, rate limits, threading and receiver behavior are unchanged.

## Accepted gains

Five serial alternating baseline/candidate pairs under one Xvfb session, 1920x1080, 15 fps; each uses a fresh loopback server and two pipeline clients. Every run delivered/decoded all 165 frames (15 warmup, 150 measured). All ten input RGB hashes match. Every decoded frame passes dimension and background/moving-object color checks. CPU uses one logical CPU as 100%.

- Median sender CPU: **40.07% → 29.69%**, a **25.9%** reduction.
- Median sender peak RSS: **181.03 → 167.15 MiB**.
- Large allocation requests: **4 → 1/frame**, **31,104,000 → 8,294,400 bytes/frame** (73.3% fewer requested bytes). Three full-frame format-conversion passes are removed by source inspection. Counts measure allocation requests on the capture thread, not live heap or every copy/codec worker allocation.

Exploratory baseline/smoke runs are excluded from this five-pair comparison. These accepted ranges do not overlap. No frame-latency, codec-time, event-loop responsiveness, receiver/server or network-volume gain is claimed. Small movements in those controls are excluded from the performance claim. Bitstream/decoded hashes vary across unchanged runs; bit-exact output is not claimed.

## All measurements

Medians of five per-run values, with min–max ranges. Sender operation covers capture/conversion/encoding until frameEncoded; receiver covers reassembly/decode/RGBA conversion until frameDecoded. Codec time is separately interposed inside FFmpeg send/receive calls. Event-loop gaps are a 5 ms main-thread timer proxy that includes fixture drawing/validation work.

| Measurement | Before, median (range) | After, median (range) |
| --- | ---: | ---: |
| sender: CPU %, one logical CPU = 100% | 40.067 (39.549–40.541) | 29.688 (28.819–30.049) |
| sender: peak RSS MiB | 181.031 (180.914–188.332) | 167.152 (166.980–167.406) |
| sender: mean operation ms/frame | 13.278 (13.231–14.940) | 13.040 (11.363–13.079) |
| sender: codec-call ms/frame | 2.130 (2.116–2.160) | 2.178 (2.170–2.198) |
| sender: allocation calls/frame | 143.107 (143.093–143.147) | 11.000 (11.000–11.000) |
| sender: requested allocation bytes/frame | 31147854.360 (31147816.240–31147953.587) | 8328965.987 (8328947.280–8328980.773) |
| sender: allocations ≥1 MiB/frame | 4.000 (4.000–4.000) | 1.000 (1.000–1.000) |
| sender: requested bytes in ≥1 MiB allocations/frame | 31104000.000 (31104000.000–31104000.000) | 8294400.000 (8294400.000–8294400.000) |
| sender: event-loop gap p99 ms | 20.155 (20.132–21.544) | 19.902 (16.183–19.975) |
| receiver: CPU %, one logical CPU = 100% | 6.506 (6.444–6.578) | 6.516 (6.389–6.663) |
| receiver: peak RSS MiB | 97.688 (97.527–98.031) | 97.926 (97.211–98.211) |
| receiver: mean operation ms/frame | 2.800 (2.758–2.825) | 2.817 (2.757–2.845) |
| receiver: codec-call ms/frame | 2.193 (2.169–2.229) | 2.208 (2.174–2.236) |
| receiver: allocation calls/frame | 69.740 (69.727–69.773) | 69.753 (69.713–69.753) |
| receiver: requested allocation bytes/frame | 9086597.487 (9086077.620–9086684.887) | 9086513.473 (9085904.833–9086738.820) |
| receiver: allocations ≥1 MiB/frame | 1.000 (1.000–1.000) | 1.000 (1.000–1.000) |
| receiver: requested bytes in ≥1 MiB allocations/frame | 8294464.000 (8294464.000–8294464.000) | 8294464.000 (8294464.000–8294464.000) |
| receiver: event-loop gap p99 ms | 6.579 (6.416–7.261) | 6.592 (6.469–7.414) |
| encoded payload bytes/frame | 16947.013 (16941.220–16956.433) | 16949.993 (16940.640–16957.387) |
| tunnel bytes/frame | 17413.387 (17407.547–17423.227) | 17416.927 (17407.627–17424.400) |
| server CPU % | 0.632 (0.630–0.721) | 0.720 (0.632–0.813) |
| server end-of-run RSS MiB | 41.273 (41.238–41.375) | 41.289 (41.039–41.359) |

These are Qt pipeline clients, not the complete Mumble UI. They exercise real capture, H.264, packetization, TLS relay, reassembly and decoding. Webcam hardware, preview widgets, audio and UDP pacing are omitted. The fixture sets server video ceilings to 20 Mbit/s to avoid dropping the unpaced initial IDR. Tunnel bytes include Mumble framing and exclude TLS/TCP/IP overhead. Full-application UI latency and other platforms still need direct measurements.

[Summary](video-native.json), [all raw per-frame JSON, including rejected/diagnostic runs](video-samples.json.gz), [environment](environment.json), [measurement implementation and scope](../../../../src/tests/video-pipeline-benchmark/README.md). Receiver allocation summaries are regenerated from raw JSON with the current runner's common allocation aggregation; the instrumented scopes are identical on both revisions.

## Rejected attempt and diagnosis

Simply dropping the final RGBA→RGB→RGBA detour reduced large requests from four to two, but five alternating pairs showed sender CPU **40.35% → 49.03%**, operation time **14.38 → 17.07 ms/frame**, and event-loop p99 **21.02 → 25.10 ms**. That version was rejected despite its allocation count. Its CTest run was interrupted once the performance regression was established; no successful full-CTest claim is made for it.

A separate diagnostic interposer observed about **0 → 1,994 minor page faults/frame** after warmup, with similar scaler time (4.37 → 4.36 ms). This is evidence of changed allocation behavior, not a claim about an exact allocator implementation cause. System perf profiling was unavailable (`perf_event_paranoid=4`); no global settings were changed. The accepted implementation removes the earlier normalization as well and keeps the native pixel storage. A follow-up diagnostic pair measured 0.16 minor faults/frame on that path (baseline 0), with scaler time 4.38 versus 4.33 ms. Diagnostics are excluded from accepted gain measurements.

[Rejected results](video-copy-rejected.json), [rejected patch](video-copy-rejected.patch), [diagnostic summaries](video-diagnostics.json), [diagnostic interposer](video-diagnostic-allocations.c), [baseline diagnostic log](video-diagnostic-baseline.log.gz), [rejected diagnostic log](video-diagnostic-candidate.log.gz). Diagnostic log writes are excluded from accepted gain measurements.

## Verification and build/test controls

The new TestScreenCapture has 12 format/resolution rows: RGB32, ARGB32, RGB888, RGBA8888 and both premultiplied formats at 320x180 and 318x178. Each switches RGBA→source format→RGBA at fixed dimensions, checks actual H.264 decoding, colors, size and input immutability. All 14 invocations including setup/cleanup pass, with zero skips. The odd-width rows also exercise packed strides and padded decode output.

Full Linux client/server/plugins/tests build passed with project warnings-as-errors and assertions enabled. Same pre-existing positional-audio plugin conversion warnings remain. Baseline CTest: 42 passed, 2 failed, 1 pre-disabled; candidate: **43 passed, the same 2 failed, 1 pre-disabled** (one added suite). Failures are TestChatWebM's four headless playback/audio-clock cases and TestFileTransferEngine::selectedPinSurvivesCacheRemoval's empty QList assertion. The engine's other cases passed separately on baseline (61 invocations). No existing meaningful assertions or cases were disabled. SQLite enabled; MySQL/PostgreSQL service and online tests omitted. Windows/macOS and physical webcams remain for CI/hardware validation.

| Control | Before | After |
| --- | ---: | ---: |
| Full clean build | 317.80 s | Not repeated; no build gain claimed |
| Single Log.cpp edit baseline | 125.02 s | Different change scope |
| Final full validation rebuild | — | 141.13 s |
| Median no-op build, 3 samples | 0.10 s | 0.09 s |
| Full CTest, 2 jobs | 240.60 s | 249.33 s |

No build or CTest speedup is claimed. The initial allocation helper's pedantic dlsym-cast error was corrected without relaxing warnings before the successful clean baseline. Existing PRs #66/#71 (packetization/reassembly), #67/#72 (build work), and #63/#80 (CI duplication) were excluded.

[Build/test times](video-validation.json), [clean build](baseline-clean-build.log.gz), [final build](video-final-build.log.gz), [format regressions](video-formats.log.gz), [baseline CTest](baseline-ctest.log.gz), [candidate CTest](video-native-ctest.log.gz), [remaining baseline engine cases](baseline-engine-remaining.log.gz).

## Reproduction

Use one disposable measurement checkout/build tree. Fixture-only commit `c2f70d066` has baseline production code from origin/master `bc1ef1ed40072d163a781284ea859996e775b104`. Build it first using AGENTS.md's Debug, non-unity configuration, assertions/warnings-as-errors on, LTO off, SQLite on, MySQL/PostgreSQL/online tests off. Cached SOCI/spdlog/RNNoise model sources were reused; no compiler cache was used. Enable the opt-in Linux/glibc harness:

```sh
cmake -S . -B build -Dvideo-pipeline-benchmark=ON
cmake --build build -j 4
cp build/tests/BenchmarkVideoPipeline /tmp/video-baseline
# Switch to this PR's final revision; retain the identical build configuration.
cmake --build build -j 4
xvfb-run -a -s '-screen 0 1920x1080x24' \
  python3 scripts/performance/run_video_pipeline.py \
  --baseline /tmp/video-baseline --client build/tests/BenchmarkVideoPipeline \
  --allocator build/src/tests/video-pipeline-benchmark/libvideo_allocations.so \
  --server build/mumble-server --output /tmp/video-comparison --repeat 5
QT_QPA_PLATFORM=offscreen ctest --test-dir build -j 2 --output-on-failure
```

For diagnostic runs, build the linked C interposer with `cc -shared -fPIC -g -o diagnostic.so video-diagnostic-allocations.c -ldl`, substitute that allocator, and use a new output directory. It prints scaler time and capture-thread minor faults; its timings are diagnostic only. To reproduce the rejected version, apply the linked patch to the fixture-only revision with `git apply --unidiff-zero`.

Bigger opportunities: measure the complete application's UI/preview queues; investigate the remaining native capture buffer and receiver buffer reuse; repeat on optimized builds and webcam hardware. The existing UI generation/shared-test support PRs already cover measured build work. Headless WebM playback clocks still block a reliable chat-playback performance baseline.
