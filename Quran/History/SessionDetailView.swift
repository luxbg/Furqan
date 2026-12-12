import SwiftUI

/// Every string of the Session detail screen that is not built from the History row text: the language's own bundle, so both languages
/// are testable. No Quran text is here; the Quran text is drawn from the page SVGs.
nonisolated struct SessionDetailText {
    var language: AppLanguage
    func s(_ key: String.LocalizationValue) -> String { String(localized: key, bundle: language.bundle, locale: language.locale) }

    /// Every key the screen looks up, for the translation test.
    static let keys: [String.LocalizationValue] = [
        "Back to page", "Recite again", "Mistakes", "Marked correct", "Words", "Mistakes by verse", "You said", "Nothing", "Another word",
        "Other vowel marks", "No mistakes in this session", "Every word matched the page.", "Saved without audio",
        "Playback and “Hear it” are off. The score and mistakes are kept.",
        "Delete session", "Delete this session?", "Delete", "Cancel", "OK", "The score and mistakes will be removed. This can’t be undone.", "The score, mistakes and recording will be removed. This can’t be undone.", "This session could not be deleted.", "Playback controls", "Play", "Pause", "Playback speed", "Previous mistake", "Next mistake", "Position in the recording",
        "Hear it", "This recording could not be played.", "I said it right", "Undo", "This session could not be opened.", "Wrong word", "Skipped", "Vowel marks",
    ]

    func reason(_ r: MistakeInfo.Reason) -> String { s(String.LocalizationValue(r.key)) }

    func recordingBannerTitle(hasAudioPath: Bool) -> String {
        hasAudioPath ? s("This recording could not be played.") : s("Saved without audio")
    }
}

/// Session detail (#37, variant C): one column. Score, counts, the mistakes grouped by verse (the verse as the page draws it, red words
/// marked), then the page.
struct SessionDetailScreen: View {
    let router: Binding<OverlayRouter>
    let titleFocused: AccessibilityFocusState<Bool>.Binding
    let store: SessionStore?
    let id: Int64
    /// Opened from History (back goes there) or from the After Done link (back goes to the page).
    let fromHistory: Bool
    let canReciteAgain: Bool
    let onReciteAgain: (Int) -> Void

    @Environment(\.locale) private var envLocale
    @State private var record: SessionRecord?
    @State private var loaded = false
    @State private var confirmDelete = false
    @State private var deleteFailed = false
    @Environment(RecitationBarState.self) private var readingBar: RecitationBarState?
    @State private var playbackFailed = false
    /// The word just marked correct: the toast with Undo shows until it is undone, replaced, or a few seconds pass.
    @State private var toast: Int?
    /// nil = no recording, or the file is gone: playback and "Hear it" are then hidden.
    @State private var player: SessionPlayer?

    private static let database = RecitationResources.database()

    private var language: AppLanguage { envLocale.language.languageCode?.identifier == "ar" ? .arabic : .english }
    private var history: HistoryText { HistoryText(language: language, digits: AppSettings.shared.digitStyle) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                backButton
                Spacer(minLength: 12)
                if record != nil {
                    Button(role: .destructive) { confirmDelete = true } label: {
                        Text("Delete session").font(.system(size: 13)).foregroundStyle(Theme.bad).padding(.horizontal, 14).frame(minHeight: 36)
                    }
                    .buttonStyle(.plain)
                }
                RoundIconButton(systemImage: "xmark", label: "Close", style: .plain) { router.wrappedValue.close() }
            }
            if let record {
                content(record)
            } else if loaded {
                Text("This session could not be opened.").font(.system(size: 15)).foregroundStyle(Theme.textSecondary)
                    .accessibilityAddTraits(.isHeader).accessibilityFocused(titleFocused)
                    .frame(maxWidth: .infinity).padding(.top, 60)
            }
        }
        .environment(\.locale, history.locale)
        .onDisappear { player?.close() }
        .onChange(of: MicUse.shared.testBusy) { _, busy in if busy { player?.pause() } }
        .alert("Delete this session?", isPresented: $confirmDelete) {
            Button("Delete", role: .destructive) { deleteSession() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(record?.audioPath == nil ? "The score and mistakes will be removed. This can’t be undone." : "The score, mistakes and recording will be removed. This can’t be undone.")
        }
        .alert("This session could not be deleted.", isPresented: $deleteFailed) { Button("OK", role: .cancel) {} }
        .alert("This recording could not be played.", isPresented: $playbackFailed) { Button("OK", role: .cancel) {} }
        .task(id: "\(id)-\(store != nil)") {
            player?.close()
            player = nil
            record = try? store?.session(id: id)
            loaded = true
            if let record, let path = record.audioPath {
                let plan = PlaybackPlan(record: record, database: Self.database)
                #if DEBUG
                // Review screenshots: a silent clip in this folder stands in for the real recordings.
                if let dir = ProcessInfo.processInfo.environment["QURAN_FIXTURE_AUDIO_DIR"] { player = SessionPlayer.open(audioPath: path, plan: plan, folder: URL(fileURLWithPath: dir)) } else { player = SessionPlayer.open(audioPath: path, plan: plan) }
                #else
                player = SessionPlayer.open(audioPath: path, plan: plan)
                #endif
                player?.readingBar = readingBar
            }
            #if DEBUG
            if let n = ProcessInfo.processInfo.environment["QURAN_SESSION_MARK"].flatMap(Int.init), let record {  // review screenshots: marks the n-th mistake
                let flats = record.mistakes.map(\.flat).sorted()
                if flats.indices.contains(n) { mark(flats[n], true) }
            }
            if ProcessInfo.processInfo.environment["QURAN_SESSION_DELETE"] == "confirm", record != nil { confirmDelete = true }  // review screenshots
            #endif
            #if DEBUG
            // Review screenshots: QURAN_SESSION_HEAR=n plays the n-th mistake (a silent clip) once the screen is up.
            if let n = ProcessInfo.processInfo.environment["QURAN_SESSION_HEAR"].flatMap(Int.init), let record, let player {
                let flats = record.mistakes.map(\.flat).sorted()
                if flats.indices.contains(n) { try? await Task.sleep(for: .seconds(1)); player.hear(flat: flats[n]) }
            }
            #endif
            if let record { let detail = SessionDetail(record: record, database: Self.database); Task.detached(priority: .userInitiated) { Self.warm(detail) } }
        }
    }

    /// "I said it right" / Undo (#66): stores the override and reloads the record with the updated score.
    private func mark(_ flat: Int, _ marked: Bool) {
        guard let store else { return }
        guard (try? store.setMarked(sessionID: id, flat: flat, marked)) != nil else { return }
        NotificationCenter.default.post(name: .sessionMarksChanged, object: nil)
        record = try? store.session(id: id)
        if let record { player?.plan = PlaybackPlan(record: record, database: Self.database) }
        toast = marked ? flat : nil
        if marked { AccessibilityNotification.Announcement(SessionDetailText(language: language).s("Marked correct")).post() }
    }

    private var undoToast: some View {
        HStack(spacing: 10) {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.good).accessibilityHidden(true)
            Text("Marked correct").font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text)
            Spacer(minLength: 8)
            Button { if let f = toast { mark(f, false) } } label: { Text("Undo").font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.link).padding(.horizontal, 8).frame(minHeight: 36) }
                .buttonStyle(.plain)
        }
        .padding(.horizontal, 14).frame(minHeight: 48)
        .background(RoundedRectangle(cornerRadius: 12).fill(Theme.raised))
        .frame(maxWidth: 640).frame(maxWidth: .infinity).padding(.top, 10)
        .accessibilityElement(children: .contain)
        .task(id: toast) { try? await Task.sleep(for: .seconds(6)); toast = nil }
    }

    /// Removes the row and its recording, then goes back (History reads the store again when it appears, so the list is up to date).
    private func deleteSession() {
        guard let store else { return }
        player?.close()
        do {
            let folder = record?.audioPath == nil ? nil : try RecordingStore.path(base: nil)
            try SessionDeletion.delete(id: id, store: store, folder: folder)
            router.wrappedValue.back()
        }
        catch { deleteFailed = true }
    }

    private var backButton: some View {
        Button { router.wrappedValue.back() } label: {
            Label(fromHistory ? "History" : "Back to page", systemImage: "chevron.backward").font(.footnote).foregroundStyle(Theme.textSecondary)
                .frame(minHeight: 44)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(fromHistory ? "Back to history" : "Back to page"))
    }

    // MARK: Content

    @ViewBuilder private func content(_ record: SessionRecord) -> some View {
        let detail = SessionDetail(record: record, database: Self.database)
        let row = HistoryRow(SessionListItem(record: record, mistakeCount: detail.open), locate: Self.locate)
        let t = history
        VStack(spacing: 0) {
            ScrollView {
                // Lazy: verse cards are built only as they scroll into view.
                LazyVStack(alignment: .leading, spacing: 18) {
                    header(record, row: row, detail: detail, t: t)
                    tiles(detail)
                    if player == nil { recordingBanner(hasAudioPath: detail.hasRecording) }
                    if detail.isEmpty {
                        emptyState
                    } else {
                        sectionLabel("Mistakes by verse")
                        ForEach(detail.groups) { group in groupCard(group, detail: detail) }
                    }
                    transcriptSection(detail)
                }
                .frame(maxWidth: 640)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
            }
            #if DEBUG
            .onAppear {
                let mode = ProcessInfo.processInfo.environment["QURAN_SESSION_SCROLL"]
                #if os(macOS)
                if mode == "bench" { DispatchQueue.main.asyncAfter(deadline: .now() + 4) { SessionScrollBench.run() } }
                if mode == "bottom" { DispatchQueue.main.asyncAfter(deadline: .now() + 3) { SessionScrollBench.bottom() } }
                #endif
            }
            #endif
            if toast != nil { undoToast }
            if let player {
                PlaybackDock(player: player, history: t, database: Self.database)
                    .frame(maxWidth: 640).frame(maxWidth: .infinity).padding(.top, 14).padding(.bottom, 4)
            }
        }
    }

    private static func locate(_ flat: Int) -> VersePosition {
        let words = database.flatWords
        let w = words[min(max(flat, 0), words.count - 1)]
        return VersePosition(surah: w.surah, ayah: w.ayahNumber)
    }

    private func header(_ record: SessionRecord, row: HistoryRow, detail: SessionDetail, t: HistoryText) -> some View {
        let now = Date()
        let when = t.dayTitle(record.date, now: now).title + ", " + t.time(record.date)
        let sub = [t.translation(row), t.verses(row)].compactMap { $0 }.joined(separator: " · ")
        let title = HStack(spacing: 18) {
            ScoreRing(percent: detail.percent)
            VStack(alignment: .leading, spacing: 3) {
                Text(t.name(row)).font(.system(size: 34, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(2).minimumScaleFactor(0.6)
                    .accessibilityAddTraits(.isHeader).accessibilityFocused(titleFocused)
                Text(sub).font(.system(size: 15)).foregroundStyle(Theme.text).lineLimit(2)
                Text(when + " · " + t.pages(row)).font(.system(size: 13)).foregroundStyle(Theme.textSecondary)
            }
        }
        .accessibilityElement(children: .combine)
        let button = GoldPillButton(label: "Recite again", systemImage: "arrow.counterclockwise") {
            guard canReciteAgain else { return }
            player?.close()
            onReciteAgain(record.firstFlat)
        }
        .disabled(!canReciteAgain)

        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 18) {
                title
                button
            }
            VStack(alignment: .leading, spacing: 12) {
                title
                button
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func tiles(_ d: SessionDetail) -> some View {
        HStack(spacing: 10) {
            tile(d.open, "Mistakes", color: d.open == 0 ? Theme.good : Theme.bad)
            tile(d.markedCorrect, "Marked correct", color: Theme.good)
            tile(d.words, "Words", color: Theme.text)
        }
    }

    private func tile(_ n: Int, _ label: LocalizedStringKey, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("\(n)").font(.system(size: 24, weight: .semibold)).monospacedDigit().foregroundStyle(color)
            Text(label).font(.system(size: 12)).foregroundStyle(Theme.textSecondary).lineLimit(2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14).padding(.vertical, 12)
        .background(RoundedRectangle(cornerRadius: Theme.cardRadius).fill(Theme.surface))
        .overlay(RoundedRectangle(cornerRadius: Theme.cardRadius).strokeBorder(Theme.raised))
        .accessibilityElement(children: .combine)
    }

    private func recordingBanner(hasAudioPath: Bool) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "speaker.slash").foregroundStyle(Theme.warning).padding(.top, 2).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(SessionDetailText(language: language).recordingBannerTitle(hasAudioPath: hasAudioPath))
                    .font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.warning)
                Text("Playback and “Hear it” are off. The score and mistakes are kept.")
                    .font(.system(size: 13)).foregroundStyle(Theme.textSecondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(Theme.warning.opacity(0.1)))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.warning.opacity(0.35)))
        .accessibilityElement(children: .combine)
    }

    private var emptyState: some View {
        VStack(spacing: 6) {
            Image(systemName: "checkmark").font(.system(size: 24, weight: .semibold)).foregroundStyle(Theme.good).accessibilityHidden(true)
            Text("No mistakes in this session").font(.system(size: 16, weight: .semibold)).foregroundStyle(Theme.good)
            Text("Every word matched the page.").font(.system(size: 14)).foregroundStyle(Theme.textSecondary)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 28)
        .overlay(RoundedRectangle(cornerRadius: Theme.cardRadius).strokeBorder(Theme.line, style: StrokeStyle(lineWidth: 1, dash: [4, 4])))
        .accessibilityElement(children: .combine)
    }

    private func sectionLabel(_ key: LocalizedStringKey) -> some View {
        Text(key).font(.system(size: 11, weight: .semibold)).tracking(language == .arabic ? 0 : 1).textCase(language == .arabic ? nil : .uppercase)
            .foregroundStyle(Theme.textSecondary).padding(.top, 4).accessibilityAddTraits(.isHeader)
    }

    // MARK: Transcript

    @ViewBuilder private func transcriptSection(_ d: SessionDetail) -> some View {
        sectionLabel("Transcript")
        if d.transcript.isEmpty {
            Text("No transcript saved for this session").font(.system(size: 13)).foregroundStyle(Theme.textSecondary)
        } else {
            Text("What the model heard, in order").font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
            FlowLayout(spacing: 8) {
                ForEach(d.transcript) { w in
                    let color = w.tone == .matched ? Theme.text : w.tone == .wrong ? Theme.bad : Theme.textSecondary
                    let word = Text(w.text).font(.custom(MistakePopover.uthmaniFontName, size: 22)).foregroundStyle(color)
                    if let t = w.audioOffset, let player {
                        Button { player.seek(to: t); if !player.isPlaying { player.toggle() } } label: { word }.buttonStyle(.plain)
                    } else { word }
                }
            }
        }
    }

    // MARK: Verse groups

    private func groupCard(_ group: SessionDetail.Group, detail: SessionDetail) -> some View {
        let t = history
        let refs = Self.verseRefs(group, playing: playingFlat(in: group))
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text("Verse \(t.num(group.ayah))").font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text)
                Text("\(group.mistakes.count) mistakes").font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
            Divider().overlay(Theme.raised)
            GlyphText(refs: refs, px: 38, accessibilityText: "")
                .padding(.horizontal, 14).padding(.vertical, 12)
                .frame(maxWidth: .infinity).background(Theme.background.opacity(0.6))
                .accessibilityLabel(Text("Verse \(t.num(group.ayah))"))
            ForEach(group.mistakes) { m in
                Divider().overlay(Theme.raised)
                mistakeRow(m, detail: detail)
            }
        }
        .background(RoundedRectangle(cornerRadius: Theme.cardRadius).fill(Theme.surface))
        .clipShape(RoundedRectangle(cornerRadius: Theme.cardRadius))
        .overlay(RoundedRectangle(cornerRadius: Theme.cardRadius).strokeBorder(Theme.raised))
    }

    /// The glyphs of a group's verse: its words, then the verse-end mark if the page draws it.
    private static func verseRefs(_ group: SessionDetail.Group, playing: Int? = nil) -> [GlyphRef] {
        var tones = GlyphPicker.tones(group.mistakes)
        if let playing { tones[playing] = .playing }
        var refs = GlyphPicker.verse(surah: group.surah, ayah: group.ayah, tones: tones, database: database)
        if let page = database.ayahs.first(where: { $0.surah == group.surah && $0.ayahNumber == group.ayah })?.endPage,
           let mark = PageMarkup.endMarkID(surah: group.surah, ayah: group.ayah, page: page) { refs.append(GlyphRef(page: page, id: mark)) }
        return refs
    }

    /// Parses every page the screen draws glyphs from, in order of appearance, off the main thread, before the first scroll reaches them.
    private static func warm(_ detail: SessionDetail) {
        var pages: [Int] = []
        for group in detail.groups {
            var refs = verseRefs(group)
            for m in group.mistakes {
                refs += GlyphPicker.word(flat: m.flat, tone: .normal, database: database)
                if let h = m.heardFlat { refs += GlyphPicker.word(flat: h, tone: .red, database: database) }
            }
            for r in refs where !pages.contains(r.page) { pages.append(r.page) }
        }
        GlyphShapes.warm(pages: pages)
    }

    /// The word being played, when it is in this verse.
    private func playingFlat(in group: SessionDetail.Group) -> Int? {
        guard let f = player?.playingFlat, Self.database.flatWords.indices.contains(f) else { return nil }
        let w = Self.database.flatWords[f]
        return w.surah == group.surah && w.ayahNumber == group.ayah ? f : nil
    }

    private func mistakeRow(_ m: SessionDetail.Mistake, detail: SessionDetail) -> some View {
        let tone: GlyphTone = m.markedCorrect ? .fixed : m.reason == .hinted ? .hinted : .red
        let word = Self.database.flatWords[m.flat].rawWord
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(SessionDetailText(language: language).reason(m.reason)).font(.system(size: 12)).foregroundStyle(Theme.icon)
                    .padding(.horizontal, 10).frame(height: 24).background(Capsule().fill(Theme.raised))
                    .accessibilityHidden(m.markedCorrect)  // a marked word is no longer a mistake: VoiceOver says "Marked correct", not the reason
                if m.markedCorrect { Text("Marked correct").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.good) }
            }
            HStack(spacing: 12) {
                GlyphText(refs: GlyphPicker.word(flat: m.flat, tone: player?.isPlaying == true && player?.playingFlat == m.flat ? .playing : m.markedCorrect ? .fixed : .normal, database: Self.database), px: 48, wraps: false, accessibilityText: word)
                Text("You said").font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                heard(m, tone: tone)
                Spacer(minLength: 0)
            }
            actions(m)
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private func heard(_ m: SessionDetail.Mistake, tone: GlyphTone) -> some View {
        if let h = m.heardFlat {
            GlyphText(refs: GlyphPicker.word(flat: h, tone: .red, database: Self.database), px: 48, wraps: false, accessibilityText: Self.database.flatWords[h].rawWord)
        } else {
            let key: LocalizedStringKey = m.reason == .skipped || m.reason == .hinted ? "Nothing" : m.reason == .vowelMarks ? "Other vowel marks" : "Another word"
            Text(key).font(.system(size: 14)).foregroundStyle(Theme.textSecondary)
        }
    }

    /// "Hear it" plays the word from a few words before it.
    private func actions(_ m: SessionDetail.Mistake) -> some View {
        HStack(spacing: 8) {
            if let player, player.plan.start(of: m.flat) != nil {
                Button { if player.hear(flat: m.flat) == .unplayable { playbackFailed = true } } label: {  // refused: the toast says why
                    HStack(spacing: 6) {
                        Image(systemName: "play.fill").font(.system(size: 10))
                        Text("Hear it").font(.system(size: 13))
                    }
                    .foregroundStyle(Theme.text).padding(.horizontal, 12).frame(height: 34)
                    .overlay(Capsule().strokeBorder(Theme.line))
                }
                .buttonStyle(.plain)
            }
            if m.markedCorrect {
                Button { mark(m.flat, false) } label: { Text("Undo").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.link).padding(.horizontal, 8).frame(height: 34) }
                    .buttonStyle(.plain)
            } else if m.reason != .hinted {  // a hint was asked for, so there is nothing to mark as said right
                Button { mark(m.flat, true) } label: {
                    Text("I said it right").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.good).padding(.horizontal, 12).frame(height: 34)
                        .overlay(Capsule().strokeBorder(Theme.line))
                }
                .buttonStyle(.plain)
            }
            Spacer(minLength: 0)
        }
    }
}

/// The score as a ring, its colour from the app's score scale; the number is inside, so colour is never the only cue.
struct ScoreRing: View {
    var percent: Int

    var body: some View {
        ZStack {
            Circle().stroke(Theme.raised, lineWidth: 7).padding(3.5)
            Circle().trim(from: 0, to: CGFloat(min(max(percent, 0), 100)) / 100)
                .stroke(ScoreCircle.color(percent: percent), style: StrokeStyle(lineWidth: 7, lineCap: .round))
                .rotationEffect(.degrees(-90)).padding(3.5)
            Text(Double(percent) / 100, format: .percent).font(.system(size: 20, weight: .semibold)).monospacedDigit()
                .foregroundStyle(ScoreCircle.color(percent: percent)).minimumScaleFactor(0.7)
        }
        .frame(width: 96, height: 96)
        .environment(\.layoutDirection, .leftToRight)  // a ring fills clockwise in every language, like a clock
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Score \(percent) percent"))
    }
}

/// Wraps its children into rows starting at the right edge (Arabic reading order). The direction is fixed here, not read from the
/// environment, so the app language cannot flip it.
struct FlowLayout: Layout {
    var spacing: CGFloat
    /// Top-left origin of each size, first item rightmost, rows flowing down.
    static func origins(_ sizes: [CGSize], width: CGFloat, spacing: CGFloat) -> (points: [CGPoint], height: CGFloat) {
        var x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0, pts: [CGPoint] = []
        for s in sizes {
            if x > 0, x + s.width > width { x = 0; y += row + spacing; row = 0 }
            pts.append(CGPoint(x: width - x - s.width, y: y)); x += s.width + spacing; row = max(row, s.height)
        }
        return (pts, y + row)
    }
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let w = proposal.width ?? 0
        return CGSize(width: w, height: Self.origins(subviews.map { $0.sizeThatFits(.unspecified) }, width: w, spacing: spacing).height)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let p = Self.origins(subviews.map { $0.sizeThatFits(.unspecified) }, width: bounds.width, spacing: spacing).points
        for (v, o) in zip(subviews, p) { v.place(at: CGPoint(x: bounds.minX + o.x, y: bounds.minY + o.y), proposal: .unspecified) }
    }
}
