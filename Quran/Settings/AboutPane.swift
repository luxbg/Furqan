import SwiftUI

/// About (#50, variant B): centred like a Mac About box, with the welcome tour and a credits sheet.
struct AboutPane: View {
    @Environment(\.openWindow) private var openWindow
    @State private var showCredits = false

    var body: some View {
        VStack(spacing: 14) {
            #if os(macOS)
            Image(nsImage: NSImage(named: "AppIcon") ?? NSApp.applicationIconImage).resizable().frame(width: 128, height: 128).accessibilityHidden(true)
            #else
            Image(uiImage: PlatformImage(named: "AppIcon") ?? PlatformImage()).resizable().frame(width: 128, height: 128).accessibilityHidden(true)
            #endif
            Text("Furqan").font(.system(size: 22, weight: .semibold)).foregroundStyle(Theme.text)
            Text("Version \(Self.version)").font(.system(size: 12)).foregroundStyle(Theme.textSecondary).textSelection(.enabled)
            Text(onThisDevice("Recitation is checked on this Mac. Audio is never uploaded.", "Recitation is checked on this iPhone. Audio is never uploaded."))
                .font(.system(size: 13)).foregroundStyle(Theme.text).multilineTextAlignment(.center).frame(maxWidth: 340)
            HStack(spacing: 10) {
                #if os(macOS)
                Button("Show welcome tour") { Onboarding.reopen(newWindow: { openWindow(id: QuranApp.mainWindowID); return true }) }
                #else
                Button("Show welcome tour") { Onboarding.reopen() }
                #endif
                Button("Credits…") { showCredits = true }
            }
            .buttonStyle(.bordered).controlSize(.large)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 8)
        .sheet(isPresented: $showCredits) { CreditsSheet { showCredits = false }.appLanguage() }
    }

    /// "1.0 (1)": marketing version and build.
    static var version: String {
        func info(_ k: String) -> String { Bundle.main.object(forInfoDictionaryKey: k) as? String ?? "" }
        return "\(info("CFBundleShortVersionString")) (\(info("CFBundleVersion")))"
    }
}

/// Whose work Furqan is built on. The mushaf page artwork gets its entry once its source is confirmed.
struct CreditsSheet: View {
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Credits").font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.text).accessibilityAddTraits(.isHeader)
            KitCard {
                VStack(spacing: 0) {
                    row("Speech model", "Based on OpenAI Whisper large-v3 turbo and naazimsnh02’s Quran fine-tune, trained on Tarteel’s everyayah data")
                    KitDivider()
                    row("whisper.cpp", "ggml authors · MIT licence")
                    KitDivider()
                    row("Uthmanic Hafs font", "King Fahd Glorious Quran Printing Complex")
                    KitDivider()
                    row("Surah and juz information", "Quranic Universal Library (Tarteel)")
                    KitDivider()
                    // Tanzil's terms: name the project and link to it.
                    VStack(alignment: .leading, spacing: 0) {
                        row("Quran text used for checking", "Tanzil Project · CC BY 3.0")
                        Link(destination: URL(string: "https://tanzil.net")!) { Text(verbatim: "tanzil.net") }
                            .font(.system(size: 12)).foregroundStyle(Theme.link).padding(.horizontal, 18).padding(.bottom, 10)
                    }
                }
            }
            HStack {
                Spacer()
                Button("Done", action: close).keyboardShortcut(.defaultAction).controlSize(.large)
            }
        }
        .padding(20)
        .frame(width: PhoneLayout.isPhone ? nil : 440)
        .background(Theme.background)
        // Esc closes too; Done keeps Return. `onExitCommand` needs focus, which the sheet may not have.
        .background { Button("Done", action: close).keyboardShortcut(.cancelAction).opacity(0).accessibilityHidden(true) }
    }

    private func row(_ title: LocalizedStringKey, _ detail: LocalizedStringKey) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.system(size: 14)).foregroundStyle(Theme.text)
            Text(detail).font(.system(size: 12)).foregroundStyle(Theme.textSecondary).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 18).padding(.vertical, 10)
        .accessibilityElement(children: .combine)
    }
}
