import SwiftUI

/// First-run sheet over the page (#75): language, microphone, Begin. Skip leaves at any point; nothing here is required.
struct OnboardingSheet: View {
    let settings: AppSettings
    let begin: () -> Void
    let skip: () -> Void
    /// Off in tests: the app becoming active would read the real microphone permission.
    private let refreshesOnActivate: Bool
    @State private var mic: MicState
    @Environment(\.layoutDirection) private var layoutDirection

    init(settings: AppSettings, begin: @escaping () -> Void, skip: @escaping () -> Void, initialMic: MicAccess = .current,
         refreshesOnActivate: Bool = true) {
        self.refreshesOnActivate = refreshesOnActivate
        self.settings = settings
        self.begin = begin
        self.skip = skip
        _mic = State(initialValue: MicState(initialMic))
    }

    /// One key for the visible title and the VoiceOver announcement.
    private static let title = "Welcome to Furqan"

    private var language: Binding<AppLanguage> {
        Binding(get: { settings.language ?? AppLanguage.current }, set: { settings.language = $0 })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            Text(LocalizedStringKey(Self.title)).font(.system(size: 22, weight: .semibold)).foregroundStyle(Theme.text)
                .accessibilityAddTraits(.isHeader)
                .padding(.trailing, 64)  // clear of Skip
            VStack(alignment: .leading, spacing: 8) {
                Text("Language").font(.system(size: 11, weight: .medium)).tracking(layoutDirection == .rightToLeft ? 0 : 0.9).textCase(.uppercase).foregroundStyle(Theme.textSecondary)
                    .accessibilityHidden(true)
                KitSegmentedControl(options: [(AppLanguage.english, "English"), (AppLanguage.arabic, "العربية")], selection: language)
                    .fixedSize()
                    .accessibilityLabel(Text("Language"))
            }
            MicRow(mic: $mic)
            HStack {
                Spacer()
                GoldPillButton(label: "Begin", action: begin)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(.horizontal, 30).padding(.top, 28).padding(.bottom, 24)
        .frame(width: PhoneLayout.isPhone ? nil : 520)
        .background(Theme.surface)
        .overlay(alignment: .topTrailing) {
            Button(action: skip) {
                Text("Skip").font(.system(size: 13)).foregroundStyle(Theme.textSecondary).padding(.horizontal, 12).frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.cancelAction)
            .padding(.top, 6).padding(.trailing, 12)
        }
        // VoiceOver hears the title once, as an announcement. Focus is not used: setting it before the accessibility tree has the title is
        // dropped, and doing both would read the title twice. Not checked with VoiceOver (it cannot be driven headless).
        .task {
            let l = AppLanguage.current
            AccessibilityNotification.Announcement(String(localized: String.LocalizationValue(Self.title), bundle: l.bundle, locale: l.locale)).post()
        }
        // Back from System Settings: the status may have changed.
        #if os(macOS)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in if refreshesOnActivate { mic.refresh() } }
        #else
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in if refreshesOnActivate { mic.refresh() } }
        #endif
    }
}

private struct MicRow: View {
    @Binding var mic: MicState

    private var blocked: Bool { mic.access == .denied || mic.access == .restricted }
    private var title: LocalizedStringKey {
        switch mic.access {
        case .denied: "Microphone is off"
        case .restricted: "Microphone is not available"
        default: "Microphone"
        }
    }
    private var detail: LocalizedStringKey {
        switch mic.access {
        case .denied: "Turn it on in System Settings, Privacy & Security, Microphone."
        case .restricted: "A device policy blocks the microphone on this Mac."
        default: "Furqan listens through your microphone. Audio stays on this Mac."
        }
    }

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: blocked ? "mic.slash.fill" : "mic.fill")
                .font(.system(size: 16)).foregroundStyle(blocked ? Theme.bad : Theme.icon)
                .frame(width: 38, height: 38).background(Circle().fill(blocked ? Theme.bad.opacity(0.18) : Theme.raised))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text)
                Text(detail).font(.system(size: 13)).foregroundStyle(Theme.textSecondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            switch mic.access {
            case .notDetermined:
                Button { Task { mic.set(await MicAccess.request()) } } label: {
                    Text("Allow").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.onGold)
                        .padding(.horizontal, 16).frame(minHeight: 44)
                        .background(Capsule().fill(Theme.gold))
                }
                .buttonStyle(.plain)
            case .authorized:
                Label("Allowed", systemImage: "checkmark").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.good)
            case .denied:
                Button { MicAccess.openSettings() } label: {
                    Text("Open System Settings").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.link)
                        .multilineTextAlignment(.trailing).frame(minHeight: 44)
                }
                .buttonStyle(.plain)
            case .restricted:
                EmptyView()  // System Settings cannot lift a device policy
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .background(RoundedRectangle(cornerRadius: Theme.cardRadius).fill(blocked ? Theme.bad.opacity(0.08) : Theme.background))
        .overlay(RoundedRectangle(cornerRadius: Theme.cardRadius).strokeBorder(blocked ? Theme.bad.opacity(0.5) : Theme.raised, lineWidth: 1))
        .accessibilityElement(children: .contain)
    }
}

extension FirstUseHint {
    var text: LocalizedStringKey {
        self == .eye ? "Ahead is hidden. Tap the eye to see the whole page." : "Tap a red word to hear it and mark it correct."
    }

    /// The same words for VoiceOver, in the app language (not the system's).
    var spoken: String {
        let l = AppLanguage.current
        return self == .eye ? String(localized: "Ahead is hidden. Tap the eye to see the whole page.", bundle: l.bundle, locale: l.locale)
                            : String(localized: "Tap a red word to hear it and mark it correct.", bundle: l.bundle, locale: l.locale)
    }
}

/// One of the two once-only hints, drawn like the bar's own "Tap the eye" pill. VoiceOver hears it as an announcement (ContentView).
struct HintPill: View {
    let hint: FirstUseHint

    var body: some View {
        Text(hint.text)
            .font(.system(size: 13)).foregroundStyle(Theme.icon)
            .padding(.horizontal, 14).frame(minHeight: 32)
            .background(Capsule().fill(Theme.surface.opacity(0.96)))
            .overlay(Capsule().strokeBorder(Theme.raised, lineWidth: 1))
            .accessibilityHidden(true)
    }
}
