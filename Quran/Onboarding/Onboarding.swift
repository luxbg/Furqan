#if os(macOS)
import AppKit
#else
import UIKit
#endif
import AVFoundation
import Foundation

/// Microphone permission as the welcome sheet shows it. `restricted` counts as denied: the user cannot change it here either way.
enum MicAccess: Equatable {
    case notDetermined, authorized, denied
    /// Blocked by device policy (MDM): System Settings cannot change it, so the sheet only says so.
    case restricted

    init(_ status: AVAuthorizationStatus) {
        switch status {
        case .authorized: self = .authorized
        case .notDetermined: self = .notDetermined
        case .restricted: self = .restricted
        default: self = .denied
        }
    }

    static var current: MicAccess {
        #if DEBUG
        // QURAN_MIC=denied|authorized|restricted|notDetermined: a fixed state for review screenshots.
        if let forced = ProcessInfo.processInfo.environment["QURAN_MIC"] {
            return ["denied": .denied, "authorized": .authorized, "restricted": .restricted][forced] ?? .notDetermined
        }
        #endif
        #if os(iOS)
        switch AVAudioApplication.shared.recordPermission {   // iOS 17; there is no "restricted" for the mic here
        case .granted: return .authorized
        case .undetermined: return .notDetermined
        default: return .denied
        }
        #else
        return MicAccess(AVCaptureDevice.authorizationStatus(for: .audio))
        #endif
    }

    /// Asks macOS once; later calls just report. Main actor: off it the system dialog may not appear (see MicrophoneCapture).
    @MainActor static func request() async -> MicAccess {
        #if DEBUG
        if ProcessInfo.processInfo.environment["QURAN_MIC"] != nil { return current }
        #endif
        #if os(iOS)
        if current == .notDetermined { _ = await AVAudioApplication.requestRecordPermission() }
        #else
        if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined { _ = await AVCaptureDevice.requestAccess(for: .audio) }
        #endif
        return current
    }

    @MainActor static func openSettings() {
        #if os(macOS)
        NSWorkspace.shared.open(settingsURL)
        #else
        UIApplication.shared.open(settingsURL)
        #endif
    }

    /// Privacy > Microphone in System Settings.
    #if os(macOS)
    static let settingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!
    #else
    static let settingsURL = URL(string: UIApplication.openSettingsURLString)!
    #endif
}

/// What the sheet's microphone row shows. Re-read when the app becomes active again (back from System Settings).
struct MicState: Equatable {
    private(set) var access: MicAccess
    init(_ access: MicAccess = .current) { self.access = access }
    mutating func refresh(_ read: () -> MicAccess = { .current }) { access = read() }
    mutating func set(_ access: MicAccess) { self.access = access }
}

/// Whether the welcome sheet is up. Pure state: leaving it in any way (Begin, Skip, Esc) is final, so it never shows by itself again.
/// Settings (#42) reopens it with `Onboarding.reopen()`.
struct OnboardingState: Equatable {
    private(set) var isOpen = false
    /// The window can appear again (it re-fires onAppear): the first-run decision is made once.
    private var launched = false

    /// First run only for a truly new install: a user who already has settings or history is marked done and never asked.
    /// `override` is the DEBUG launch value: true forces the sheet, false keeps it away. `reopenPending` is a reopen
    /// requested while no window was there to take it.
    mutating func launch(settings: AppSettings, existingUser: @autoclosure () -> Bool, override: Bool? = nil, reopenPending: Bool = false) {
        guard !launched else { return }
        launched = true
        if !settings.onboardingDone, existingUser() { settings.onboardingDone = true }  // the check opens the history file: only for a user not yet marked
        isOpen = reopenPending || (override ?? !settings.onboardingDone)
    }

    mutating func reopen() { isOpen = true }

    /// Begin, Skip and Esc all end here: the flag is set whichever way the sheet was left, so it never shows by itself again.
    mutating func finish(settings: AppSettings) {
        isOpen = false
        settings.onboardingDone = true
    }
}

enum Onboarding {
    /// Posted by Settings' "Show welcome tour" button.
    static let reopenNotification = Notification.Name("FurqanShowWelcome")
    /// Set until a window takes the reopen; a window that appears later (after the last one was closed) takes it then.
    static var reopenPending = false
    /// The last recitation window to be in front: Settings is in front when it posts, so the target cannot be the key window.
    #if os(macOS)
    static weak var lastWindow: NSWindow?

    /// "Show welcome tour". With a window up the notification reaches it; with none (all closed) a new one is requested and takes the
    /// pending reopen when it appears. If nothing handles the request the flag is cleared, so the sheet cannot pop up later
    /// on its own. `hasWindow`, `newWindow` and `center` are seams for tests.
    static func reopen(hasWindow: Bool = lastWindow.map { $0.isVisible || $0.isMiniaturized } ?? false,
                       center: NotificationCenter = .default,
                       newWindow: () -> Bool = { NSApp.sendAction(Selector(("newWindowForTab:")), to: nil, from: nil) }) {
        reopenPending = true
        if hasWindow { center.post(name: reopenNotification, object: nil) } else if !newWindow() { reopenPending = false }
    }

    /// Only the recitation window that was last in front reacts (every ContentView sees the notification).
    static func handlesReopen(host: NSWindow?, last: NSWindow?) -> Bool { host != nil && host === last }
    #else
    static func reopen() { NotificationCenter.default.post(name: reopenNotification, object: nil) }
    #endif

    /// Keys written by earlier builds. Any of them means this is not a new install. Not the two retention keys: creating
    /// `AppSettings` writes their defaults on every install, so they count only when they differ from the defaults.
    static let priorKeys = [
        AppLanguage.key, "digitStyle", "pageLayout", "followCursor", "brightness", "strictness", "mistakeFeedback", "hintAfterPause",
        "hintDelaySeconds", "startPageHidden", "inputDeviceUID", "theme", "appearance", "lightPage", "darkPage", "keepRecordings", "lastReadPage",
    ]

    static func isExistingUser(defaults: UserDefaults = .standard, hasSessions: @autoclosure () -> Bool) -> Bool {
        priorKeys.contains { defaults.object(forKey: $0) != nil }
            || (defaults.object(forKey: "deleteRecordingsAfterDays") as? Int).map({ $0 != 30 }) == true  // default 30 days
            || (defaults.object(forKey: "keepHistoryDays") as? Int).map({ $0 != 0 }) == true            // default forever, stored as 0
            || hasSessions()  // last: it opens the history file
    }

    /// Real sessions, or real recording files. An empty recordings folder says nothing: the launch sweep creates it on every install,
    /// and so the history file.
    static func hasSavedSessions(store: SessionStore?, recordings: URL?) -> Bool {
        if let rows = try? store?.sessions(limit: 1), !rows.isEmpty { return true }
        guard let recordings, let files = try? FileManager.default.contentsOfDirectory(atPath: recordings.path) else { return false }
        return files.contains { !$0.hasPrefix(".") }
    }

    static func hasSavedSessions() -> Bool {
        hasSavedSessions(store: try? SessionStore(), recordings: (try? RecordingStore.existingFolder()) ?? nil)
    }

    /// QURAN_ONBOARDING=show|off (DEBUG): force the sheet for review screenshots, or keep it away from other screenshots.
    static var launchOverride: Bool? {
        #if DEBUG
        switch ProcessInfo.processInfo.environment["QURAN_ONBOARDING"] {
        case "show": return true
        case "off": return false
        default: return nil
        }
        #else
        return nil
        #endif
    }
}

/// The two once-only pills that replace a tour. A hint counts as seen once it has stayed up for `dwell`, or the user did what it says.
/// One that was replaced before then, or cut short by the end of the session, is offered again.
enum FirstUseHint: Equatable { case eye, redWord }

struct FirstUseHints: Equatable {
    static let dwell: Duration = .seconds(2)
    static let lifetime: Duration = .seconds(8)

    private(set) var seenEye: Bool
    private(set) var seenRedWord: Bool
    private(set) var active: FirstUseHint?

    init(seenEye: Bool = false, seenRedWord: Bool = false) {
        self.seenEye = seenEye
        self.seenRedWord = seenRedWord
    }

    init(settings: AppSettings) { self.init(seenEye: settings.seenEyeHint, seenRedWord: settings.seenRedWordHint) }

    func save(to settings: AppSettings) {
        if settings.seenEyeHint != seenEye { settings.seenEyeHint = seenEye }
        if settings.seenRedWordHint != seenRedWord { settings.seenRedWordHint = seenRedWord }
    }

    /// The hint that fits now: a red word outranks the eye, it is what just happened.
    private func wanted(isRecording: Bool, showsWholePage: Bool, mistakes: Int) -> FirstUseHint? {
        guard isRecording else { return nil }
        if mistakes > 0, !seenRedWord { return .redWord }
        if !showsWholePage, !seenEye { return .eye }
        return nil
    }

    mutating func refresh(isRecording: Bool, showsWholePage: Bool, mistakes: Int) {
        active = wanted(isRecording: isRecording, showsWholePage: showsWholePage, mistakes: mistakes)
    }

    /// The active hint has been up long enough to count.
    mutating func dwelled() { if let active { markSeen(active) } }

    /// Its time is up: counted, and gone. Call `refresh` after, so another waiting hint can show.
    mutating func expire() {
        dwelled()
        active = nil
    }

    /// The user did what the hint says (tapped the eye, tapped a red word).
    mutating func acted(_ hint: FirstUseHint) {
        markSeen(hint)
        if active == hint { active = nil }
    }

    private mutating func markSeen(_ hint: FirstUseHint) {
        switch hint {
        case .eye: seenEye = true
        case .redWord: seenRedWord = true
        }
    }
}
