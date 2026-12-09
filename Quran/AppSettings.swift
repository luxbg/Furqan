import Foundation
import Observation

enum DigitStyle: String, CaseIterable { case western, arabicIndic }
enum MistakeFeedback: String, CaseIterable { case redKeepGoing, redAndPause, none }
enum PageLayout: String, CaseIterable {
    case auto, onePage, facing

    /// Automatic is one page below `autoBelow` points (a narrow window), two above; the other two do not look at the width.
    func usesSinglePage(width: CGFloat, autoBelow: CGFloat) -> Bool {
        switch self {
        case .auto: width < autoBelow
        case .onePage: true
        case .facing: false
        }
    }
}

/// Every setting in the Settings window. Each property reads its default if the key is unset and writes through on change.
/// The eye in the bar only shows or hides the page (`startPageHidden` sets its start state); it never changes scoring.
@Observable
final class AppSettings {
    static let shared = AppSettings()

    @ObservationIgnored private let defaults: UserDefaults

    // General
    /// nil = follow the system. Same key and raw values as `AppLanguage.current`, so the setting and the app language cannot disagree.
    var language: AppLanguage? { didSet { defaults.set(language?.rawValue ?? AppLanguage.systemRawValue, forKey: AppLanguage.key) } }
    var digitStyle: DigitStyle { didSet { defaults.set(digitStyle.rawValue, forKey: "digitStyle") } }
    // Reading
    var pageLayout: PageLayout { didSet { defaults.set(pageLayout.rawValue, forKey: "pageLayout") } }
    var followCursor: Bool { didSet { defaults.set(followCursor, forKey: "followCursor") } }
    var brightness: Double { didSet { let c = min(1, max(0, brightness)); if c != brightness { brightness = c; return }; defaults.set(c, forKey: "brightness") } }
    // Recitation
    var strictness: StrictnessLevel { didSet { defaults.set(strictness.rawValue, forKey: "strictness") } }
    var mistakeFeedback: MistakeFeedback { didSet { defaults.set(mistakeFeedback.rawValue, forKey: "mistakeFeedback") } }
    var hintAfterPause: Bool { didSet { defaults.set(hintAfterPause, forKey: "hintAfterPause") } }
    var hintDelaySeconds: Double { didSet { let c = min(10, max(1, hintDelaySeconds)); if c != hintDelaySeconds { hintDelaySeconds = c; return }; defaults.set(c, forKey: "hintDelaySeconds") } }
    var startPageHidden: Bool { didSet { defaults.set(startPageHidden, forKey: "startPageHidden") } }
    // Mistake alert: all off until the user switches it on. Read at each mistake, so a change applies at once.
    var mistakeSoundOn: Bool { didSet { defaults.set(mistakeSoundOn, forKey: "mistakeSoundOn") } }
    var mistakeSound: MistakeSound { didSet { defaults.set(mistakeSound.rawValue, forKey: "mistakeSound") } }
    var mistakeVolume: Double { didSet { let c = Self.volume(mistakeVolume); if c != mistakeVolume { mistakeVolume = c; return }; defaults.set(c, forKey: "mistakeVolume") } }
    var mistakeVibrate: Bool { didSet { defaults.set(mistakeVibrate, forKey: "mistakeVibrate") } }
    var mistakeHeadphonesOnly: Bool { didSet { defaults.set(mistakeHeadphonesOnly, forKey: "mistakeHeadphonesOnly") } }
    // Audio and model
    var inputDeviceUID: String? { didSet { defaults.set(inputDeviceUID, forKey: "inputDeviceUID") } }  // nil = system default
    var inputDeviceName: String? { didSet { defaults.set(inputDeviceName, forKey: "inputDeviceName") } }  // to name it while unplugged
    // Appearance
    var appearance: AppearanceMode { didSet { defaults.set(appearance.rawValue, forKey: "appearance") } }
    var lightPage: PageShade { didSet { defaults.set(lightPage.rawValue, forKey: "lightPage") } }
    var darkPage: PageShade { didSet { defaults.set(darkPage.rawValue, forKey: "darkPage") } }
    /// The page colour for the mode on screen.
    func pageShade(dark: Bool) -> PageShade { dark ? darkPage : lightPage }
    // First run
    var onboardingDone: Bool { didSet { defaults.set(onboardingDone, forKey: "onboardingDone") } }
    var seenEyeHint: Bool { didSet { defaults.set(seenEyeHint, forKey: "seenEyeHint") } }
    var seenRedWordHint: Bool { didSet { defaults.set(seenRedWordHint, forKey: "seenRedWordHint") } }
    // History and data
    var keepRecordings: Bool { didSet { defaults.set(keepRecordings, forKey: "keepRecordings") } }
    var deleteRecordingsAfterDays: Int? { didSet { let c = Self.cap(deleteRecordingsAfterDays); if c != deleteRecordingsAfterDays { deleteRecordingsAfterDays = c; return }; Self.set(c, "deleteRecordingsAfterDays", defaults) } }  // nil = never
    var keepHistoryDays: Int? { didSet { let c = Self.cap(keepHistoryDays); if c != keepHistoryDays { keepHistoryDays = c; return }; Self.set(c, "keepHistoryDays", defaults) } }  // nil = forever

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        func e<T: RawRepresentable>(_ k: String, _ d: T) -> T where T.RawValue == String {
            defaults.string(forKey: k).flatMap(T.init(rawValue:)) ?? d
        }
        func b(_ k: String, _ d: Bool) -> Bool { defaults.object(forKey: k) as? Bool ?? d }
        func n(_ k: String, _ d: Double) -> Double { defaults.object(forKey: k) as? Double ?? d }
        func days(_ k: String, _ d: Int?) -> Int? {
            guard defaults.object(forKey: k) != nil else { return d }
            let v = defaults.integer(forKey: k)
            return v > 0 ? min(v, Self.maxDays) : nil
        }
        // Anything else (incl. the legacy "english"/"arabic") falls back to system.
        language = defaults.string(forKey: AppLanguage.key).flatMap(AppLanguage.init(rawValue:))
        digitStyle = e("digitStyle", .western)
        pageLayout = e("pageLayout", .auto)
        followCursor = b("followCursor", true)
        brightness = min(1, max(0, n("brightness", 1)))
        strictness = e("strictness", .strict)
        mistakeFeedback = e("mistakeFeedback", .redKeepGoing)
        hintAfterPause = b("hintAfterPause", true)
        hintDelaySeconds = min(10, max(1, n("hintDelaySeconds", 3)))
        startPageHidden = b("startPageHidden", true)
        mistakeSoundOn = b("mistakeSoundOn", false)
        mistakeSound = e("mistakeSound", .bamboo)
        mistakeVolume = Self.volume(n("mistakeVolume", 0.8))
        mistakeVibrate = b("mistakeVibrate", false)
        mistakeHeadphonesOnly = b("mistakeHeadphonesOnly", false)
        inputDeviceUID = defaults.string(forKey: "inputDeviceUID")
        inputDeviceName = defaults.string(forKey: "inputDeviceName")
        appearance = e("appearance", .dark)
        let light: PageShade = e("lightPage", .ivory), dark: PageShade = e("darkPage", .original)
        lightPage = light.isLight ? light : .ivory
        darkPage = dark.isLight ? .original : dark
        onboardingDone = b("onboardingDone", false)
        seenEyeHint = b("seenEyeHint", false)
        seenRedWordHint = b("seenRedWordHint", false)
        keepRecordings = b("keepRecordings", true)
        deleteRecordingsAfterDays = days("deleteRecordingsAfterDays", 30)
        keepHistoryDays = days("keepHistoryDays", nil)
    }

    /// Silence is what the switch is for, so the slider stops above it.
    static let volumeRange = 0.2...1.0
    private static func volume(_ v: Double) -> Double { min(volumeRange.upperBound, max(volumeRange.lowerBound, v)) }
    private static let maxDays = 3650
    private static func cap(_ v: Int?) -> Int? { v.flatMap { $0 > 0 ? min($0, maxDays) : nil } }

    /// nil is stored as 0 so "never" survives a relaunch instead of falling back to the default.
    private static func set(_ v: Int?, _ k: String, _ d: UserDefaults) { d.set(v ?? 0, forKey: k) }
}
