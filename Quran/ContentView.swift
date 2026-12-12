import SwiftUI

/// Shows two facing mushaf pages at a time, right-to-left: the lower
/// (odd) page number sits on the right, matching how a physical mushaf
/// opens. `rightPage` is always odd; `rightPage + 1` is the left page.
///
/// The current spread, plus whichever neighbor spread the drag is
/// heading toward, are laid out side by side and dragged 1:1 with the
/// cursor so the page visibly follows the gesture. Release either
/// commits to the neighbor (spring-animated the rest of the way) or
/// snaps back to the current spread, based on drag distance and flick
/// velocity - see DragPhysics below.
struct ContentView: View {
    @State private var rightPage: Int
    /// "I said it right" toast (#66): the flat word just marked, shown with Undo for a few seconds.
    @State private var markToast: Int?
    @State private var reviewPlayer: SessionPlayer?
    @State private var reviewPlaybackFailed = false
    @State private var dragOffset: CGFloat = 0
    /// Cached from the GeometryReader for use by keyboard-triggered
    /// page turns, which have no geometry of their own to read.
    @State private var containerWidth: CGFloat = 0
    /// Narrow window: show one page at a time (`rightPage` is then simply
    /// the current page, any parity) instead of a facing spread.
    @State private var singlePage = false
    @State private var scrollTranslation: CGFloat = 0
    @State private var scrollIsHorizontal = false
    @State private var scrollVelocity: CGFloat = 0
    @State private var scrollLastTime: TimeInterval = 0
    /// Right-page numbers whose page view should stay mounted (and
    /// therefore loaded), oldest-visited first, capped at
    /// `maxMountedSpreads`. Recency-based rather than a fixed distance
    /// from `rightPage`, so paging several spreads out and back still
    /// finds everything in between already loaded - see
    /// `registerVisit(_:)`.
    @State private var mountedRightPages: [Int]
    @State private var recitationBar = RecitationBarState()
    @State private var recitationSession: RecitationSession?
    /// Saves each finished session to History and reports on the bar (#29).
    @State private var sessionSaving: SessionSaving?
    /// History / Session shown over the page. The page stays mounted underneath, so closing restores it as it was.
    @State private var overlayRouter = OverlayRouter()
    /// The page strip (#205), the page a jump left from, and the pointer being over the strip (its scrolling is its own).
    @State private var stripUp = false
    @State private var returnPage: Int?
    @State private var stripBrowse: CGFloat = 0
    @State private var pointerOverStrip = false
    /// First-run welcome sheet (#75) and the two once-only hints.
    @State private var onboarding = OnboardingState()
    @State private var hints = FirstUseHints(settings: .shared)
    @State private var hintTask: Task<Void, Never>?
    #if os(macOS)
    @State private var eventMonitors: [Any] = []
    #endif
    @State private var saveTicket = SaveTicket()
    #if os(macOS)
    @Environment(\.openSettings) private var openSettingsAction
    /// This view's window: key events from any other window (Settings, later) are not ours.
    @State private var hostWindow: NSWindow?
    @State private var previousFirstResponder: NSResponder?
    #endif
    @FocusState private var overlayFocused: Bool
    /// The phone's notch strip (#61): the page runs under it, the status bar is hidden, and our clock and names sit in it. 0 = none.
    @State private var band = PhoneLayout.band
    @Environment(\.scenePhase) private var scenePhase
    #if os(iOS)
    /// Phone (#61): Settings as a full screen, and the red word's card as a small sheet.
    @State private var showsSettings = false
    @State private var phoneMistake: PhoneMistake?
    #endif
    @FocusState private var readingControlFocused: Bool
    @AppStorage(AppLanguage.key) private var language = AppLanguage.systemRawValue
    private let maxMountedSpreads = 6
    /// How many extra spreads beyond the immediate neighbor to
    /// speculatively warm, in whichever direction the user just paged -
    /// see `preload(ahead:direction:count:)`.
    private let preloadLookahead = 2
    private let store = QuranPageStore()

    private static let singlePageMaxWidth: CGFloat = PageFit.singlePageMaxWidth
    private let settings = AppSettings.shared
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var pageBackground: Color { settings.pageShade(dark: colorScheme == .dark).background }
    private func wantsSinglePage(width: CGFloat) -> Bool { PhoneLayout.isPhone || settings.pageLayout.usesSinglePage(width: width, autoBelow: Self.singlePageMaxWidth) }
    private static let lastReadPageKey = "lastReadPage"

    /// Restores `rightPage` to wherever the user last left off, falling
    /// back to page 1 if nothing was saved yet or the saved value is no
    /// longer valid (not odd, or no matching SVG - e.g. after a mushaf
    /// asset change).
    init() {
        let store = QuranPageStore()
        let saved = UserDefaults.standard.object(forKey: Self.lastReadPageKey) as? Int
        let savedPage: Int
        if let saved, store.svgURL(for: saved) != nil {
            savedPage = saved % 2 == 0 ? saved - 1 : saved
        } else {
            savedPage = 1
        }
        #if DEBUG
        // QURAN_TRACK=page,n: open on that page (review screenshots; see `onAppear`).
        let tracked = ProcessInfo.processInfo.environment["QURAN_TRACK"]?.split(separator: ",").first.flatMap { Int($0) }
        let restored = tracked.map { $0 % 2 == 0 ? $0 - 1 : $0 } ?? savedPage
        #else
        let restored = savedPage
        #endif
        _rightPage = State(initialValue: restored)
        _mountedRightPages = State(initialValue: [restored])
    }

    private enum DragPhysics {
        static let commitFraction: CGFloat = 0.35
        static let commitFloor: CGFloat = 120
        static let commitCeiling: CGFloat = 260
        static let flickPredictedFraction: CGFloat = 0.6
        static let flickMinRealDrag: CGFloat = 44
        /// Trackpad flick: points/second, tiny minimum travel, and how
        /// stale (seconds) the last movement may be at lift-off.
        static let scrollFlickVelocity: CGFloat = 500
        static let scrollFlickMinDrag: CGFloat = 15
        static let scrollFlickMaxIdle: TimeInterval = 0.08
        /// Resistance applied when dragging past the first/last spread,
        /// where there's no neighbor to reveal.
        static let reboundFactor: CGFloat = 0.3
        static let reboundCap: CGFloat = 80
        static let commitSpring = Animation.spring(
            response: 0.32,
            dampingFraction: 0.88
        )
        static let snapBackSpring = Animation.spring(
            response: 0.28,
            dampingFraction: 0.82
        )
    }

    var body: some View {
        GeometryReader { stage(size: $0.size) }
            .modifier(PhoneTopBand(band: band))
            .onAppear { band = PhoneLayout.band; AppSettings.shared.appearance.apply() }  // iOS: the chosen Light/Dark on every window (the Mac does it at launch)
            .task { try? await Task.sleep(for: .milliseconds(300)); band = PhoneLayout.band }  // the window may not have its safe area yet at first layout
            .onChange(of: scenePhase) { band = PhoneLayout.band; AppSettings.shared.appearance.apply() }
            .alert("This recording could not be played.", isPresented: $reviewPlaybackFailed) {
                Button("OK", role: .cancel) {}
            }
    }

    private func stageLayout(size: CGSize) -> some View {
        ZStack {
            // Keyed by page number rather than a fixed
            // previous/current/next slot, so a spread that's
            // already loaded keeps the same page view instance as
            // it moves between roles across a commit. Keying by
            // slot instead would repurpose each slot's page view
            // to a different page's SVG on every commit, forcing
            // a reload that briefly flashes the outgoing page's
            // stale content back onscreen before it catches up.
            //
            // Dragging right (positive translation) reveals the
            // next spread sliding in from the left, as when turning
            // a right-to-left book.
            ForEach(visibleRightPages, id: \.self) { right in
                spreadView(for: right, windowWidth: size.width)
                    .offset(
                        x: xOffset(
                            for: right,
                            containerWidth: size.width
                        )
                    )
            }

            // Sits above the page page views so the drag is never
            // swallowed by their own event handling.
            Color.clear
                .contentShape(Rectangle())
                .gesture(dragGesture(width: size.width))
                #if os(macOS)
                .simultaneousGesture(
                    TapGesture().onEnded {
                        // This layer takes every click, so a click on a red word is forwarded to its page.
                        guard recitationBar.mistakesReachable, !overlayRouter.isOpen else { return toggleBar() }  // same rule as `mistakesTappable`
                        NativePageRegistry.hitTestMistake(in: hostWindow) { if !$0 { toggleBar() } }
                    }
                )
                #else
                .simultaneousGesture(
                    SpatialTapGesture(coordinateSpace: .global).onEnded { tap in
                        guard recitationBar.mistakesReachable, !overlayRouter.isOpen else { return toggleBar() }
                        NativePageRegistry.hitTestMistake(atWindowPoint: tap.location) { if !$0 { toggleBar() } }
                    }
                )
                #endif
        }
        .frame(width: size.width, height: size.height)
        .onAppear {
            containerWidth = size.width
            singlePage = wantsSinglePage(width: size.width)
            #if DEBUG && os(macOS)
            if ProcessInfo.processInfo.environment["QURAN_PAGE_BENCH"] == "1" { runPageBench() }
            #endif
        }
        .onChange(of: size) { MistakePopover.close(); band = PhoneLayout.band }
        .onChange(of: size.width) { _, newWidth in
            containerWidth = newWidth
            let narrow = wantsSinglePage(width: newWidth)
            if narrow != singlePage { singlePage = narrow }
        }
        .onChange(of: settings.pageLayout) { _, _ in singlePage = wantsSinglePage(width: containerWidth) }
        .onChange(of: singlePage) { _, _ in
            // Layout mode changed: facing spreads need an odd right
            // page, and cached spreads were keyed for the old mode.
            if !singlePage { rightPage = oddPageAtOrBelow(rightPage) }
            dragOffset = 0
            mountedRightPages = [rightPage]
            preload(ahead: rightPage, direction: .forward, count: preloadLookahead)
        }
    .mushafStage(background: pageBackground, pagesHidden: overlayRouter.isOpen, brightness: settings.brightness) {
        historyOverlay
    } bar: {
        RecitationControlBar(state: recitationBar) {
            startReciting()
        } onStopReciting: {
            stopReciting()
        } onHistory: {
            showHistory()
        } onSettings: {
            _ = openSettings()
        } onReview: { id in
            overlayRouter.open(.session(id))
        } onRetry: {
            Task { await savingModel.retry() }
        } onDismissResult: {
            savingModel.dismiss()
        }
        .opacity(showsBar ? 1 : 0)
        .disabled(!showsBar)
        .allowsHitTesting(showsBar)
        .accessibilityHidden(!showsBar)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: showsBar)
    }
    .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: overlayRouter.current)
    .overlay(alignment: .top) {
        if PhoneLayout.isPhone, !overlayRouter.isOpen { PhoneClock().padding(.top, band > 0 ? PhoneLayout.clockCentre(height: size.height, band: band) - 7 : 3).allowsHitTesting(false) }
    }
    .overlay(alignment: .bottom) {
        PageStripDock(page: rightPage, position: stripPosition,
                      step: pageStep, returnPage: returnPage, go: jump(to:), goBack: goBack, browse: $stripBrowse, visible: showsStrip)
            // A far jump glides on the page's own spring; a drag or a turn moves it through dragOffset, which is that spring already.
            .animation(reduceMotion ? nil : DragPhysics.commitSpring, value: rightPage)
            .onHover { pointerOverStrip = $0 }
            .onChange(of: showsStrip) { pointerOverStrip = false; stripBrowse = 0 }  // no hover exit is promised for a strip that hides under the pointer
            .padding(.bottom, PhoneLayout.isPhone ? 4 : 12)
    }
    .overlay(alignment: .bottom) {
        if !showsStrip, stripAllowed {
            // The tap that raises the strip has no VoiceOver equivalent, so this stands in for it. Takes no clicks.
            Color.clear.frame(width: 200, height: 44).allowsHitTesting(false)
                .accessibilityElement()
                .accessibilityLabel(Text("Show Pages"))
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { togglePages() }
        }
    }
    .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: showsStrip)
    .overlay(alignment: .bottom) {
        if let hint = hints.active {
            HintPill(hint: hint).padding(.bottom, showsStrip ? Self.aboveStrip : 24).transition(.opacity).allowsHitTesting(false)
        }
    }
    .animation(.easeOut(duration: 0.15), value: hints.active)
    #if os(iOS)
    .fullScreenCover(isPresented: $showsSettings) { PhoneSettings { showsSettings = false }.appLanguage() }
    .sheet(item: $phoneMistake) { m in
        MistakeCard(info: m.info, actions: m.actions, close: { phoneMistake = nil }).appLanguage()
            .presentationDetents([.fraction(m.actions == nil ? 0.32 : 0.4), .large]).presentationDragIndicator(.visible)
    }
    #endif
    .sheet(isPresented: Binding(get: { onboarding.isOpen }, set: { if !$0 { onboarding.finish(settings: .shared) } })) {
        OnboardingSheet(settings: .shared, begin: { onboarding.finish(settings: .shared) }, skip: { onboarding.finish(settings: .shared) }).appLanguage()
    }
    }

    private func stage(size: CGSize) -> some View {
        stageLayout(size: size)
    .onReceive(NotificationCenter.default.publisher(for: Onboarding.reopenNotification)) { _ in reopenOnboarding() }
    .onChange(of: recitationBar.isRecording) { refreshHint() }
    .onChange(of: recitationBar.stats?.mistakes) { refreshHint() }
    .onChange(of: recitationBar.showsWholePage) { _, whole in if whole, hints.active == .eye { actedOnHint(.eye) } }
    .onAppear {
        #if os(iOS)
        MistakePopover.onClose = { phoneMistake = nil }
        #endif
        MicUse.shared.register(recitationBar)
        onboarding.launch(settings: .shared, existingUser: Onboarding.isExistingUser(hasSessions: Onboarding.hasSavedSessions()),
                          override: Onboarding.launchOverride, reopenPending: takeReopen())
    }
    .onAppear {
        #if os(macOS)
        if eventMonitors.isEmpty {
            eventMonitors = [
                NSEvent.addLocalMonitorForEvents(matching: .keyDown) { handleKeyDown($0) },
                NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { handleScroll($0) },
            ].compactMap { $0 }
        }
        #endif
        preload(
            ahead: rightPage,
            direction: .forward,
            count: preloadLookahead
        )
        #if DEBUG
        // QURAN_OVERLAY=history|session: open an overlay at launch (dev/testing).
        if let overlay = Overlay(launchValue: ProcessInfo.processInfo.environment["QURAN_OVERLAY"]) { overlayRouter.open(overlay) }
        // QURAN_START_FAILURE=micDenied|modelMissing|micFailed: the toast for a failed start, for review screenshots.
        if let f = ProcessInfo.processInfo.environment["QURAN_START_FAILURE"] {
            recitationBar.startFailure = ["micDenied": .micDenied, "modelMissing": .modelMissing, "micFailed": .micFailed][f]
        }
        // QURAN_TRACK=page,n: a page recited up to its n-th word, two red, the rest ahead; no microphone.
        if let n = ProcessInfo.processInfo.environment["QURAN_TRACK"]?.split(separator: ",").compactMap({ Int($0) }), n.count == 2,
           let flats = RecitationResources.database().flatIndicesByPage[n[0]], n[1] < flats.count {
            var snapshot = TrackerSnapshot()
            snapshot.phase = .tracking
            snapshot.bound = flats[0]
            snapshot.currentWord = flats[n[1]]
            for (i, flat) in flats[..<n[1]].enumerated() { snapshot.statuses[flat] = [3, 11].contains(i) ? .correctAfterMistake : .correct }
            recitationBar.tracking = snapshot
            // QURAN_REVIEW_SESSION=1 (with QURAN_HISTORY_FIXTURE): that page's session saved in the fixture store, so its red words can be marked (screenshots).
            if ProcessInfo.processInfo.environment["QURAN_REVIEW_SESSION"] != nil, let store = Self.fixtureStore {
                let touched = Array(flats[..<n[1]]), red = [3, 11].map { flats[$0] }
                let at = { (f: Int) in 3 + 2 * Double(touched.firstIndex(of: f) ?? 0) }
                let record = SessionRecord(date: Date(), firstFlat: touched[0], lastFlat: touched[touched.count - 1], firstPage: n[0], lastPage: n[0], accuracy: 1 - Double(red.count) / Double(touched.count),
                                           durationSeconds: 60, audioPath: "fixture.m4a",
                                           words: touched.map { WordResult(flat: $0, outcome: red.contains($0) ? .mistake : .correct, audioOffset: at($0)) },
                                           mistakes: red.map { MistakeRecord(flat: $0, expected: Self.database.flatWords[$0].rawWord, heard: nil, type: .skipped, audioOffset: at($0)) })
                if let id = try? store.save(record) {
                    recitationBar.reviewSession = id
                    recitationBar.afterDone = .saved(id: id, percent: Int((record.accuracy * 100).rounded()), mistakes: red.count, hasRecording: true)
                    if ProcessInfo.processInfo.environment["QURAN_REVIEW_MARK"] != nil { markReview(red[0], true) }
                }
            }
        }
        // QURAN_AFTER=saving|saved|failed|norec|short: the bar after Done with a fixed 96% / 2 mistakes, no microphone (review screenshots).
        if let after = ProcessInfo.processInfo.environment["QURAN_AFTER"] {
            recitationBar.reviewStats = (96, 2)
            switch after {
            case "saving": recitationBar.afterDone = .saving
            case "saved": recitationBar.afterDone = .saved(id: 1, percent: 96, mistakes: 2, hasRecording: true)
            case "norec": recitationBar.afterDone = .saved(id: 1, percent: 96, mistakes: 2, hasRecording: false)
            case "failed": recitationBar.afterDone = .failed(percent: 96, mistakes: 2)
            case "short": recitationBar.afterDone = .tooShort
            default: break
            }
        }
        // QURAN_PILL=96,2: show the recording pill with that score and mistake count, no microphone (review screenshots).
        if let spec = ProcessInfo.processInfo.environment["QURAN_PILL"] {
            let n = spec.split(separator: ",").compactMap { Int($0) }
            if n.count >= 2 { recitationBar.reviewStats = (n[0], n[1]); recitationBar.startRecording() }
            if n.count >= 3, n[2] != 0 { recitationBar.toggleEye(hintFor: .seconds(600)) }  // third value: eye tapped once, hint kept up
            if n.count == 4, n[3] != 0 { recitationBar.pinStallNudgeForReview() }  // fourth: the stall nudge kept up (page hidden)
        }
        #endif
    }
    .onDisappear {
        MistakePopover.close()
        #if os(macOS)
        eventMonitors.forEach(NSEvent.removeMonitor)
        eventMonitors = []
        #endif
    }
    #if os(macOS)
    .background(WindowReader { hostWindow = $0; if Onboarding.lastWindow == nil { Onboarding.lastWindow = $0 } })
    .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
        if let w = note.object as? NSWindow, w === hostWindow { Onboarding.lastWindow = w }
    }
    #endif
    .onChange(of: overlayRouter.isOpen) { _, open in
        MistakePopover.close()
        // Keyboard focus moves into the overlay on open and returns to where it was on close.
        #if os(macOS)
        if open {
            previousFirstResponder = hostWindow?.firstResponder  // saved before focus moves, same step
            overlayFocused = true
        } else if let responder = previousFirstResponder {
            hostWindow?.makeFirstResponder(responder)
            previousFirstResponder = nil
        }
        #endif
        guard open else { return }
        // An overlay opening mid-swipe must not leave a half-dragged page or stale swipe state behind.
        scrollTranslation = 0
        scrollVelocity = 0
        scrollLastTime = 0
        if dragOffset != 0 { snapBack() }
    }
    .onChange(of: rightPage) { _, newValue in
        MistakePopover.close()
        UserDefaults.standard.set(newValue, forKey: Self.lastReadPageKey)
    }
    .onChange(of: recitationBar.isRecording) { _, recording in
        MistakePopover.close()
        if recording { reviewPlayer?.close(); reviewPlayer = nil; markToast = nil; stripUp = false }  // never play while the microphone is open
    }
    .onChange(of: overlayRouter.isOpen) { _, open in
        if open { reviewPlayer?.close() } else { refreshAfterDone() }
    }
    .onChange(of: MicUse.shared.testBusy) { _, busy in if busy { reviewPlayer?.close() } }
    .environment(recitationBar)
    .overlay(alignment: .bottom) { if markToast != nil { markToastView.padding(.bottom, showsStrip ? Self.aboveStrip : 110) } }
    .overlay(alignment: .bottom) {
        VStack(spacing: 8) {
            if recitationBar.unsavedCount > 0 {
                // An unsaved session is only in memory: its toast never times out and has no close, until Try again saves it.
                StartFailureToast(failure: .saveFailed, onAction: { Task { await savingModel.retryLateUnsaved() } }, autoDismiss: false)
                    .transition(.opacity)
            }
            if let failure = recitationBar.startFailure {
                StartFailureToast(failure: failure, onAction: { actOn(failure) }, onExpire: { if recitationBar.startFailure == failure { recitationBar.startFailure = nil } }, retryBlocked: retryBlocked(failure))
                    .id(recitationBar.startFailureSerial)
                    .transition(.opacity)
            }
        }
        .padding(.bottom, showsStrip ? Self.aboveStrip : 110)
    }
    .onChange(of: recitationBar.unsavedCount) { old, new in
        if new > old { AccessibilityNotification.Announcement(StartFailure.saveFailed.announcement(in: .current)).post() }
    }
    .onChange(of: recitationBar.startFailureSerial) { _, _ in   // serial, not the value: the same failure again is announced again
        guard let failure = recitationBar.startFailure else { return }
        let text = failure.announcement(in: .current)
        AccessibilityNotification.Announcement(text).post()
    }
    .focused($readingControlFocused)
    .focusedSceneValue(\.recitationMenu, recitationMenu)
    .onChange(of: recitationBar.showsWholePage) { MistakePopover.close() }
    .onChange(of: language) { MistakePopover.close() }
    .onChange(of: recitationBar.tracking?.cursor) { _, cursor in
        followCursor(cursor)
    }
    }

    /// "Show welcome tour" from Settings: only the window that was last in front takes it, and it comes forward so the sheet is seen.
    private func reopenOnboarding() {
        #if os(macOS)
        guard Onboarding.handlesReopen(host: hostWindow, last: Onboarding.lastWindow), let window = hostWindow else { return }
        _ = takeReopen()
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        #endif
        onboarding.reopen()
    }

    private func takeReopen() -> Bool {
        defer { Onboarding.reopenPending = false }
        return Onboarding.reopenPending
    }

    /// Re-decides which hint shows. A new one gets a timer: it counts as seen after `dwell`, goes after `lifetime`, and then the next waiting one may show.
    private func refreshHint() {
        guard !onboarding.isOpen else { return }
        let before = hints.active
        hints.refresh(isRecording: recitationBar.isRecording, showsWholePage: recitationBar.showsWholePage,
                      mistakes: recitationBar.stats?.mistakes ?? 0)
        guard hints.active != before else { return }
        hintTask?.cancel()
        guard let hint = hints.active else { return }
        AccessibilityNotification.Announcement(hint.spoken).post()
        hintTask = Task { @MainActor in
            try? await Task.sleep(for: FirstUseHints.dwell)
            guard !Task.isCancelled else { return }
            hints.dwelled(); saveHints()
            try? await Task.sleep(for: FirstUseHints.lifetime - FirstUseHints.dwell)
            guard !Task.isCancelled else { return }
            hints.expire(); saveHints()
            refreshHint()
        }
    }

    private func actedOnHint(_ hint: FirstUseHint) {
        hints.acted(hint); saveHints()
        hintTask?.cancel()
        refreshHint()
    }

    private func saveHints() {
        #if DEBUG
        if ProcessInfo.processInfo.environment["QURAN_PILL"] != nil { return }  // review screenshots must not use the hints up
        #endif
        hints.save(to: .shared)
    }

    private func toggleBar() {
        withAnimation(.easeOut(duration: 0.2)) {
            let next = PageStripVisibility.tap(barVisible: recitationBar.isVisible, stripUp: stripUp, allowed: stripAllowed)
            if next.togglesBar { recitationBar.toggle() }
            stripUp = next.stripUp
        }
    }

    /// The menu command, its shortcut and VoiceOver: the strip comes with the bar.
    private func togglePages() {
        guard stripAllowed else { return }
        withAnimation(.easeOut(duration: 0.2)) {
            if showsStrip { stripUp = false; return }
            if !recitationBar.isVisible { recitationBar.toggle() }
            stripUp = true
        }
    }

    /// Never while reciting, over History or a session, or under the welcome sheet.
    private var stripAllowed: Bool {
        !recitationBar.isRecording && !recitationBar.isPreparing && !overlayRouter.isOpen && !onboarding.isOpen
    }
    private var showsStrip: Bool { stripUp && recitationBar.isVisible && stripAllowed }
    /// Where toasts and hints sit so that the strip is not under them.
    private static let aboveStrip: CGFloat = 130

    /// A page picked in the strip or the index. A leap (more than a page turn) remembers where it left from.
    private func jump(to page: Int) {
        let target = singlePage ? page : oddPageAtOrBelow(page)
        withAnimation(reduceMotion ? nil : DragPhysics.commitSpring) { stripBrowse = 0 }
        guard target != rightPage else { return }
        if abs(target - rightPage) > pageStep { returnPage = rightPage }
        turn(to: target)
    }

    private func goBack() {
        guard let page = returnPage else { return }
        returnPage = nil
        withAnimation(reduceMotion ? nil : DragPhysics.commitSpring) { stripBrowse = 0 }
        turn(to: singlePage ? page : oddPageAtOrBelow(page))
    }

    /// A neighbour slides in like a swipe, and the strip with it; anything further cuts.
    private func turn(to target: Int) {
        if target == adjacentRightPage(after: rightPage) { commit(toward: .forward, width: containerWidth) }
        else if target == adjacentRightPage(before: rightPage) { commit(toward: .backward, width: containerWidth) }
        else { show(rightPage: target) }
    }

    /// Turns straight to a spread that is not a neighbour: no slide, only parsing and mounting.
    private func show(rightPage target: Int) {
        dragOffset = 0
        stripBrowse = 0
        rightPage = target
        prefetchScenes()
        registerVisit(target)
        preload(ahead: target, direction: .forward, count: preloadLookahead)
    }

    private static let database = RecitationResources.database()

    /// True when a popover opened; a click on anything else falls through to the bar toggle.
    private func showMistake(id: String, page: Int, rect: CGRect, in view: PlatformView) -> Bool {
        #if os(macOS)
        guard let snapshot = recitationBar.tracking,
              let info = MistakeInfo(svgID: id, page: page, snapshot: snapshot, database: Self.database, anyWord: true) else { return false }
        MistakePopover.show(info, relativeTo: rect, of: view, actions: info.reason == .correct ? nil : reviewActions(flat: info.flat))
        if hints.active == .redWord && info.reason != .correct { actedOnHint(.redWord) }
        return true
        #else
        guard PhoneLayout.isPhone, let snapshot = recitationBar.tracking,
              let info = MistakeInfo(svgID: id, page: page, snapshot: snapshot, database: Self.database, anyWord: true) else { return false }
        phoneMistake = PhoneMistake(info: info, actions: info.reason == .correct ? nil : reviewActions(flat: info.flat))
        if hints.active == .redWord && info.reason != .correct { actedOnHint(.redWord) }
        return true
        #endif
    }

    /// The store the saved session is read from and marked in. Review screenshots use the fixture store, never the real one.
    private static func reviewStore() -> SessionStore? {
        #if DEBUG
        if let fixture = fixtureStore { return fixture }
        #endif
        return try? SessionSaving.defaultStore()
    }
    #if DEBUG
    private static let fixtureStore: SessionStore? = HistoryFixtures.store()
    #endif

    /// "I said it right" / "Hear it" for a red word of the saved session; nil while recording or before a session.
    private func reviewActions(flat: Int) -> MistakeActions? {
        if recitationBar.isRecording {  // live: no recording to hear yet; the mark is kept for the save
            return MistakeActions(marked: recitationBar.markedCorrect.contains(flat), set: { markLive(flat, $0) }, hear: nil)
        }
        guard let id = recitationBar.reviewSession else { return nil }
        var hear: (() -> Void)?
        if let r = try? Self.reviewStore()?.session(id: id), let path = r.audioPath, PlaybackPlan(record: r, database: Self.database).start(of: flat) != nil {
            hear = {
                reviewPlayer?.close()
                reviewPlayer = SessionPlayer.open(audioPath: path, plan: PlaybackPlan(record: r, database: Self.database), folder: Self.audioFolder())
                reviewPlayer?.readingBar = recitationBar
                if (reviewPlayer?.hear(flat: flat) ?? .unplayable) == .unplayable {
                    MistakePopover.close()
                    reviewPlaybackFailed = true
                }
            }
        }
        return MistakeActions(marked: recitationBar.markedCorrect.contains(flat), set: { markReview(flat, $0) }, hear: hear)
    }

    private static func audioFolder() -> URL? {
        #if DEBUG
        if let dir = ProcessInfo.processInfo.environment["QURAN_FIXTURE_AUDIO_DIR"] { return URL(fileURLWithPath: dir) }
        #endif
        return try? RecordingStore.existingFolder()
    }

    /// While reciting: only the page, the pill and the session's save change. The tracker, the audio and the position are not touched.
    private func markLive(_ flat: Int, _ marked: Bool) {
        MistakePopover.close()
        guard recitationBar.isRecording else { return }
        if marked { recitationBar.markedCorrect.insert(flat) } else { recitationBar.markedCorrect.remove(flat) }
        recitationSession?.setCorrected(flat, marked)
        markToast = marked ? flat : nil
        if marked { AccessibilityNotification.Announcement(String(localized: "Marked correct", bundle: AppLanguage.current.bundle, locale: AppLanguage.current.locale)).post() }
    }

    private func markReview(_ flat: Int, _ marked: Bool) {
        if recitationBar.isRecording { return markLive(flat, marked) }
        MistakePopover.close()
        guard !recitationBar.isRecording, let id = recitationBar.reviewSession, (try? Self.reviewStore()?.setMarked(sessionID: id, flat: flat, marked)) != nil else { return }
        if marked { recitationBar.markedCorrect.insert(flat) } else { recitationBar.markedCorrect.remove(flat) }
        markToast = marked ? flat : nil
        NotificationCenter.default.post(name: .sessionMarksChanged, object: nil)
        refreshAfterDone()
        if marked { AccessibilityNotification.Announcement(String(localized: "Marked correct", bundle: AppLanguage.current.bundle, locale: AppLanguage.current.locale)).post() }
    }

    private var markToastView: some View {
        HStack(spacing: 10) {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.good).accessibilityHidden(true)
            Text("Marked correct").font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text)
            Button { if let f = markToast { markReview(f, false) } } label: {
                Text("Undo").font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.link).padding(.horizontal, 8).frame(minHeight: 36)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14).frame(minHeight: 48)
        .background(RoundedRectangle(cornerRadius: 12).fill(Theme.raised))
        .accessibilityElement(children: .contain)
        .task(id: markToast) { try? await Task.sleep(for: .seconds(6)); markToast = nil }
    }

    /// The After Done pill shows the score as saved; marking words correct in the session screen (#66) changes it, so re-read it when the overlay closes.
    private func refreshAfterDone() {
        if let id = recitationBar.reviewSession, let r = try? Self.reviewStore()?.session(id: id) {
            recitationBar.markedCorrect = Set(r.words.filter(\.markedCorrect).map(\.flat))  // the session screen may have changed them
        }
        guard case .saved(let id, _, _, let hasRecording) = recitationBar.afterDone, let r = try? Self.reviewStore()?.session(id: id) else { return }
        let marked = Set(r.words.filter(\.markedCorrect).map(\.flat))
        let result = RecitationBarState.AfterDone.saved(id: id, percent: Int((r.accuracy * 100).rounded()),
                                                        mistakes: r.mistakes.filter { !marked.contains($0.flat) }.count, hasRecording: hasRecording)
        if recitationBar.afterDone != result { recitationBar.afterDone = result }
    }

    /// Mistakes can be tapped (by mouse or VoiceOver) while a session records, and after it is saved (to mark them correct), with no overlay, on a page that is on screen.
    private func mistakesTappable(page: Int) -> Bool {
        recitationBar.mistakesReachable && !overlayRouter.isOpen && (page == rightPage || (!singlePage && page == rightPage + 1))
    }

    /// Over an overlay the bar shows only while a session runs, so it can be stopped; idle it would invite an accidental start.
    private var showsBar: Bool {
        overlayRouter.showsBar(isRecording: recitationBar.isRecording, isPreparing: recitationBar.isPreparing)
    }

    /// The immediate neighbor spreads are always mounted (needed for
    /// the drag itself to reveal them), unioned with whatever recency
    /// history `mountedRightPages` has retained. Without the recency
    /// cache, a spread that drops out of the immediate neighbor window
    /// gets torn down - its page view along with it - and revisiting it
    /// forces a full reload, which briefly shows the background color
    /// where its content should be while the reload's JS is still
    /// repositioning the crops.
    private var visibleRightPages: [Int] {
        let required = [
            adjacentRightPage(before: rightPage), rightPage,
            adjacentRightPage(after: rightPage),
        ].compactMap { $0 }
        return Set(required).union(mountedRightPages).sorted()
    }

    /// Moves `right` to the most-recently-visited end, then evicts the
    /// least-recently-visited pages (never one of `right`'s own
    /// immediate neighbors, since those must stay mounted regardless of
    /// recency) once the cap is exceeded.
    private func registerVisit(_ right: Int) {
        mountedRightPages.removeAll { $0 == right }
        mountedRightPages.append(right)
        let required = Set(
            [
                adjacentRightPage(before: right), right,
                adjacentRightPage(after: right),
            ].compactMap { $0 }
        )
        while mountedRightPages.count > maxMountedSpreads {
            guard
                let evictIndex = mountedRightPages.firstIndex(where: {
                    !required.contains($0)
                })
            else { break }
            mountedRightPages.remove(at: evictIndex)
        }
    }

    /// Speculatively warms a few spreads beyond the immediate neighbor,
    /// in the direction the user just turned, by feeding them through
    /// `registerVisit(_:)` - mounting them off-screen so their
    /// page views load in the background. Cheap bet: if the user keeps
    /// paging the same way, those spreads are already loaded by the
    /// time they're reached; if they reverse instead, the speculative
    /// entries just age out of the recency cache like anything else.
    private func preload(
        ahead right: Int,
        direction: SpreadDirection,
        count: Int
    ) {
        var cursor = right
        for _ in 0..<count {
            let next =
                direction == .forward
                ? adjacentRightPage(after: cursor)
                : adjacentRightPage(before: cursor)
            guard let next else { break }
            registerVisit(next)
            cursor = next
        }
    }

    /// `stepsAway` is how many spreads `right` sits from the current
    /// one; the carried-offset math in `commit(toward:)` shifts
    /// `rightPage` and `dragOffset` together by exactly one spread, so
    /// this stays visually continuous for every mounted page, not just
    /// the immediate neighbor being dragged.
    private func xOffset(for right: Int, containerWidth: CGFloat) -> CGFloat {
        let stepsAway = (right - rightPage) / pageStep
        return -CGFloat(stepsAway) * containerWidth + dragOffset
    }

    private func spreadView(for right: Int, windowWidth: CGFloat) -> some View {
        PageSpread(singlePage: singlePage, windowWidth: windowWidth) {
            pageView(for: right + 1)
        } right: {
            pageView(for: right)
        }
    }

    @ViewBuilder
    private func pageView(for page: Int) -> some View {
        if let url = store.svgURL(for: page) {
            NativeMushafPage(
                svgURL: url,
                isOpenerPage: page <= 2,
                textAlign: singlePage ? .center : (page % 2 == 1 ? .leading : .trailing),
                wordStates: recitationBar.wordStates(page: page),
                reciteAgainMark: reciteAgainMark(on: page),
                accessibilityLabel: String(localized: "Quran page \(page)", bundle: AppLanguage.current.bundle, locale: AppLanguage.current.locale),
                priority: page == rightPage || page == rightPage + 1 ? .userInitiated : .utility,
                revealLeadIn: revealLeadIn(page: page),
                onMistakeTap: { id, rect, view in showMistake(id: id, page: page, rect: rect, in: view) },
                mistakeSpeech: mistakesTappable(page: page) ? { id in
                    guard let snapshot = recitationBar.tracking,
                          let info = MistakeInfo(svgID: id, page: page, snapshot: snapshot, database: Self.database) else { return nil }
                    let marked = recitationBar.markedCorrect.contains(info.flat)
                    return (marked ? String(localized: "Marked correct", bundle: AppLanguage.current.bundle, locale: AppLanguage.current.locale) : info.reason.title(in: AppLanguage.current), info.expected)
                } : nil,
                band: band
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            pageBackground
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func dragGesture(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 3)
            .onChanged { value in
                dragOffset = resistedOffset(for: value.translation.width)
            }
            .onEnded { value in
                let translation = value.translation.width
                finishDrag(
                    translation: translation,
                    flick: abs(value.predictedEndTranslation.width)
                        >= width * DragPhysics.flickPredictedFraction
                        && abs(translation) >= DragPhysics.flickMinRealDrag,
                    width: width
                )
            }
    }

    /// Commits or snaps back; shared by mouse drags and trackpad scrolls.
    private func finishDrag(translation: CGFloat, flick: Bool, width: CGFloat) {
        let commitThreshold = min(
            max(width * DragPhysics.commitFraction, DragPhysics.commitFloor),
            DragPhysics.commitCeiling
        )
        let commits = abs(translation) >= commitThreshold || flick

        if translation < 0, commits, adjacentRightPage(before: rightPage) != nil {
            commit(toward: .backward, width: width)
        } else if translation > 0, commits, adjacentRightPage(after: rightPage) != nil {
            commit(toward: .forward, width: width)
        } else {
            snapBack()
        }
    }

    private var stripPosition: CGFloat { PageStripSync.position(rightPage: rightPage, step: pageStep, dragOffset: dragOffset, width: containerWidth) }

    #if os(macOS)
    /// Two-finger swipe over the strip: the pages follow the fingers, and the page under the middle opens when they lift.
    private func scrollStrip(_ event: NSEvent) -> NSEvent? {
        guard abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) || event.phase == .ended || event.phase == .cancelled else { return event }
        if event.momentumPhase != [] { return nil }
        if event.phase == .ended || event.phase == .cancelled {
            jump(to: PageStripSync.nearest(centre: stripPosition + stripBrowse))
            return nil
        }
        let sign: CGFloat = event.isDirectionInvertedFromDevice ? 1 : -1  // as a drag: the strip follows the fingers
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            stripBrowse = PageStripSync.clamped(browse: stripBrowse + sign * event.scrollingDeltaX / PageStrip.pitch, position: stripPosition)
        }
        return nil
    }

    /// Two-finger trackpad swipe. Content follows the fingers (same sign
    /// as a drag), whatever the "natural scrolling" setting.
    private func handleScroll(_ event: NSEvent) -> NSEvent? {
        // Not the index popover's own window: its list scrolls without moving the strip.
        if event.hasPreciseScrollingDeltas, pointerOverStrip, showsStrip, !overlayRouter.isOpen, event.window == hostWindow { return scrollStrip(event) }
        guard event.hasPreciseScrollingDeltas, containerWidth > 0, !overlayRouter.isOpen else { return event }
        if event.phase == .began {
            scrollTranslation = 0
            scrollVelocity = 0
            scrollIsHorizontal = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY)
        }
        guard scrollIsHorizontal else { return event }
        // Momentum after lift-off is ignored; the commit spring takes over.
        if event.momentumPhase != [] { return nil }

        let sign: CGFloat = event.isDirectionInvertedFromDevice ? 1 : -1
        if event.phase == .changed || event.phase == .began {
            let dt = event.timestamp - scrollLastTime
            if scrollLastTime > 0, dt > 0 {
                // Smoothed points/second; the lift-off event itself carries no delta.
                scrollVelocity = 0.6 * sign * event.scrollingDeltaX / dt + 0.4 * scrollVelocity
            }
            scrollLastTime = event.timestamp
            scrollTranslation += sign * event.scrollingDeltaX
            dragOffset = resistedOffset(for: scrollTranslation)
        } else if event.phase == .ended || event.phase == .cancelled {
            // A pause before lift-off means the user stopped, not flicked.
            let live = event.timestamp - scrollLastTime < DragPhysics.scrollFlickMaxIdle
            let flick = live
                && abs(scrollVelocity) >= DragPhysics.scrollFlickVelocity
                && scrollVelocity * scrollTranslation > 0
                && abs(scrollTranslation) >= DragPhysics.scrollFlickMinDrag
            finishDrag(translation: scrollTranslation, flick: flick, width: containerWidth)
            scrollTranslation = 0
            scrollLastTime = 0
        }
        return nil
    }
    #endif

    private func resistedOffset(for translation: CGFloat) -> CGFloat {
        if translation > 0, adjacentRightPage(after: rightPage) == nil {
            return min(
                translation * DragPhysics.reboundFactor,
                DragPhysics.reboundCap
            )
        }
        if translation < 0, adjacentRightPage(before: rightPage) == nil {
            return max(
                translation * DragPhysics.reboundFactor,
                -DragPhysics.reboundCap
            )
        }
        return translation
    }

    private enum SpreadDirection { case forward, backward }

    /// Swaps `rightPage` to the neighbor immediately, carrying
    /// `dragOffset` over to the value that renders at the exact same
    /// on-screen position under the new page - so the swap itself is
    /// visually a no-op - then animates the rest of the way to 0.
    /// Deferring the `rightPage` swap to an animation completion
    /// callback instead (as an earlier version did) is prone to races:
    /// if a new drag starts before the callback fires, or the callback
    /// fires late, gestures can get dropped or a stale callback can
    /// stomp an in-progress drag's offset out from under it.
    private func commit(toward direction: SpreadDirection, width: CGFloat) {
        dragOffset += direction == .forward ? -width : width
        rightPage =
            direction == .forward
            ? nextRightPage(rightPage) : previousRightPage(rightPage)
        prefetchScenes()
        registerVisit(rightPage)
        preload(ahead: rightPage, direction: direction, count: preloadLookahead)
        withAnimation(DragPhysics.commitSpring) {
            dragOffset = 0
            stripBrowse = 0
        }
    }

    /// Keeps the page of the next expected word on screen.
    private func followCursor(_ cursor: Int?) {
        guard settings.followCursor, let cursor, let tracking = recitationBar.tracking, tracking.phase == .tracking, dragOffset == 0 else { return }  // never mid-drag; off = the reader turns pages
        let database = RecitationResources.database()
        let page = database.slot(atFlatIndex: min(cursor, database.flatWords.count - 1)).page
        let target = singlePage ? page : oddPageAtOrBelow(page)
        if target == adjacentRightPage(after: rightPage) {
            commit(toward: .forward, width: containerWidth)
        } else if target != rightPage {
            show(rightPage: target)
        }
    }

    /// The eye reveals a spread's pages in reading order: the left page waits for the right one's reveal (nothing to wait for if the
    /// right page is already fully visible, as when reciting the left page).
    private func revealLeadIn(page: Int) -> Double {
        guard !singlePage, page == rightPage + 1 else { return 0 }
        return WordReveal.leadIn(precedingAheadCounts: [recitationBar.aheadCount(page: rightPage)])
    }

    /// Starts parsing the spread now on screen, ahead of anything mounted to be ready later, and the spreads
    /// either side at a lower priority.
    private func prefetchScenes() {
        PageScenes.cancel(except: Set(visibleRightPages.flatMap { [$0, $0 + 1] }))  // after a rapid jump the old spreads' queued parses are stale
        PageScenes.prefetch(singlePage ? [rightPage] : [rightPage, rightPage + 1])
        let near = [adjacentRightPage(before: rightPage), adjacentRightPage(after: rightPage)].compactMap { $0 }
        PageScenes.prefetch(near.flatMap { singlePage ? [$0] : [$0, $0 + 1] }, priority: .utility)
    }

    private func snapBack() {
        withAnimation(DragPhysics.snapBackSpring) {
            dragOffset = 0
        }
    }

    private func adjacentRightPage(after right: Int) -> Int? {
        let lastPage = singlePage ? store.pageCount : oddPageAtOrBelow(store.pageCount)
        let target = min(right + pageStep, lastPage)
        return target != right ? target : nil
    }

    private func adjacentRightPage(before right: Int) -> Int? {
        let target = max(right - pageStep, 1)
        return target != right ? target : nil
    }

    private func nextRightPage(_ right: Int) -> Int {
        adjacentRightPage(after: right) ?? right
    }
    private func previousRightPage(_ right: Int) -> Int {
        adjacentRightPage(before: right) ?? right
    }

    private var pageStep: Int { singlePage ? 1 : 2 }

    private func oddPageAtOrBelow(_ page: Int) -> Int {
        page % 2 == 0 ? page - 1 : page
    }

    /// The toast's button (#51): Privacy > Microphone in System Settings, or another go at starting.
    /// A retry waits for the previous session's flush: starting now would share its models (#60).
    private func retryBlocked(_ failure: StartFailure) -> Bool { recitationBar.isPreparing && failure.action == .tryAgain }

    private func actOn(_ failure: StartFailure) {
        recitationBar.startFailure = nil
        switch failure.action {
        case .openSystemSettings: MicAccess.openSettings()
        case .tryAgain: recitationBar.beginPreparing(); startReciting()
        case .retrySave: break  // the save toast calls the model itself
        case nil: break
        }
    }

    @ViewBuilder private var historyOverlay: some View {
        if let overlay = overlayRouter.current {
            OverlayHost(overlay: overlay, router: $overlayRouter, sideInset: showsBar && !PhoneLayout.isPhone ? PageFit.barClearance : 0, keyboardFocus: $overlayFocused, onStartReciting: startReciting,
                        pendingSession: recitationBar.pendingSession, canReciteAgain: canReciteAgain, onReciteAgain: reciteAgain)
                .transition(.opacity)
        }
    }

    private var canReciteAgain: Bool {
        !MicUse.shared.testBusy && !MicUse.shared.readingBusy && !recitationBar.isRecording && !recitationBar.isPreparing
    }

    private func reciteAgainMark(on page: Int) -> String? {
        guard page == rightPage || (!singlePage && page == rightPage + 1),
              let mark = recitationBar.reciteAgain?.mark, mark.page == page else { return nil }
        return mark.id
    }

    private func reciteAgain(firstFlat: Int) {
        guard canReciteAgain,
              let target = ReciteAgain.target(firstFlat: firstFlat, singlePage: singlePage, database: Self.database,
                                              endMarkID: PageMarkup.endMarkID) else { return }
        reviewPlayer?.close()
        reviewPlayer = nil
        overlayRouter.close()
        rightPage = target.rightPage
        prefetchScenes()
        registerVisit(rightPage)
        preload(ahead: rightPage, direction: .forward, count: preloadLookahead)
        recitationBar.isVisible = true
        recitationBar.beginPreparing(reciteAgain: target)
        startReciting()
    }

    /// Starts a session from the bar or from History's empty state.
    private func startReciting() {
        guard !MicUse.shared.testBusy else { recitationBar.failToStart(.testRunning); return }  // the Settings test has the microphone (#45)
        // QURAN_REPLAY_AUDIO=<file>[,speed]: replay a recording
        // instead of the mic (dev/testing).
        var audio: AudioSource = MicrophoneCapture()
        if let spec = ProcessInfo.processInfo.environment["QURAN_REPLAY_AUDIO"] {
            let parts = spec.split(separator: ",").map(String.init)
            if let file = try? FileAudioSource(url: URL(fileURLWithPath: parts[0]), speed: parts.count > 1 ? Double(parts[1]) ?? 1 : 1) {
                audio = file
            }
        }
        overlayRouter.close()  // reciting needs the page
        let session = RecitationSession(audio: audio, barState: recitationBar)
        let saving = savingModel
        let ticket = SaveTicket()
        saveTicket = ticket
        // Saved on the session's own thread, before the session counts as finished: quitting waits for it.
        session.onFinished = { finished in
            let outcome = SessionSaveOutcome.persist(finished, database: RecitationResources.database(), makeStore: SessionSaving.defaultStore,
                                                     discard: SessionSaving.defaultDiscard)
            Task { @MainActor in saving.present(outcome, ticket: ticket) }
        }
        session.onInterrupted = { [weak session] reason in   // weak: the session owns this closure
            Task { @MainActor in
                guard let session, recitationSession === session, recitationBar.isRecording else { return }
                recitationBar.done(stopReciting)
                recitationBar.interrupted(reason.failure)
            }
        }
        recitationSession = session
        session.start()
    }

    private func stopReciting() {
        MistakePopover.close()
        markToast = nil  // its Undo has nothing to act on until the save is done
        savingModel.begin(saveTicket)
        recitationSession?.stop()
        recitationSession = nil
    }

    private var canUseRecitationCommands: Bool {
        #if os(macOS)
        guard let hostWindow else { return false }
        return !onboarding.isOpen && hostWindow.attachedSheet == nil && !recitationBar.isPreparing
        #else
        return !onboarding.isOpen && !recitationBar.isPreparing
        #endif
    }

    private var canToggleRecitation: Bool { canUseRecitationCommands && !overlayRouter.isOpen && !MicUse.shared.testBusy }
    private var canShowHistory: Bool { canUseRecitationCommands && !recitationBar.isRecording }

    private func toggleRecitation() {
        guard canToggleRecitation else { return }
        if recitationBar.isRecording { recitationBar.done(stopReciting) }
        else { recitationBar.start(startReciting) }
    }

    private var recitationMenu: RecitationMenu {
        (
            isRecording: recitationBar.isRecording,
            toggle: canToggleRecitation ? { toggleRecitation() } : nil,
            history: canShowHistory ? { if canShowHistory { showHistory() } } : nil,
            pagesShown: showsStrip,
            pages: stripAllowed && canUseRecitationCommands ? { togglePages() } : nil
        )
    }

    /// Created on first use: it needs `recitationBar`, which a property initialiser cannot read.
    private var savingModel: SessionSaving {
        if let sessionSaving { return sessionSaving }
        let model = SessionSaving(state: recitationBar)
        sessionSaving = model
        return model
    }

    private func showHistory() {
        guard !recitationBar.isRecording else { return }  // a session needs the page
        overlayRouter.toggleHistory()
    }

    /// Opens the Settings scene (#42) and brings it forward. `openSettings` is the supported route; the old `showSettingsWindow:`
    /// selector no longer reaches it on recent macOS.
    @discardableResult private func openSettings() -> Bool {
        #if os(macOS)
        openSettingsAction()
        NSApp.activate(ignoringOtherApps: true)
        return true
        #elseif os(iOS)
        guard PhoneLayout.isPhone else { return false }
        showsSettings = true
        return true
        #else
        return false
        #endif
    }

    #if os(macOS)
    private func hasReadingFocus(in window: NSWindow) -> Bool {
        if readingControlFocused { return true }
        if BarShortcut.keepsSpace(window.firstResponder) { return true }
        // SwiftUI buttons and switches can keep the hosting view as first responder while exposing the focused control to AppKit.
        guard let element = NSApp.accessibilityApplicationFocusedUIElement() as? NSObject else { return false }
        let selector = NSSelectorFromString("accessibilityRole")
        guard element.responds(to: selector),
              let role = element.perform(selector)?.takeUnretainedValue() as? String else { return false }
        return [NSAccessibility.Role.button.rawValue, NSAccessibility.Role.checkBox.rawValue, "AXSwitch"].contains(role)
    }

    private func handleKeyDown(_ event: NSEvent) -> NSEvent? {
        guard let hostWindow, event.window === hostWindow else { return event }
        if event.keyCode == 49 {
            switch BarShortcut.space(modifiers: event.modifierFlags, canToggle: canToggleRecitation, popoverOpen: MistakePopover.isShown,
                                     hasFocus: hasReadingFocus(in: hostWindow), isRepeat: event.isARepeat) {
            case .passThrough: return event
            case .consume: return nil
            case .toggle: toggleRecitation(); return nil
            }
        }
        // Keep the physical-key fallback for Arabic layouts. Consuming Cmd+Y here prevents a second toggle by the menu.
        if let shortcut = BarShortcut(characters: event.charactersIgnoringModifiers, keyCode: event.keyCode, modifiers: event.modifierFlags) {
            if shortcut == .history && !canShowHistory { return event }
            let used = shortcut.perform(isRecording: recitationBar.isRecording, isPreparing: recitationBar.isPreparing,
                                        isRepeat: event.isARepeat, router: &overlayRouter, openSettings: openSettings)
            return used ? nil : event
        }
        // Esc steps an overlay back; page turns wait until it is closed.
        switch overlayRouter.route(keyCode: event.keyCode, inOurWindow: true) {
        case .passThrough: return event
        case .consumed: return nil
        case .page: break
        }
        if event.keyCode == OverlayRouter.escapeKeyCode, showsStrip {
            withAnimation(.easeOut(duration: 0.2)) { stripUp = false }
            return nil
        }
        if BarShortcut.isHint(characters: event.charactersIgnoringModifiers, keyCode: event.keyCode, modifiers: event.modifierFlags),
           recitationBar.isRecording {
            if let flat = recitationBar.hintPressed() { recitationSession?.hint(flat) }
            return nil
        }
        switch event.keyCode {
        case 123:  // left arrow -> forward in reading order (right-to-left)
            if adjacentRightPage(after: rightPage) != nil {
                commit(toward: .forward, width: containerWidth)
            }
            return nil
        case 124:  // right arrow -> backward in reading order
            if adjacentRightPage(before: rightPage) != nil {
                commit(toward: .backward, width: containerWidth)
            }
            return nil
        default:
            return event
        }
    }
    #endif
}

#if os(macOS)
/// Hands back the window a view lives in as soon as it has one (and nil if it leaves).
struct WindowReader: NSViewRepresentable {
    let onWindow: (NSWindow?) -> Void

    private final class Tracker: NSView {
        var onWindow: (NSWindow?) -> Void = { _ in }
        // Deferred: this fires during a SwiftUI update, and the callback writes @State.
        override func viewDidMoveToWindow() { DispatchQueue.main.async { [weak self] in self?.onWindow(self?.window) } }
    }

    func makeNSView(context: Context) -> NSView {
        let view = Tracker()
        view.onWindow = onWindow
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {}
}
#endif

#if DEBUG && os(macOS)
extension ContentView {
    /// QURAN_PAGE_BENCH=1 (see `PageBench`): relaxed turns, far jumps, then a held arrow key.
    func runPageBench() {
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(4))
            func visible() -> [Int] { singlePage ? [rightPage] : [rightPage, rightPage + 1] }
            func measure(_ kind: String, _ action: () -> Void) async -> PageBench.Result {
                let t0 = CACurrentMediaTime()
                action()
                var done = t0
                while true {
                    let times = visible().map { PageBench.drawn[$0] }
                    if !times.contains(where: { $0 == nil }) { done = times.compactMap { $0 }.max() ?? t0; break }
                    if CACurrentMediaTime() - t0 > 8 { done = t0 + 8; break }
                    try? await Task.sleep(for: .milliseconds(2))
                }
                return PageBench.Result(kind: kind, ms: max(0, done - t0) * 1000)
            }
            func jump(_ page: Int) {
                let target = singlePage ? page : oddPageAtOrBelow(page)
                guard target != rightPage else { return }
                rightPage = target; prefetchScenes(); registerVisit(target); preload(ahead: target, direction: .forward, count: preloadLookahead)
            }
            var out = "window \(Int(containerWidth)) wide, \(singlePage ? "single page" : "spread")\n"
            for (title, settle, forward) in [("relaxed (800 ms between actions)", 800, 20), ("held arrow (120 ms between turns)", 120, 25)] {
                var results: [PageBench.Result] = []
                jump(1); try? await Task.sleep(for: .seconds(2))
                if settle < 500, ProcessInfo.processInfo.environment["QURAN_PAGE_BENCH_SAMPLE"] == "1" {  // profile the held-arrow phase
                    let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/sample")
                    p.arguments = ["\(ProcessInfo.processInfo.processIdentifier)", "5", "-file", "/tmp/page-bench-sample.txt"]; try? p.run()
                }
                let gaps = await PageBench.withTicks {
                    for _ in 0..<forward { results.append(await measure("turn forward", { commit(toward: .forward, width: containerWidth) })); try? await Task.sleep(for: .milliseconds(settle)) }
                    for _ in 0..<forward { results.append(await measure("turn back", { commit(toward: .backward, width: containerWidth) })); try? await Task.sleep(for: .milliseconds(settle)) }
                    if settle > 500 {
                        for p in [301, 17, 604, 3, 415, 100, 521, 2, 250, 440] { results.append(await measure("far jump", { jump(p) })); try? await Task.sleep(for: .milliseconds(settle)) }
                    }
                }
                out += PageBench.summary(results, gaps: gaps, title: title)
            }
            try? out.write(toFile: "/tmp/page-bench.txt", atomically: true, encoding: .utf8)
        }
    }
}
#endif

#if os(iOS)
/// The red word's card on the phone: what the Mac shows in a popover.
struct PhoneMistake: Identifiable {
    let id = UUID()
    let info: MistakeInfo
    let actions: MistakeActions?
}
#endif
