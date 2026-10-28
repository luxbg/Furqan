import SwiftUI

/// Drives the real mushaf UI through `TrackState` by hand - no
/// mic, no ASR. Toggled with ⌥⌘D from `ContentView`.
struct RecitationDebugPanel: View {
    let progress: RecitationProgress
    let rightPage: Int
    let onPageJump: (Int) -> Void
    let onClose: () -> Void

    @State private var database: QuranDatabase?
    @State private var state = TrackState()
    @State private var textIndex: QuranTextIndex?
    @State private var status = "not locked"

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Recitation debug").font(.headline)
                Spacer()
                Button("Close", action: onClose)
            }
            Text(status).font(.caption.monospaced()).foregroundStyle(.secondary)
            HStack {
                Button("Lock @ page") { lock() }
                Button("Next word") { say(correct: 1) }
                Button("+5") { say(correct: 5) }
                Button("Ayah") { sayAyah() }
            }
            HStack {
                Button("Wrong word") { saySlip(.wrong) }
                Button("Tashkeel slip") { saySlip(.tashkeel) }
                Button("Skip one") { saySkip() }
                Button("Back 3") { sayBack(3) }
            }
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .padding(12)
        .frame(width: 360)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .onAppear { progress.beginSession() }
        .onDisappear { progress.endSession() }
    }

    private enum Slip { case wrong, tashkeel }

    private func db() -> QuranDatabase {
        if let database { return database }
        let loaded = QuranDatabase()
        database = loaded
        return loaded
    }

    private func lock() {
        let db = db()
        let page = rightPage
        guard let ayah = (db.ayahIndicesByPage[page] ?? db.ayahIndicesByPage[page + 1])?.first else { return }
        state = TrackState()
        state.lock(at: db.flatStart(ofAyahIndex: ayah))
        refresh()
    }

    private func observed(_ range: Range<Int>) -> [ObservedWord] {
        let flat = db().flatWords
        return range.filter { flat.indices.contains($0) }.map {
            ObservedWord(skeleton: flat[$0].skeleton, tashkeel: flat[$0].groundTruth)
        }
    }

    private func feed(_ words: [ObservedWord]) {
        let flat = db().flatWords
        let index = textIndex ?? QuranTextIndex(flat: flat)
        textIndex = index
        var (i, steps) = (0, 0)
        while i < words.count, steps < 1_000, case .move(let move) = state.decide(words, at: i, end: true, flat: flat, index: index) {
            i += state.apply(move, flat: flat)
            steps += 1
        }
        refresh()
    }

    private func say(correct n: Int) { feed(observed(state.cursor..<(state.cursor + n))) }

    private func sayAyah() {
        let flat = db().flatWords
        guard flat.indices.contains(state.cursor) else { return }
        let ayah = flat[state.cursor].ayahIndex
        let end = db().flatStart(ofAyahIndex: ayah) + db().ayahs[ayah].groundTruthWords.count
        feed(observed(state.cursor..<max(end, state.cursor + 1)))
    }

    private func saySlip(_ slip: Slip) {
        let flat = db().flatWords
        guard flat.indices.contains(state.cursor) else { return }
        let w = flat[state.cursor]
        switch slip {
        case .wrong: feed([ObservedWord(skeleton: w.skeleton + "ن", tashkeel: w.skeleton + "ن")])
        case .tashkeel:
            let wrong = w.groundTruth.replacingOccurrences(of: "\u{064E}", with: "\u{064F}")
            feed([ObservedWord(skeleton: w.skeleton, tashkeel: wrong == w.groundTruth ? w.groundTruth + "\u{064B}" : wrong)])
        }
    }

    private func saySkip() { feed(observed((state.cursor + 1)..<(state.cursor + 2))) }

    private func sayBack(_ n: Int) {
        let from = max(state.start, state.cursor - n)
        feed(observed(from..<(from + n + 1)))
    }

    private func refresh() {
        let db = db()
        let snapshot = RecitationProgressTracker.snapshot(state: state, database: db)
        progress.apply(snapshot)
        if let page = snapshot.activePage { onPageJump(page) }
        var line = "S=\(state.start) c=\(state.cursor) F=\(state.frontier)"
        if let halt = state.halt { line += "  HALT(\(halt))" }
        status = line
    }
}
