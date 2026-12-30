# Baseline test failures and fixed regression

The final full CTest run has 44 passing suites, three failing suites and one disabled suite. All seven failing test functions exactly match the 2026-12-16 run ([comparison](baseline-failure-comparison.json)).

- TestFileTransferEngine::selectedPinSurvivesCacheRemoval: existing empty-QList assertion in Qt qlist.h:607.
- TestChatWebM: audioPlaybackAdvancesClockAndResumes, loopsAfterEnd, resumeAtClipEndRestartsImmediately and pauseResumeKeepsFrameSchedule: existing headless audio/EOF clock and timeout failures.
- TestServerResolver: simpleSrv and srvCustomPort: existing external DNS fixture failures.

No assertions or failing tests were disabled. OverlayTest stays disabled by the existing configuration. No new failing suites/functions remain after the fix.

Before the signal-name fix, TestFileTransferE2E and TestFileTransferMainWindow failed login because upstream's namespace rename broke a string-based signal connection. After the two-line fully qualified SIGNAL/SLOT fix, both suites pass in the complete rerun. See [before-fix log](ctest-before-fix.log.gz) and [final log](ctest.log.gz). This supplies regression coverage using real client/server connections rather than a mirrored source assertion. Unmodified upstream master reproduces the same login failure in the reference GUI matrix.
