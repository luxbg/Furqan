import SwiftUI

/// First-run sheet over the page (#75): language, microphone, Begin. Skip leaves at any point; nothing here is required.
struct OnboardingSheet: View {
    let settings: AppSettings
    let close: () -> Void
    @State private var mic: MicAccess
    @AccessibilityFocusState private var titleFocused: Bool

    init(settings: AppSettings, close: @escaping () -> Void, initialMic: MicAccess = .current) {
        self.settings = settings
        self.close = close
        _mic = State(initialValue: initialMic)
    }

    private var language: Binding<AppLanguage> {
        Binding(get: { settings.language ?? AppLanguage.current }, set: { settings.language = $0 })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            Text("Welcome to Furqan").font(.system(size: 22, weight: .semibold)).foregroundStyle(Theme.text)
                .accessibilityAddTraits(.isHeader)
                .accessibilityFocused($titleFocused)
                .padding(.trailing, 64)  // clear of Skip
            VStack(alignment: .leading, spacing: 8) {
                Text("Language").font(.system(size: 11, weight: .medium)).tracking(0.9).textCase(.uppercase).foregroundStyle(Theme.textSecondary)
                    .accessibilityHidden(true)
                KitSegmentedControl(options: [(AppLanguage.english, "English"), (AppLanguage.arabic, "العربية")], selection: language)
                    .fixedSize()
                    .accessibilityLabel(Text("Language"))
            }
            MicRow(mic: $mic)
            HStack {
                Spacer()
                GoldPillButton(label: "Begin", action: close)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(.horizontal, 30).padding(.top, 28).padding(.bottom, 24)
        .frame(width: 520)
        .background(Theme.surface)
        .overlay(alignment: .topTrailing) {
            Button(action: close) {
                Text("Skip").font(.system(size: 13)).foregroundStyle(Theme.textSecondary).padding(.horizontal, 12).frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.cancelAction)
            .padding(.top, 6).padding(.trailing, 12)
        }
        .environment(\.colorScheme, .dark)
        .onAppear { titleFocused = true }
        // Back from System Settings: the status may have changed.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in mic = MicAccess.current }
    }
}

private struct MicRow: View {
    @Binding var mic: MicAccess

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: mic == .denied ? "mic.slash.fill" : "mic.fill")
                .font(.system(size: 16)).foregroundStyle(mic == .denied ? Theme.bad : Theme.icon)
                .frame(width: 38, height: 38).background(Circle().fill(mic == .denied ? Theme.bad.opacity(0.18) : Theme.raised))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(mic == .denied ? "Microphone is off" : "Microphone").font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text)
                Text(mic == .denied ? "Turn it on in System Settings, Privacy & Security, Microphone."
                                    : "Furqan listens through your microphone. Audio stays on this Mac.")
                    .font(.system(size: 13)).foregroundStyle(Theme.textSecondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            switch mic {
            case .notDetermined:
                Button { Task { mic = await MicAccess.request() } } label: {
                    Text("Allow").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.background)
                        .padding(.horizontal, 16).frame(minHeight: 44)
                        .background(Capsule().fill(Theme.gold))
                }
                .buttonStyle(.plain)
            case .authorized:
                Label("Allowed", systemImage: "checkmark").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.good)
            case .denied:
                Button { NSWorkspace.shared.open(MicAccess.settingsURL) } label: {
                    Text("Open System Settings").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.link)
                        .multilineTextAlignment(.trailing).frame(minHeight: 44)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .background(RoundedRectangle(cornerRadius: Theme.cardRadius).fill(mic == .denied ? Theme.bad.opacity(0.08) : Theme.background))
        .overlay(RoundedRectangle(cornerRadius: Theme.cardRadius).strokeBorder(mic == .denied ? Theme.bad.opacity(0.5) : Theme.raised, lineWidth: 1))
        .accessibilityElement(children: .contain)
    }
}

/// One of the two once-only hints, drawn like the bar's own "Tap the eye" pill.
struct HintPill: View {
    let hint: FirstUseHint

    var body: some View {
        Text(hint == .eye ? "Ahead is hidden. Tap the eye to see the whole page." : "Tap a red word to hear it and mark it correct.")
            .font(.system(size: 13)).foregroundStyle(Theme.icon)
            .padding(.horizontal, 14).frame(minHeight: 32)
            .background(Capsule().fill(Theme.surface.opacity(0.96)))
            .overlay(Capsule().strokeBorder(Theme.raised, lineWidth: 1))
            .accessibilityAddTraits(.updatesFrequently)
    }
}
