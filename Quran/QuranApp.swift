import SwiftUI

struct QuranApp: App {
    #if os(macOS)
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    #endif

    static let mainWindowID = "main"

    #if os(iOS)
    init() { CoreMLEncoder.warmUp() }
    #endif

    var body: some Scene {
        WindowGroup(id: Self.mainWindowID) {
            Group {
                #if os(macOS) && DEBUG
                if UserDefaults.standard.bool(forKey: "kitGallery") || ProcessInfo.processInfo.environment["QURAN_KIT"] != nil {
                    KitGallery()
                } else {
                    ContentView()
                        .reviewContentSize()
                }
                #elseif os(macOS)
                ContentView()
                    .frame(minWidth: 420, idealWidth: 1512, minHeight: 760, idealHeight: 912)
                #else
                ContentView()
                #endif
            }
            .appLanguage()
            #if os(macOS) && DEBUG
            .reviewWindowPlacement()
            #endif
        }
        // No title bar (owner's call): only the traffic lights. The page colour runs to the top edge; the pages stay below them,
        // and that strip still drags the window. The window keeps its title for VoiceOver and the Window menu.
        #if os(macOS)
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
        .commands { RecitationCommands() }
        #endif

        #if os(macOS)
        Settings {
            SettingsView().appLanguage()
        }
        #endif
    }
}

private struct RecitationCommands: Commands {
    @FocusedValue(\.recitationMenu) private var menu
    @AppStorage(AppLanguage.key) private var storedLanguage = AppLanguage.systemRawValue

    var body: some Commands {
        let bundle = AppLanguage.resolve(storedLanguage).bundle
        CommandMenu(String(localized: "Recitation", bundle: bundle)) {
            Button(menu?.isRecording == true ? String(localized: "Done", bundle: bundle) : String(localized: "Start Reciting", bundle: bundle)) {
                menu?.toggle?()
            }
            .disabled(menu?.toggle == nil)

            Button(String(localized: "History", bundle: bundle)) { menu?.history?() }
                .keyboardShortcut("y", modifiers: .command)
                .disabled(menu?.history == nil)

            Button(menu?.pagesShown == true ? String(localized: "Hide Pages", bundle: bundle) : String(localized: "Show Pages", bundle: bundle)) {
                menu?.pages?()
            }
            .keyboardShortcut("j", modifiers: .command)
            .disabled(menu?.pages == nil)
        }
    }
}

typealias RecitationMenu = (isRecording: Bool, toggle: (() -> Void)?, history: (() -> Void)?, pagesShown: Bool, pages: (() -> Void)?)

private enum RecitationMenuKey: FocusedValueKey {
    typealias Value = RecitationMenu
}

extension FocusedValues {
    var recitationMenu: RecitationMenu? {
        get { self[RecitationMenuKey.self] }
        set { self[RecitationMenuKey.self] = newValue }
    }
}

#if os(macOS)
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        AppSettings.shared.appearance.apply()  // before the first window draws
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // The Dock's icon comes from LaunchServices' cache, which loses it for a rebuilt or moved bundle (stale or
        // duplicate Quran.app copies); setting it from the asset catalog keeps it showing while the app runs.
        if let icon = NSImage(named: "AppIcon") { NSApp.applicationIconImage = icon }
        RecordingStore.sweepInBackground()
    }

    func applicationWillTerminate(_ notification: Notification) {
        // Cmd+Q ends in exit(), which runs ggml's static Metal teardown: it aborts if a whisper context is still alive.
        RecitationSession.shutdown()
    }
}
#endif
