import SwiftUI

@main
struct QuranApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
                .frame(minWidth: 420, idealWidth: 1512, minHeight: 760, idealHeight: 912)
        }
        .windowResizability(.contentSize)
    }
}
