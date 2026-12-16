# Baseline test failures

All seven failing test functions match the previous scheduled run on 2026-12-09. See [comparison](baseline-failure-comparison.json). The merge changes only client log initialization; test sources and runtime implementations exercised by these failures are unchanged from origin/master.

- TestFileTransferEngine::selectedPinSurvivesCacheRemoval: pre-existing empty-QList assertion (Qt qlist.h:607).
- TestChatWebM: audioPlaybackAdvancesClockAndResumes, loopsAfterEnd, resumeAtClipEndRestartsImmediately and pauseResumeKeepsFrameSchedule; pre-existing headless audio/EOF clock and timeout failures.
- TestServerResolver: simpleSrv and srvCustomPort use external SRV fixtures returning NXDOMAIN in this environment; pre-existing external DNS failures.

These are baseline failures, not regressions from the logging-only merge. No assertions or failing tests were disabled. OverlayTest remains disabled by the existing configuration. The complete CTest log is retained.
