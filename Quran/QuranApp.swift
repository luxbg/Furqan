import SwiftUI

struct QuranApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate

    static let mainWindowID = "main"

    var body: some Scene {
        WindowGroup(id: Self.mainWindowID) {
            Group {
                #if DEBUG
                if UserDefaults.standard.bool(forKey: "kitGallery") || ProcessInfo.processInfo.environment["QURAN_KIT"] != nil {
                    KitGallery()
                } else {
                    ContentView()
                        .reviewContentSize()
                }
                #else
                ContentView()
                    .frame(minWidth: 420, idealWidth: 1512, minHeight: 760, idealHeight: 912)
                #endif
            }
            .appLanguage()
            #if DEBUG
            .reviewWindowPlacement()
            #endif
        }
        // No title bar (owner's call): only the traffic lights. The page colour runs to the top edge; the pages stay below them,
        // and that strip still drags the window. The window keeps its title for VoiceOver and the Window menu.
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)

        Settings {
            SettingsView().appLanguage()
        }
    }
}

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
