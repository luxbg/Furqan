#if os(macOS)
import AppKit
#endif
import Observation
import SwiftUI

/// One recitation has the microphone at a time (#45): a reading window's, or the Settings test's.
@Observable final class MicUse {
    static let shared = MicUse()
    private struct Bar { weak var state: RecitationBarState? }
    /// Every reading window's bar: any of them may be the one recording.
    private var readers: [Bar] = []
    /// Test sessions not yet over. One left by Back or a closed window still counts until it has let go of the mic and the models.
    fileprivate(set) var testSessions = 0

    func register(_ bar: RecitationBarState) {
        readers.removeAll { $0.state == nil || $0.state === bar }
        readers.append(Bar(state: bar))
    }
    var readingBusy: Bool { readers.contains { $0.state.map { $0.isRecording || $0.isPreparing } ?? false } }
    var testBusy: Bool { testSessions > 0 }
    /// True while the test has the microphone: nothing may play into it. The reading window then says why (#167).
    func refusePlayback(in bar: RecitationBarState?) -> Bool {
        guard testBusy else { return false }
        bar?.failToStart(.testRunning)
        return true
    }
}

/// "Try it on a verse" (#45): a read of Al-Fatiha with the current settings, through the same session, tracker and page as the reading
/// window. Nothing is recorded or saved.
@Observable final class TryVerse {
    enum Phase: Equatable { case starting, listening, finishing, result, failed(StartFailure) }

    /// A new one for every read, so a session still flushing cannot draw over the next.
    private(set) var bar = RecitationBarState()
    private var session: RecitationSession?
    private var stopped = false
    private var finished = false
    @ObservationIgnored private var reads = 0
    @ObservationIgnored private let mic: MicUse
    @ObservationIgnored private let makeSession: (RecitationBarState) -> RecitationSession

    init(mic: MicUse = .shared, makeSession: @escaping (RecitationBarState) -> RecitationSession = { RecitationSession(barState: $0, recordingFolder: { nil }) }) {
        self.mic = mic
        self.makeSession = makeSession
    }

    var phase: Phase {
        if let failure = bar.startFailure { return .failed(failure) }
        if finished { return .result }
        if stopped { return .finishing }
        return bar.isRecording ? .listening : .starting
    }

    /// What the read came to; nil when nothing was recited. Hinted words are listed apart from the other mistakes.
    var score: (percent: Int, mistakes: Int, hints: Int)? {
        guard let stats = bar.stats, let t = bar.tracking else { return nil }
        let hints = t.committed.mistakeWords.filter { t.status(of: $0) == .hinted }.count
        return (stats.percent, stats.mistakes - hints, hints)
    }

    /// false: a reading window or an earlier test still has the microphone, nothing started.
    @discardableResult func start() -> Bool {
        guard !mic.readingBusy, !mic.testBusy else { return false }
        cancel()
        reads += 1
        let read = reads
        bar = RecitationBarState()
        stopped = false
        finished = false
        bar.beginPreparing()
        let s = makeSession(bar)
        // No `onFinished`: nothing goes to History.
        s.onEnded = { [weak self, mic] in
            Task { @MainActor in
                mic.testSessions -= 1
                guard let self, self.reads == read else { return }
                self.finished = true
            }
        }
        session = s
        mic.testSessions += 1
        s.start()
        return true
    }

    /// The hint key, as in the reading window.
    func hint() { if let flat = bar.hintPressed() { session?.hint(flat) } }

    func done() {
        guard phase == .listening else { return }
        MistakePopover.close()
        bar.endRecording()
        stopped = true
        session?.stop()
    }

    /// Leaving the test: Back, another pane, the window closing.
    func cancel() {
        MistakePopover.close()
        session?.stop()
        session = nil
        bar.endRecording()
    }
}

/// Variant A of #45: the Recitation pane turns into the test, with Back to return.
struct TryVerseView: View {
    static let page = 1
    let test: TryVerse
    var settings = AppSettings.shared
    let onBack: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    #if os(macOS)
    @State private var window: NSWindow?
    @State private var keys: Any?
    #endif
    @State private var scene = PageScenes.cached(page: Self.page)
    private let pageURL = QuranPageStore().svgURL(for: Self.page)

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                Button(action: onBack) { Label("Back", systemImage: "chevron.backward") }
                    .buttonStyle(.bordered).controlSize(.large)
                Text("Try it on a verse").font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.text)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
            }
            page
            footer.frame(minHeight: 52)
        }
        .padding(.horizontal, 28).padding(.vertical, 18)
        #if os(macOS)
        .background(WindowReader { window = $0 })
        .onAppear {
            keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { handle($0) }
        }
        #endif
        .onDisappear {
            #if os(macOS)
            keys.map(NSEvent.removeMonitor)
            keys = nil
            #endif
            test.cancel()
        }
        #if os(macOS)
        // A closed Settings window keeps its views: the microphone must not stay open behind it.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { note in
            if let w = note.object as? NSWindow, w === window { onBack() }
        }
        #endif
        .onChange(of: failureAnnouncement, initial: true) { _, message in
            if let message { AccessibilityNotification.Announcement(message).post() }
        }
        .onChange(of: test.phase) { _, phase in announce(phase) }
    }

    /// The opener layout leaves a fifth of the page empty above the text and sets it narrow, which in this small pane reads tiny. So the
    /// page is laid out larger than the pane and shifted until its lines fill it; the empty margins and the page number fall outside.
    static func pageFrame(_ scene: SVGScene, in size: CGSize) -> CGRect {
        // Measured on a tall reference page: the opener's boxes all grow with the height, below a 25 pt header.
        let rows: CGFloat = 1000, header: CGFloat = 25, aspect: CGFloat = 0.61
        let geo = PageGeometry(scene: scene, art: PageScenes.art, page: page, opener: true, align: .xMid,
                               size: CGSize(width: rows * aspect, height: rows + 2 * header), scale: 2)
        guard let crop = geo.content else { return CGRect(origin: .zero, size: size) }
        let ink = scene.ops.indices.filter { scene.ops[$0].line != nil }
            .reduce(CGRect.null) { box, i in box.union(scene.bbox(i..<i + 1) { geo.transform(of: $0, in: scene) }) }
            .applying(crop.transform)
        guard !ink.isNull, ink.width > 0, ink.height > 0 else { return CGRect(origin: .zero, size: size) }
        let k = max(0, min(size.width / ink.width, (size.height - 8) / ink.height))
        let width = max(size.width, rows * aspect * k)
        let inkMid = (width - rows * aspect * k) / 2 + ink.midX * k
        return CGRect(x: size.width / 2 - inkMid, y: size.height / 2 - (header + (ink.midY - header) * k), width: width, height: rows * k + 2 * header)
    }

    private var page: some View {
        GeometryReader { geo in
            let frame = scene.map { Self.pageFrame($0, in: geo.size) } ?? CGRect(origin: .zero, size: geo.size)
            if let pageURL {
                NativeMushafPage(
                    svgURL: pageURL, isOpenerPage: true, wordStates: test.bar.wordStates(page: Self.page),
                    accessibilityLabel: String(localized: "Quran page \(Self.page)", bundle: AppLanguage.current.bundle, locale: AppLanguage.current.locale),
                    onMistakeTap: { id, rect, view in
                        #if os(macOS)
                        guard let info = mistake(id) else { return false }
                        MistakePopover.show(info, relativeTo: rect, of: view)
                        return true
                        #else
                        return false
                        #endif
                    },
                    mistakeSpeech: test.bar.tracking == nil ? nil : { id in mistake(id).map { ($0.reason.title(in: AppLanguage.current), $0.expected) } }
                )
                .frame(width: frame.width, height: frame.height)
                .offset(x: frame.minX, y: frame.minY)
            }
        }
        .task { scene = await PageScenes.request(page: Self.page, priority: .userInitiated).value }
        .background(settings.pageShade(dark: colorScheme == .dark).background)
        .overlay { PageDimmer(brightness: settings.brightness) }
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .mushafLayout()
        .contentShape(Rectangle())
        #if os(macOS)
        .onTapGesture { NativePageRegistry.hitTestMistake(in: window) { _ in } }
        #endif
    }

    private func mistake(_ id: String) -> MistakeInfo? {
        test.bar.tracking.flatMap { MistakeInfo(svgID: id, page: Self.page, snapshot: $0, database: RecitationResources.database()) }
    }

    @ViewBuilder private var footer: some View {
        switch test.phase {
        case .starting, .finishing:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(test.phase == .starting ? "Starting…" : "Finishing…").font(.system(size: 13)).foregroundStyle(Theme.textSecondary)
                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .combine)
        case .listening:
            HStack(spacing: 12) {
                Circle().fill(Theme.bad).frame(width: 9, height: 9).accessibilityHidden(true)
                Text("Listening · press H for a hint").font(.system(size: 13)).foregroundStyle(Theme.text)
                Spacer(minLength: 0)
                GoldPillButton(label: "Done") { test.done() }
            }
        case .result:
            HStack(spacing: 12) {
                if let score = test.score {
                    Text(Double(score.percent) / 100, format: .percent).font(.system(size: 22, weight: .semibold).monospacedDigit()).foregroundStyle(Theme.text)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 4) {
                            Text("\(score.mistakes) mistakes")
                            if score.hints > 0 { Text(verbatim: "·"); Text("\(score.hints) hints") }
                        }
                        .font(.system(size: 13)).foregroundStyle(Theme.text)
                        Text("Not saved to History").font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                    }
                    .accessibilityElement(children: .combine)
                } else {
                    Text("Nothing was recited").font(.system(size: 13)).foregroundStyle(Theme.textSecondary)
                }
                Spacer(minLength: 0)
                GoldPillButton(label: "Read again") { test.start() }
                    .disabled(MicUse.shared.readingBusy).opacity(MicUse.shared.readingBusy ? 0.4 : 1)
            }
        case .failed(let failure):
            StartFailureToast(failure: failure, onAction: { act(failure) }, autoDismiss: false, retryBlocked: retryBlocked)
        }
    }

    private var retryBlocked: Bool {
        guard case .failed(let failure) = test.phase else { return false }
        return failure.action == .tryAgain && MicUse.shared.readingBusy
    }

    private var failureAnnouncement: String? {
        guard case .failed(let failure) = test.phase else { return nil }
        return failure.announcement(in: .current, retryBlocked: retryBlocked)
    }

    private func act(_ failure: StartFailure) {
        switch failure.action {
        case .openSystemSettings: MicAccess.openSettings()
        case .tryAgain: test.start()
        case .retrySave, nil: break
        }
    }

    #if os(macOS)
    /// Esc goes back, H hints. Only this window's keys: the reading window and the word popover have their own.
    private func handle(_ event: NSEvent) -> NSEvent? {
        guard let window, event.window === window else { return event }
        if event.keyCode == 53 { onBack(); return nil }
        if BarShortcut.isHint(characters: event.charactersIgnoringModifiers, keyCode: event.keyCode, modifiers: event.modifierFlags), test.phase == .listening {
            test.hint()
            return nil
        }
        return event
    }
    #endif

    private func announce(_ phase: TryVerse.Phase) {
        let l = AppLanguage.current
        func text(_ key: String.LocalizationValue) -> String { String(localized: key, bundle: l.bundle, locale: l.locale) }
        switch phase {
        case .listening: AccessibilityNotification.Announcement(text("Listening · press H for a hint")).post()
        case .result:
            let said = test.score.map { text("\($0.percent)% \u{00B7} \($0.mistakes) mistakes") + ($0.hints > 0 ? ", " + text("\($0.hints) hints") : "") } ?? text("Nothing was recited")
            AccessibilityNotification.Announcement(said).post()
        case .failed, .starting, .finishing: break
        }
    }
}
