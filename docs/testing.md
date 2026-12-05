# Running tests

In a fresh Git worktree, run `./scripts/dev/bootstrap-worktree.sh` before building
or testing. It links the Whisper models and static library from the main checkout,
which must already contain the bundled model and `vendor/whisper/lib/libwhisper-all.a`.
Run the headless bootstrap self-check with `sh scripts/tests/test_bootstrap_worktree.sh`.

```
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild test -project Quran.xcodeproj -scheme Quran -destination 'platform=macOS'
```

Tests are hosted in the app binary (`TEST_HOST`; they `@testable import Quran`), but headless: under XCTest `Quran/main.swift`
starts a window-less `HeadlessHost` instead of `QuranApp`. No window, no sound, no mic, no `AppDelegate` (so no launch sweep of
Recordings), and `RecordingStore.path` throws for the real Application Support folder. Tests that need storage pass a temp `base`.

New tests must do the same: never call `SessionStore.defaultPath()` / `RecordingStore.folder()` without `base:`, never show an `NSWindow`.
`ReplayTests` stay opt-in (`QURAN_REPLAY_FILE`).
`MemoryFootprintTests` (opt-in, `QURAN_E2E=1`) prints the ASR footprint and asserts the seeded word stream equals
`Fixtures/tier0/seeded-stream.txt` byte for byte; `TEST_RUNNER_QURAN_MEM=<file>` also writes the stream out for a diff.

Still hosted: the test process is the Quran binary (a Dock icon may flash). It stays `.regular` because an accessory-policy app
builds no SwiftUI accessibility tree and `OnboardingTests.testBeginAndSkipButtonsAreWired` needs it.
