import SwiftUI
import AVFoundation
import Foundation

/// Where things are in a session's recording (#38), worked out from the record alone. Times are seconds from the recording's
/// start (`WordResult.audioOffset`, approximate). Pure: no player, no clock shown anywhere, only positions.
nonisolated struct PlaybackPlan: Equatable {
    struct Mark: Equatable { var flat: Int; var time: Double }
    struct VerseMark: Equatable { var ayah: Int; var time: Double }
    /// "Hear it" and the mistake jumps start this many recited words before the mistake (fewer if there are not that many).
    static let wordsBefore = 3
    /// Offsets are the ASR's word starts, in 0.3 s steps and late: on real recordings, after a pause, median 0.3 s behind
    /// the voice, 3 in 4 within 0.45 s. Starting this much earlier catches that first word's onset.
    static let lead = 0.5

    /// Every timed word, by time.
    let words: [Mark]
    /// Red words (not marked correct) with a time, by time.
    let ticks: [Mark]
    /// The first timed word of each verse, by time.
    let verses: [VerseMark]
    /// The distinct times a word was heard at, ascending. Skipped and hint-shown words are left out (their time is not their
    /// speech), and words stamped together count once. A repeat keeps only its first time, so it just lengthens the lead-in.
    private let heard: [Double]
    /// Where each tick's playback starts, ascending.
    private let starts: [Double]

    init(record: SessionRecord, database: QuranDatabase) {
        var at: [Int: Double] = [:]
        for m in record.mistakes { if let t = m.audioOffset { at[m.flat] = t } }
        for w in record.words { if let t = w.audioOffset { at[w.flat] = t } }
        words = at.map { Mark(flat: $0.key, time: $0.value) }.sorted { ($0.time, $0.flat) < ($1.time, $1.flat) }
        let marked = Set(record.words.filter(\.markedCorrect).map(\.flat)), red = Set(record.mistakes.map(\.flat))
        ticks = words.filter { red.contains($0.flat) && !marked.contains($0.flat) }
        let unheard = Set(record.mistakes.filter { $0.type == .skipped || $0.type == .revealed }.map(\.flat))
        let heard = Set(words.filter { !unheard.contains($0.flat) }.map(\.time)).sorted()
        self.heard = heard
        starts = ticks.map { Self.start(before: $0.time, heard: heard) }
        var seen = Set<Int>(), verses: [VerseMark] = []
        for m in words where database.flatWords.indices.contains(m.flat) {
            let a = database.flatWords[m.flat]
            if seen.insert(a.surah * 1000 + a.ayahNumber).inserted { verses.append(VerseMark(ayah: a.ayahNumber, time: m.time)) }
        }
        self.verses = verses
    }

    /// The word being said at `t`: the last one committed at or before it.
    func flat(at t: Double) -> Int? { words.last { $0.time <= t }?.flat }

    /// Where playback of the word `flat` starts; nil when it has no time.
    func start(of flat: Int) -> Double? { words.first { $0.flat == flat }.map { Self.start(before: $0.time, heard: heard) } }

    private static func start(before time: Double, heard: [Double]) -> Double {
        max(0, (heard.filter { $0 < time }.suffix(wordsBefore).first ?? time) - lead)
    }

    /// Where a "Hear it" for `flat` stops: just after the next later time (a skipped word shares its time with the word that
    /// exposed it). nil = play on (last word).
    func stop(after flat: Int) -> Double? {
        guard let t = words.first(where: { $0.flat == flat })?.time else { return nil }
        return words.first { $0.time > t }.map { $0.time + 0.3 }
    }

    /// The first upcoming tick after the playhead and any mistake already jumped to.
    func nextMistake(after t: Double, afterFlat flat: Int? = nil) -> (flat: Int, start: Double)? {
        let jumped = ticks.firstIndex { $0.flat == flat }
        guard let i = ticks.indices.first(where: { $0 > (jumped ?? -1) && ticks[$0].time > t }) else { return nil }
        return (ticks[i].flat, starts[i])
    }

    /// The current mistake's start once more than a second past it, else the one before it, or nil. Close mistakes have starts
    /// under a second apart, so none is stepped over.
    func previousMistake(before t: Double) -> (flat: Int, start: Double)? {
        guard let current = starts.lastIndex(where: { $0 <= t + 0.05 }) else { return nil }
        let start = starts[current]
        let target = t - start > 1 ? current : starts.lastIndex { $0 < start - 0.05 }
        return target.map { (ticks[$0].flat, starts[$0]) }
    }

    /// Verse of the word at `t`, for the scrubber's spoken value.
    func ayah(at t: Double, database: QuranDatabase) -> Int? {
        flat(at: t).flatMap { database.flatWords.indices.contains($0) ? database.flatWords[$0].ayahNumber : nil }
    }

    /// Verse labels that fit under a scrubber `duration` long: each at least `minGap` (a fraction of the width) after the last.
    func labels(duration: Double, minGap: Double = 0.2) -> [(ayah: Int, fraction: Double)] {
        guard duration > 0 else { return [] }
        var out: [(ayah: Int, fraction: Double)] = []
        for v in verses {
            let f = min(v.time / duration, 1)
            if out.last.map({ f - $0.fraction >= minGap }) ?? true { out.append((v.ayah, f)) }
        }
        return out
    }
}

/// What the player needs of an audio clip; `AVAudioPlayer` is one, tests use a fake.
protocol ClipPlaying: AnyObject {
    var currentTime: TimeInterval { get set }
    var duration: TimeInterval { get }
    var rate: Float { get set }
    @discardableResult func play() -> Bool
    func pause()
    func stop()
}
extension AVAudioPlayer: ClipPlaying {}

/// Plays a session's recording (#38): play/pause, seek, speed, jump between mistakes, "Hear it" for one word.
@MainActor @Observable
final class SessionPlayer: NSObject, AVAudioPlayerDelegate {
    static let speeds: [Float] = [0.75, 1, 1.25, 1.5]

    /// Rebuilt from the record when words are marked correct or unmarked (#66), so the mistake jumps and ticks follow.
    var plan: PlaybackPlan
    private(set) var isPlaying = false
    /// Seconds into the recording. Never shown as a clock.
    private(set) var position = 0.0
    private(set) var speed: Float = 1
    /// The word at the playhead, once it has moved.
    private(set) var playingFlat: Int?
    private var jumpedMistakeFlat: Int?
    var duration: Double { clip.duration }

    @ObservationIgnored private let clip: ClipPlaying
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var stopAt: Double?

    init(plan: PlaybackPlan, clip: ClipPlaying) { self.plan = plan; self.clip = clip }

    /// nil when the file cannot be read (deleted, renamed, corrupt): the screen then shows no playback.
    static func open(audioPath: String, plan: PlaybackPlan, folder: URL? = try? RecordingStore.existingFolder()) -> SessionPlayer? {
        guard let folder, let url = try? RecordingStore.resolve(audioPath, in: folder), let p = try? AVAudioPlayer(contentsOf: url), p.duration > 0 else { return nil }
        p.enableRate = true
        let s = SessionPlayer(plan: plan, clip: p)
        p.delegate = s
        return s
    }

    func toggle() {
        if isPlaying { pause(); return }
        if position >= duration - 0.05 { seek(to: 0) }
        stopAt = nil
        resume()
    }

    func seek(to t: Double) {
        jumpedMistakeFlat = nil
        position = min(max(t, 0), duration)
        clip.currentTime = position
        playingFlat = plan.flat(at: position)
    }

    private var nextTarget: (flat: Int, start: Double)? {
        plan.nextMistake(after: position, afterFlat: jumpedMistakeFlat)
    }
    var hasNext: Bool { nextTarget != nil }
    var hasPrevious: Bool { plan.previousMistake(before: position) != nil }
    func next() { if let target = nextTarget { jump(target) } }
    func previous() { if let target = plan.previousMistake(before: position) { jump(target) } }

    /// "Hear it": from just before the word, to just after it. False when the word has no time.
    @discardableResult func hear(flat: Int) -> Bool {
        guard let t = plan.start(of: flat) else { return false }
        seek(to: t)
        stopAt = plan.stop(after: flat)
        return resume()
    }

    func cycleSpeed() {
        speed = Self.speeds[((Self.speeds.firstIndex(of: speed) ?? 1) + 1) % Self.speeds.count]
        clip.rate = speed
    }

    func pause() { clip.pause(); isPlaying = false; timer?.invalidate(); timer = nil }

    /// Stops and lets go of the timer; call when the screen goes away.
    func close() { pause(); clip.stop(); stopAt = nil; playingFlat = nil }

    /// Reads the clip's position: moves the underline, ends a "Hear it" after its word. Runs on a timer while playing.
    func tick() {
        position = clip.currentTime
        playingFlat = plan.flat(at: position)
        if let stopAt, position >= stopAt { self.stopAt = nil; pause() }
    }

    private func jump(_ target: (flat: Int, start: Double)) {
        stopAt = nil
        seek(to: target.start)
        jumpedMistakeFlat = target.flat
        if !isPlaying { resume() }
    }

    @discardableResult private func resume() -> Bool {
        clip.rate = speed
        guard clip.play() else { return false }
        isPlaying = true
        timer?.invalidate()
        let t = Timer(timeInterval: 1.0 / 20, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        RunLoop.main.add(t, forMode: .common)  // .common: keeps ticking while the list scrolls
        timer = t
        return true
    }

    /// Spoken (no new visuals) when a recording cannot be played: "Hear it" has nothing to show for it otherwise.
    static func announceUnplayable() {
        AccessibilityNotification.Announcement(String(localized: "This recording could not be played.", bundle: AppLanguage.current.bundle, locale: AppLanguage.current.locale)).post()
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in self.pause(); self.position = self.duration; self.playingFlat = nil }
    }
}
