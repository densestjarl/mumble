# Baseline failures

Full CTest: 44 passed, three baseline suites failed, one existing disabled OverlayTest. All seven failing functions match the prior 2026-12-23 run (baseline-failure-comparison.json). No assertions or failing tests were disabled.

- TestChatWebM: audioPlaybackAdvancesClockAndResumes, loopsAfterEnd, resumeAtClipEndRestartsImmediately, pauseResumeKeepsFrameSchedule. Same headless audio/EOF clock/timeouts; reported elapsed time varies.
- TestFileTransferEngine: selectedPinSurvivesCacheRemoval. Same empty-QList assertion in Qt qlist.h:607.
- TestServerResolver: simpleSrv and srvCustomPort. Same external DNS fixture mismatches.

The real-client file-transfer MainWindow suite and file-transfer end-to-end suite pass, exercising the incoming typed signal connection. Tests ran on merge 9267c27d7. A subsequent one-space FORMAT-only change 661b66c43 was rebuilt before official interoperability; no behavior changed and the full suite was not repeated for whitespace.
