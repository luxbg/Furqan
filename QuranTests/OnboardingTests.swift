import XCTest
import SwiftUI
import AVFoundation
@testable import Quran

final class OnboardingTests: XCTestCase {
    private var suite: UserDefaults!
    private let suiteName = "OnboardingTests"

    override func setUp() {
        super.setUp()
        suite = UserDefaults(suiteName: suiteName)
        suite.removePersistentDomain(forName: suiteName)
    }
    override func tearDown() { suite.removePersistentDomain(forName: suiteName); super.tearDown() }

    private func settings() -> AppSettings { AppSettings(defaults: suite) }

    // MARK: first run

    func testFirstRunFlagDefaultsOffAndPersists() {
        let s = settings()
        XCTAssertFalse(s.onboardingDone)
        s.onboardingDone = true
        XCTAssertTrue(settings().onboardingDone)
    }

    func testNewInstallShowsOnce() {
        let s = settings()
        var state = OnboardingState()
        state.launch(settings: s, existingUser: false)
        XCTAssertTrue(state.isOpen)
        state.finish(settings: s)
        // A relaunch reads only what was stored: no hand-set flag.
        var next = OnboardingState()
        next.launch(settings: settings(), existingUser: false)
        XCTAssertFalse(next.isOpen)
    }

    func testFinishSetsTheFlag() {
        let s = settings()
        var state = OnboardingState()
        state.launch(settings: s, existingUser: false)
        XCTAssertFalse(s.onboardingDone)
        state.finish(settings: s)
        XCTAssertFalse(state.isOpen)
        XCTAssertTrue(settings().onboardingDone)
    }

    /// The sheet's controls, pressed through accessibility: Begin and Skip each call their own closure and not the other's.
    #if os(macOS)
    @MainActor func testBeginAndSkipButtonsAreWired() throws {
        var begun = 0, skipped = 0
        // English pinned: the buttons are found by their labels, whatever the system language.
        let sheet = OnboardingSheet(settings: settings(), begin: { begun += 1 }, skip: { skipped += 1 }, initialMic: .authorized,
                                    refreshesOnActivate: false).environment(\.locale, Locale(identifier: "en"))
        let host = NSHostingView(rootView: sheet)
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 560, height: 420), styleMask: [.titled], backing: .buffered, defer: true)
        try withExtendedLifetime(window) {  // NSView.window is weak: the window must outlive the presses
            window.contentView = host  // never shown
            host.layoutSubtreeIfNeeded()
            let press = NSSelectorFromString("accessibilityPerformPress")  // private to SwiftUI's nodes: fail clearly if it goes away
            func tap(_ label: String) throws {
                let button = try XCTUnwrap(Self.element(in: host, label: label), "no \(label) button in the accessibility tree")
                guard button.responds(to: press) else { return XCTFail("\(type(of: button)) no longer answers accessibilityPerformPress") }
                _ = button.perform(press)  // the BOOL result is not a pointer: ignored, the closures say what happened
            }
            try tap("Begin")
            XCTAssertEqual([begun, skipped], [1, 0])
            try tap("Skip")
            XCTAssertEqual([begun, skipped], [1, 1])
        }
    }

    /// First accessibility element under `root` whose label is `label`.
    private static func element(in root: NSObject, label: String) -> NSObject? {
        // SwiftUI's nodes are private NSObject subclasses that answer the accessibility selectors but do not conform to the protocol.
        func ask(_ name: String) -> Any? {
            let sel = NSSelectorFromString(name)
            return root.responds(to: sel) ? root.perform(sel)?.takeUnretainedValue() : nil
        }
        if ask("accessibilityLabel") as? String == label, ask("accessibilityRole") as? String == NSAccessibility.Role.button.rawValue { return root }
        for child in (ask("accessibilityChildren") as? [NSObject] ?? []) { if let hit = element(in: child, label: label) { return hit } }
        return nil
    }
    #endif

    func testExistingUserCheckIsSkippedOnceDone() {
        let s = settings()
        s.onboardingDone = true
        var state = OnboardingState()
        var checked = false
        state.launch(settings: s, existingUser: { checked = true; return false }())
        XCTAssertFalse(checked)
        XCTAssertFalse(state.isOpen)
    }

    func testHistoryIsOnlyOpenedWhenNothingElseDecides() {
        var opened = 0
        suite.set(true, forKey: "followCursor")
        XCTAssertTrue(Onboarding.isExistingUser(defaults: suite, hasSessions: { opened += 1; return false }()))
        XCTAssertEqual(opened, 0)
        suite.removePersistentDomain(forName: suiteName)
        XCTAssertFalse(Onboarding.isExistingUser(defaults: suite, hasSessions: { opened += 1; return false }()))
        XCTAssertEqual(opened, 1)
    }

    func testExistingUserIsNeverAsked() {
        let s = settings()
        var state = OnboardingState()
        state.launch(settings: s, existingUser: true)
        XCTAssertFalse(state.isOpen)
        XCTAssertTrue(settings().onboardingDone)
    }

    func testExistingUserDetection() {
        XCTAssertFalse(Onboarding.isExistingUser(defaults: suite, hasSessions: false))
        XCTAssertTrue(Onboarding.isExistingUser(defaults: suite, hasSessions: true))
        suite.set(7, forKey: "lastReadPage")
        XCTAssertTrue(Onboarding.isExistingUser(defaults: suite, hasSessions: false))
        suite.removePersistentDomain(forName: suiteName)
        settings().strictness = .standard
        XCTAssertTrue(Onboarding.isExistingUser(defaults: suite, hasSessions: false))
    }

    func testReturningUserWhoOnlyChangedRetentionIsDetected() {
        let s = settings()  // creating the settings writes the retention defaults: not a prior install
        XCTAssertFalse(Onboarding.isExistingUser(defaults: suite, hasSessions: false))
        s.deleteRecordingsAfterDays = 7
        XCTAssertTrue(Onboarding.isExistingUser(defaults: suite, hasSessions: false))
        suite.removePersistentDomain(forName: suiteName)
        let t = settings()
        t.keepHistoryDays = 90
        XCTAssertTrue(Onboarding.isExistingUser(defaults: suite, hasSessions: false))
    }

    func testFirstLaunchFlagsAloneAreNotPriorSettings() {
        let s = settings()
        s.onboardingDone = true
        s.seenEyeHint = true
        XCTAssertFalse(Onboarding.isExistingUser(defaults: suite, hasSessions: false))
    }

    func testLaunchDecidesOnlyOnce() {
        let s = settings()
        var state = OnboardingState()
        state.launch(settings: s, existingUser: false)
        state.finish(settings: s)
        suite.removePersistentDomain(forName: suiteName)  // flag gone: a re-fired onAppear must still not reopen it
        state.launch(settings: settings(), existingUser: false)
        XCTAssertFalse(state.isOpen)
    }

    func testOverrideShowsOrHides() {
        let s = settings()
        s.onboardingDone = true
        var shown = OnboardingState()
        shown.launch(settings: s, existingUser: true, override: true)
        XCTAssertTrue(shown.isOpen)
        suite.removePersistentDomain(forName: suiteName)
        var hidden = OnboardingState()
        hidden.launch(settings: settings(), existingUser: false, override: false)
        XCTAssertFalse(hidden.isOpen)
    }

    func testReopenFromSettings() {
        let s = settings()
        var state = OnboardingState()
        state.launch(settings: s, existingUser: true)
        state.reopen()
        XCTAssertTrue(state.isOpen)
        state.finish(settings: s)
        XCTAssertFalse(state.isOpen)
    }

    func testReopenWithNoWindowWaitsForTheNextOne() {
        let s = settings()
        s.onboardingDone = true
        var state = OnboardingState()
        state.launch(settings: s, existingUser: false, reopenPending: true)
        XCTAssertTrue(state.isOpen)
    }

    // MARK: microphone

    func testMicStatusMapping() {
        XCTAssertEqual(MicAccess(.notDetermined), .notDetermined)
        XCTAssertEqual(MicAccess(.authorized), .authorized)
        XCTAssertEqual(MicAccess(.denied), .denied)
        XCTAssertEqual(MicAccess(.restricted), .restricted)
    }

    func testMicRefreshWhileOpen() {
        var mic = MicState(.denied)
        mic.refresh { .authorized }  // back from System Settings
        XCTAssertEqual(mic.access, .authorized)
        mic.refresh { .denied }
        XCTAssertEqual(mic.access, .denied)
        mic.set(.notDetermined)
        XCTAssertEqual(mic.access, .notDetermined)
    }

    // MARK: hints

    private func recording(_ h: inout FirstUseHints, whole: Bool = false, mistakes: Int = 0) {
        h.refresh(isRecording: true, showsWholePage: whole, mistakes: mistakes)
    }

    func testEyeHintOnlyWhileRecordingWithPageHidden() {
        var h = FirstUseHints()
        h.refresh(isRecording: false, showsWholePage: false, mistakes: 0)
        XCTAssertNil(h.active)
        recording(&h)
        XCTAssertEqual(h.active, .eye)
        recording(&h, whole: true)
        XCTAssertNil(h.active)
    }

    func testShownIsNotSeenUntilItDwells() {
        var h = FirstUseHints()
        recording(&h)
        XCTAssertFalse(h.seenEye)
        h.dwelled()
        XCTAssertTrue(h.seenEye)
    }

    func testRedWordReplacingEyeLeavesEyeForLater() {
        var h = FirstUseHints()
        recording(&h)
        recording(&h, mistakes: 1)  // before the eye hint dwelled
        XCTAssertEqual(h.active, .redWord)
        XCTAssertFalse(h.seenEye)
        h.expire()
        recording(&h, mistakes: 1)  // the caller re-evaluates after expiry
        XCTAssertEqual(h.active, .eye)
        h.expire()
        recording(&h, mistakes: 1)
        XCTAssertNil(h.active)
        XCTAssertTrue(h.seenEye && h.seenRedWord)
    }

    func testRecordingEndingBeforeDwellKeepsTheHint() {
        var h = FirstUseHints()
        recording(&h)
        h.refresh(isRecording: false, showsWholePage: false, mistakes: 0)
        XCTAssertNil(h.active)
        XCTAssertFalse(h.seenEye)
        recording(&h)
        XCTAssertEqual(h.active, .eye)
    }

    func testActingOnAHintCountsAndClearsIt() {
        var h = FirstUseHints()
        recording(&h, mistakes: 1)
        h.acted(.redWord)
        XCTAssertTrue(h.seenRedWord)
        XCTAssertNil(h.active)
        recording(&h, mistakes: 1)
        XCTAssertEqual(h.active, .eye)
    }

    func testSeenHintsNeverReturn() {
        var h = FirstUseHints(seenEye: true, seenRedWord: true)
        recording(&h, mistakes: 5)
        XCTAssertNil(h.active)
    }

    func testHintFlagsPersistThroughSave() {
        let s = settings()
        var h = FirstUseHints(settings: s)
        recording(&h, mistakes: 1)
        h.dwelled()
        h.save(to: s)
        let again = FirstUseHints(settings: settings())
        XCTAssertTrue(again.seenRedWord)
        XCTAssertFalse(again.seenEye)
    }

    // MARK: saved sessions

    private func tempFolder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("onboarding-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    func testEmptyRecordingsFolderIsANewUser() throws {
        let store = try SessionStore(path: ":memory:")
        XCTAssertFalse(Onboarding.hasSavedSessions(store: store, recordings: try tempFolder()))
        XCTAssertFalse(Onboarding.hasSavedSessions(store: store, recordings: nil))
        XCTAssertFalse(Onboarding.hasSavedSessions(store: nil, recordings: nil))
    }

    func testRecordingFileMeansExistingUser() throws {
        let folder = try tempFolder()
        try Data().write(to: folder.appendingPathComponent(".DS_Store"))
        XCTAssertFalse(Onboarding.hasSavedSessions(store: nil, recordings: folder))
        try Data([1]).write(to: folder.appendingPathComponent("session-1.m4a"))
        XCTAssertTrue(Onboarding.hasSavedSessions(store: nil, recordings: folder))
    }

    func testSavedSessionMeansExistingUser() throws {
        let store = try SessionStore(path: ":memory:")
        try store.save(SessionRecord(date: Date(), firstFlat: 0, lastFlat: 0, firstPage: 1, lastPage: 1, accuracy: 1, durationSeconds: 5,
                                     audioPath: nil))
        XCTAssertTrue(Onboarding.hasSavedSessions(store: store, recordings: nil))
    }

    // MARK: reopen

    #if os(macOS)
    func testReopenWithAWindowPostsAndWaits() {
        let center = NotificationCenter()  // isolated: the test host's own windows never see it
        var requested = 0
        var posted = 0
        let token = center.addObserver(forName: Onboarding.reopenNotification, object: nil, queue: nil) { _ in posted += 1 }
        defer { center.removeObserver(token); Onboarding.reopenPending = false }
        Onboarding.reopen(hasWindow: true, center: center, newWindow: { requested += 1; return true })
        XCTAssertEqual(posted, 1)
        XCTAssertEqual(requested, 0)
        XCTAssertTrue(Onboarding.reopenPending)  // until the window takes it
    }

    func testReopenNobodyHandlesClearsThePendingFlag() {
        Onboarding.reopen(hasWindow: false, newWindow: { false })
        XCTAssertFalse(Onboarding.reopenPending)
    }

    func testReopenWithNoWindowOpensOneAndWaitsForIt() {
        var requested = 0
        Onboarding.reopen(hasWindow: false, newWindow: { requested += 1; return true })
        XCTAssertEqual(requested, 1)
        XCTAssertTrue(Onboarding.reopenPending)
        var state = OnboardingState()
        state.launch(settings: settings(), existingUser: true, reopenPending: Onboarding.reopenPending)  // the new window's launch
        XCTAssertTrue(state.isOpen)
        Onboarding.reopenPending = false
    }

    @MainActor func testOnlyTheLastWindowHandlesReopen() {
        let a = NSWindow(), b = NSWindow()
        XCTAssertTrue(Onboarding.handlesReopen(host: a, last: a))
        XCTAssertFalse(Onboarding.handlesReopen(host: a, last: b))
        XCTAssertFalse(Onboarding.handlesReopen(host: nil, last: nil))
        XCTAssertFalse(Onboarding.handlesReopen(host: a, last: nil))
    }
    #endif
}
