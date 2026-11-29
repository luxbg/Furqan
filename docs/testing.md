# Running tests

```
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild test -project Quran.xcodeproj -scheme Quran -destination 'platform=macOS'
```

Tests are hosted in the app binary (`TEST_HOST`; they `@testable import Quran`), but headless: under XCTest `Quran/main.swift`
starts a window-less `HeadlessHost` instead of `QuranApp`. No window, no sound, no mic, no `AppDelegate` (so no launch sweep of
Recordings), and `RecordingStore.path` throws for the real Application Support folder. Tests that need storage pass a temp `base`.

New tests must do the same: never call `SessionStore.defaultPath()` / `RecordingStore.folder()` without `base:`, never show an `NSWindow`.
`ReplayTests` stay opt-in (`QURAN_REPLAY_FILE`).
`MemoryFootprintTests` is opt-in (`TEST_RUNNER_QURAN_MEM=<file>`): prints the ASR footprint and writes the seeded word stream to
`<file>`; diff two builds' files to prove a change leaves recognition bit-identical.

Still hosted: the test process is the Quran binary (a Dock icon may flash). It stays `.regular` because an accessory-policy app
builds no SwiftUI accessibility tree and `OnboardingTests.testBeginAndSkipButtonsAreWired` needs it.
