import SwiftUI

/// Audio and model (#49, variant B): the microphone as a pop-up, a large level meter with a verdict, and the speech model's size.
/// The choice writes to `AppSettings` and applies from the next recitation.
struct AudioPane: View {
    var settings = AppSettings.shared
    @State var meter = MicMeter()
    var modelBytes: Int? = CausalWhisperModel.bundledSize
    /// False only for review pictures: their window is never shown, so the meter would close at once.
    var live = true
    #if os(macOS)
    @State private var window: NSWindow?
    #endif
    @Environment(\.locale) private var locale
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if !PhoneLayout.isPhone {  // a phone has one microphone: no picker, no device notes
            KitCard { KitRow(title: "Microphone") { picker } }
            VStack(alignment: .leading, spacing: 8) {
                if let uid = settings.inputDeviceUID, !meter.devices.all.contains(where: { $0.uid == uid }), let fallback = meter.devices.systemDefault {
                    note("\(chosenName) is not connected. Using \(fallback.name) until it is back.")
                }
                note("A change applies from your next recitation.")
            }
            }
            KitCard { meterCard.frame(maxWidth: .infinity).padding(20) }
            KitCard {
                KitRow(title: "Speech model") {
                    Group {
                        if let modelBytes { Text(verbatim: Int64(modelBytes).formatted(.byteCount(style: .file).locale(locale))) } else { Text("Not found") }
                    }
                    .font(.system(size: 13)).foregroundStyle(Theme.textSecondary)
                }
                .accessibilityElement(children: .combine)
            }
        }
        #if os(macOS)
        .background(WindowReader { window = $0 })
        #endif
        .onChange(of: meter.level.verdict) { _, verdict in
            if verdict != .listening { AccessibilityNotification.Announcement(Self.title(verdict, language: language)).post() }
        }
        .task {
            guard live else { return }
            defer { meter.stop() }
            while !Task.isCancelled {
                // A closed Settings window keeps its views, so visibility is asked each time: no hidden open mic.
                #if os(macOS)
                let visible = window.map { $0.isVisible && !$0.isMiniaturized && $0.occlusionState.contains(.visible) } ?? false
                #else
                let visible = true
                #endif
                await meter.tick(visible: visible)
                try? await Task.sleep(for: .milliseconds(visible ? 100 : 500))
            }
        }
    }

    private var chosenName: String { settings.inputDeviceName ?? String(localized: "The chosen microphone", bundle: AppLanguage.current.bundle) }

    private var picker: some View {
        Picker("Microphone", selection: Binding(get: { settings.inputDeviceUID }, set: { uid in
            settings.inputDeviceName = meter.devices.all.first { $0.uid == uid }?.name ?? (uid == nil ? nil : settings.inputDeviceName)
            settings.inputDeviceUID = uid
        })) {
            Text("Same as my Mac").tag(String?.none)
            ForEach(meter.devices.all, id: \.uid) { Text(verbatim: $0.name).tag(String?.some($0.uid)) }
            if let uid = settings.inputDeviceUID, !meter.devices.all.contains(where: { $0.uid == uid }) {
                Text("\(chosenName) (not connected)").tag(String?.some(uid))
            }
        }
        .labelsHidden()
        .frame(maxWidth: 280, alignment: .trailing)
    }

    @ViewBuilder private var meterCard: some View {
        switch meter.access {
        case .authorized where meter.reciting: message("Paused while you recite")
        case .authorized where meter.devices.effective(settings.inputDeviceUID) == nil: message("No microphone found")
        case .authorized where meter.failed: message("Furqan can’t open this microphone. Pick another one.")
        case .authorized:
            VStack(spacing: 12) {
                LevelBars(fraction: meter.level.fraction)
                Text(verbatim: Self.title(meter.level.verdict, language: language)).font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.text)
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                note("Say a few words. Listening now, nothing is saved.")
            }
        case .notDetermined:
            VStack(spacing: 12) {
                message("Furqan has not asked for the microphone yet.")
                Button("Allow microphone") { Task { _ = await MicAccess.request() } }.buttonStyle(.bordered).controlSize(.large)
            }
        case .denied:
            VStack(spacing: 12) {
                message("Furqan can’t use the microphone")
                Button(PhoneLayout.isPhone ? "Open Settings" : "Open System Settings") { openURL(MicAccess.settingsURL) }.buttonStyle(.bordered).controlSize(.large)
            }
        case .restricted: message(PhoneLayout.isPhone ? "A device policy blocks the microphone on this iPhone." : "A device policy blocks the microphone on this Mac.")
        }
    }

    private var language: AppLanguage { locale.language.languageCode?.identifier == "ar" ? .arabic : .english }

    /// The verdict in words: shown, and announced to VoiceOver when it changes.
    static func title(_ v: MicVerdict, language: AppLanguage) -> String {
        let key: String.LocalizationValue = switch v {
        case .listening: "Listening…"
        case .good: "Good level"
        case .tooQuiet: "Too quiet. Move closer or raise the input volume."
        case .tooLoud: "Too loud. Move back a little."
        case .noSignal: "No signal. Check that this is the right microphone."
        }
        return String(localized: key, bundle: language.bundle, locale: language.locale)
    }

    private func message(_ text: LocalizedStringKey) -> some View {
        Text(text).font(.system(size: 14)).foregroundStyle(Theme.text).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
    }

    private func note(_ text: LocalizedStringKey) -> some View {
        Text(text).font(.system(size: 12)).foregroundStyle(Theme.textSecondary).fixedSize(horizontal: false, vertical: true)
    }
}

/// Twenty bars filling from the leading edge (the right in Arabic). VoiceOver reads the verdict under it instead.
private struct LevelBars: View {
    let fraction: Double
    private static let count = 20

    var body: some View {
        HStack(spacing: 3) {
            ForEach(0..<Self.count, id: \.self) { i in
                RoundedRectangle(cornerRadius: 2).fill(Double(i) < fraction * Double(Self.count) ? Theme.good : Theme.line)
                    .frame(width: 16, height: 40)
            }
        }
        .accessibilityHidden(true)
    }
}
