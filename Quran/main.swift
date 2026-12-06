import SwiftUI

#if os(macOS)
/// The test host: a SwiftUI lifecycle, default (regular) activation policy: the tests read SwiftUI's accessibility tree, which an accessory app does not build, with no window scene, so no window.
private struct HeadlessHost: App {
    var body: some Scene { Settings { EmptyView() } }
}

// Hosted unit tests launch this binary: no window, no app delegate (launch sweep, audio), so a test run is invisible.
if RecordingStore.underTest {
    HeadlessHost.main()
} else {
    QuranApp.main()
}
#else
QuranApp.main()
#endif
