import Foundation

/// The per-word reveal on the page (eye on, or a word recited): words appear one after another in reading order, so a
/// whole page takes `stagger + duration` seconds however many words it holds. The page's JS reads these numbers.
nonisolated enum RevealTiming {
    /// Time from the first word starting to the last word starting.
    static let stagger = 0.35
    /// One word's own blur-in and fade.
    static let duration = 0.17
    /// A few words recited together do not wait for the whole stagger: no more than this between neighbours.
    static let maxStep = 0.06
    /// Starting blur radius in points.
    static let blur = 3.0
    /// The eye going back to hidden: everything at once.
    static let outDuration = 0.15

    /// Start time of word `index` of `count` in reading order.
    static func delay(index: Int, count: Int) -> Double {
        count <= 1 ? 0 : Double(index) * min(stagger / Double(count - 1), maxStep)
    }

    /// Seconds from the first word's start to the last word finishing.
    static func total(count: Int) -> Double { delay(index: max(count - 1, 0), count: count) + duration }
}
