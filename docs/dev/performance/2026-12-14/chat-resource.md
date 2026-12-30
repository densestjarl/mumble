# Chat media resource loading

With file sharing enabled, `LogDocument::loadResource()` used to decode the complete data URL for the
file-card check and then decode it again for GIF/WebM dispatch. It also did that first decode before returning
an existing movie or video player. The candidate checks existing players first and shares one decoded payload
between file-card and media dispatch. Qt's static-image fallback is retained, and the dispatch buffer is
released before entering that fallback.

## Measurement

The opt-in `TestAnimatedImages::resourceLoadBenchmark` uses the production `LogDocument` on the GUI thread.
Valid GIF comment blocks enlarge an otherwise identical two-frame, 2x2 GIF to approximately 64 KiB and 1 MiB.
This isolates URL decoding and resource dispatch from codec complexity. URL construction is outside the timed
region. The fresh-load case includes document/movie creation and destruction. The reload case calls the
resource hook on an existing movie, which models Qt requesting its resource after the cache was cleared;
ordinary resource cache hits already bypass this hook. It is not a per-animation-frame or full-application
latency benchmark.

The same non-unity Debug build, compiler, libraries, hardware and harness are used on both revisions. Three
alternating baseline/candidate process pairs were measured. Each process reports QtTest's median of five
automatically calibrated observations; the table gives the median and range of three process results per
revision. The host has unrelated active tasks, so ranges matter.

| GUI-thread resource operation | Baseline ms, median (range) | Candidate ms, median (range) | Reduction |
| --- | ---: | ---: | ---: |
| 64 KiB fresh load | 0.508 (0.508–0.547) | 0.281 (0.281–0.297) | 44.6% |
| 1 MiB fresh load | 8.000 (8.000–8.250) | 4.312 (4.312–4.312) | 46.1% |
| 64 KiB player reload | 0.266 (0.266–0.266) | 0.030 (0.030–0.030) | 88.8% |
| 1 MiB player reload | 4.250 (4.188–4.250) | 0.469 (0.469–0.477) | 89.0% |

Every claimed range is non-overlapping. These are resource-hook gains; ordinary Qt cache hits already bypass
the hook. Exact fixture payload sizes are 65,630 and 1,048,670 bytes. [Process medians and iteration
counts](resource-samples.json), [summary](resource-summary.json), and [raw QtTest XML/text](samples.json.gz).

## Reproduce

Use the configuration from `AGENTS.md`, with the test-only baseline commit
`a09ac7fcafa07567106c1e793e761497e1e9d931`, then the production change on this branch. Keep the build
directory, job count and compiler-cache settings identical. Run each revision serially, alternating their
saved binaries if desired:

```sh
QT_QPA_PLATFORM=offscreen MUMBLE_BENCHMARK_CHAT_RESOURCE=1 \
  build/tests/TestGuiRunner TestAnimatedImages resourceLoadBenchmark \
  -median 5 -o sample.xml,xml -o sample.txt,txt
```

Both revisions must pass the GIF reload, WebM resource reload and file-card routing regressions. Normal CTest
skips the timing cases unless the opt-in environment variable is set. The payload is a valid, intentionally
simple GIF; absolute times for real clips depend on content and codec work.

## Streaming, build and test context

All six streaming samples decoded all 165 frames (15 warmup, 150 measured), with identical input RGB hashes.
No streaming gain is claimed: this change is in chat resource dispatch, outside the measured screen path.
Encoder/decoded hashes remain diagnostics rather than a bit-exact compatibility claim.

| Streaming metric, median of three samples | Baseline | Candidate |
| --- | ---: | ---: |
| Sender CPU % | 39.892 | 39.725 |
| Receiver CPU % | 6.241 | 6.116 |
| Server CPU % | 0.721 | 0.723 |
| Sender peak RSS, MiB | 187.992 | 188.285 |
| Receiver peak RSS, MiB | 96.832 | 97.301 |
| Server sampled RSS, MiB | 40.840 | 40.762 |
| Capture/encode time, ms/frame | 14.711 | 14.555 |
| Reassembly/decode time, ms/frame | 2.847 | 2.776 |
| Isolated encode calls, ms/frame | 2.124 | 2.118 |
| Isolated decode calls, ms/frame | 2.232 | 2.228 |
| Sender allocation requests/frame | 143.107 | 143.147 |
| Receiver allocation requests/frame | 69.740 | 69.747 |
| Sender allocation request bytes/frame | 31147878.013 | 31147947.787 |
| Receiver allocation request bytes/frame | 9086398.967 | 9086310.447 |
| Sender event-loop gap p99, ms | 21.572 | 21.355 |
| Receiver event-loop gap p99, ms | 7.251 | 6.913 |
| Encoded payload bytes/frame | 16953.047 | 16953.533 |
| Tunnel bytes/frame | 17419.733 | 17420.487 |

Reassembly still copies each payload once into fragment storage and once into the complete buffer: two
payload-sized copies on both revisions. This is a source-level count of that stage, not instrumentation of
every inlined, codec or full-pipeline copy. No copy reduction is claimed. [Streaming
ranges](streaming-baseline.json), [candidate ranges](streaming-candidate.json) and [per-frame/raw process
samples](samples.json.gz) retain the measurements.

The loopback harness runs a disposable real server and two Qt pipeline clients under Xvfb. It exercises
production screen capture, encoding, fragmentation, TLS tunneling, server relay, reassembly and decoding,
discarding 15 warmup frames and measuring 150 frames at 1920x1080 and 15 fps. These clients omit the complete
application UI, webcam devices, preview widgets, audio and UDP pacing. CPU uses one logical core as 100%;
client RSS is peak and server RSS is sampled. Allocation counts cover requests on the measured calling thread,
including all receiver fragments, not live heap size or codec worker allocations. Encoded and tunnel bytes
omit TLS/TCP/IP overhead. Event-loop gaps include harness drawing and validation work and do not measure the
complete Mumble UI. See the [metric definitions](../../../../scripts/performance/README.md).

The full non-unity Debug client/server/plugins/tests/benchmark builds passed, with assertions and project
warnings-as-errors enabled. Both clean builds compile 557 C++ translation units and generate 39 UI headers.
SQLite tests are enabled; online/MySQL/PostgreSQL tests are omitted. Windows/macOS and physical-device
execution remain for CI or separate measurements.

| Build/test control | Baseline | Candidate |
| --- | ---: | ---: |
| Clean build, eight jobs | 254.82 s | 174.47 s |
| One Log.cpp edit, eight jobs | 11.79 s | 12.28 s |
| Full CTest, two jobs | 240.51 s | 242.33 s |
| Passed / failed / pre-disabled suites | 44 / 2 / 1 | 44 / 2 / 1 |

Full CTest reproduces the same two failing suites: `TestChatWebM` has four headless playback/clock failures,
and `TestFileTransferEngine::selectedPinSurvivesCacheRemoval` aborts on an empty QList assertion. The new GIF,
WebM reload and file-card regressions pass on both revisions. Failing cases and assertions remain enabled; the
engine abort prevents later cases in that default suite from executing. The existing OverlayTest remains
disabled. [Baseline CTest](baseline-ctest.log.gz), [candidate CTest](candidate-ctest.log.gz), [JUnit
baseline](baseline-ctest.xml.gz), [candidate](candidate-ctest.xml.gz).

Build/test observations are single-run controls on a shared host, not evidence of a build or test
optimization. Warm filesystem caches and changing host contention can affect wall and CPU time. CTest cost
history was empty at the start of each full run. See [raw build measurements](build-results.json), [baseline
build](baseline-build.log.gz), [candidate build](candidate-build.log.gz) and [environment](environment.json).

To repeat the clean/edit measurements on an up-to-date configured build:

```sh
python3 scripts/performance/run_build_benchmark.py --build build \
  --output /tmp/clean-results --clean --jobs 8 --repeat 1
python3 scripts/performance/run_build_benchmark.py --build build \
  --output /tmp/edit-results --source src/mumble/Log.cpp --jobs 8 --repeat 1
QT_QPA_PLATFORM=offscreen ctest --test-dir build -j 2 --output-on-failure
```

Use the [loopback command](../../../../scripts/performance/README.md) for streaming, changing only output
paths and revision binaries between serial samples. Do not overlap build, CTest and runtime measurements.
Saved baseline/candidate binaries were used for alternating runtime runs.

## Scope and remaining opportunities

The open performance PRs [#81](https://github.com/densestjarl/mumble/pull/81) (outgoing chat data-URL
construction) and [#82](https://github.com/densestjarl/mumble/pull/82) (screen capture conversions) were
excluded. No changes from either were applied.

The initial build was interrupted when the tool connection failed and the host restarted. Its partial timings,
the short resume attempt and setup builds are excluded. Both complete clean measurements ran on the recovered
host with eight jobs. The initial exploratory probe samples are excluded from the tables; only the three
alternating process pairs are used.

Investigated an audio read-cursor rewrite for `ChatVideoAudioSource`. A probe on Qt 6.4.2 shows that removing
1,920 bytes from an unshared 96,000-byte QByteArray advances its data pointer by 1,920 bytes within the same
allocation; capacity stays 96,000 and the remaining 94,080 bytes are verified. The assumed mandatory front
shift is already avoided, so no rewrite was made. This does not measure latency or shared-buffer detachment.
[Probe result](audio-front-removal.json), [standalone source](audio-front-probe.cpp). Reproduce with `g++
-std=c++20 -O2 audio-front-probe.cpp -o probe $(pkg-config --cflags --libs Qt6Core)` and run `./probe`. No
additional production candidate was retained, and no performance claim is made for this probe.

Bigger opportunities, not implemented or claimed here: bounded reuse of padded decoded-image storage while
respecting queued QImage lifetimes; avoiding repeated whole-document scans in animation cleanup; moving screen
encoding off the UI thread; measuring complete-UI preview and webcam paths. The largest E2E test costs include
intentional transfer volumes, rate limits and cryptographic work; those checks remain intact.

The loopback server and allocation interposer binaries were fixed across all six paired runs. [Binary
hashes](binaries.json) identify the saved measurement executables.

A syntax-only compile of Log.cpp with both file sharing and chat WebM disabled also passed, exercising the
static-image fallback configuration.
