import AVFoundation
import Foundation

/// Microphone permission as the welcome sheet shows it. `restricted` counts as denied: the user cannot change it here either way.
enum MicAccess: Equatable {
    case notDetermined, authorized, denied

    init(_ status: AVAuthorizationStatus) {
        switch status {
        case .authorized: self = .authorized
        case .notDetermined: self = .notDetermined
        default: self = .denied
        }
    }

    static var current: MicAccess {
        #if DEBUG
        // QURAN_MIC=denied|authorized|notDetermined: a fixed state for review screenshots and tests of the sheet.
        if let forced = ProcessInfo.processInfo.environment["QURAN_MIC"] {
            return forced == "denied" ? .denied : (forced == "authorized" ? .authorized : .notDetermined)
        }
        #endif
        return MicAccess(AVCaptureDevice.authorizationStatus(for: .audio))
    }

    /// Asks macOS once; later calls just report. Main actor: off it the system dialog may not appear (see MicrophoneCapture).
    @MainActor static func request() async -> MicAccess {
        #if DEBUG
        if ProcessInfo.processInfo.environment["QURAN_MIC"] != nil { return current }
        #endif
        if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined { _ = await AVCaptureDevice.requestAccess(for: .audio) }
        return current
    }

    /// Privacy > Microphone in System Settings.
    static let settingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!
}

/// Whether the welcome sheet is up. Pure state: leaving it in any way (Begin, Skip, Esc) is final, so it never shows by itself again.
/// Settings (#42) reopens it with `Onboarding.reopen()`.
struct OnboardingState: Equatable {
    private(set) var isOpen = false

    /// `done` is the stored first-run flag; `forced` is the DEBUG launch override.
    mutating func launch(done: Bool, forced: Bool = false) { isOpen = forced || !done }
    mutating func reopen() { isOpen = true }
    mutating func close() { isOpen = false }
}

enum Onboarding {
    /// Posted by Settings' "Show again" row.
    static let reopenNotification = Notification.Name("FurqanShowWelcome")
    static func reopen() { NotificationCenter.default.post(name: reopenNotification, object: nil) }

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

/// The two once-only pills that replace a tour. Each shows at the moment it matters and never again once acted on or shown.
enum FirstUseHint: Equatable { case eye, redWord }

struct FirstUseHints: Equatable {
    var seenEye = false
    var seenRedWord = false

    /// A red word outranks the eye: it is what just happened.
    func current(isRecording: Bool, showsWholePage: Bool, mistakes: Int) -> FirstUseHint? {
        guard isRecording else { return nil }
        if mistakes > 0, !seenRedWord { return .redWord }
        if !showsWholePage, !seenEye { return .eye }
        return nil
    }

    mutating func markSeen(_ hint: FirstUseHint) {
        switch hint {
        case .eye: seenEye = true
        case .redWord: seenRedWord = true
        }
    }
}
