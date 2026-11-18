import Foundation

/// The Settings sidebar (#42): two groups of panes, About pinned below. Only General and About have content so far;
/// the rest show a placeholder until their issues (#46, #47, #48 ...) land.
enum SettingsPane: String, CaseIterable, Identifiable {
    case general, reading, recitation, audio, appearance, history, about

    var id: String { rawValue }
    static let groups: [[SettingsPane]] = [[.general, .reading, .recitation], [.audio, .appearance, .history]]
    /// Every pane in sidebar order (top to bottom), for arrow-key movement.
    static let ordered: [SettingsPane] = groups.flatMap { $0 } + [.about]
    var isBuilt: Bool { [.general, .reading, .recitation, .history, .about].contains(self) }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .reading: "book"
        case .recitation: "mic"
        case .audio: "waveform"
        case .appearance: "circle.lefthalf.filled"
        case .history: "clock"
        case .about: "info.circle"
        }
    }

    /// The pane `step` places away in sidebar order, stopping at the ends.
    func moved(by step: Int) -> SettingsPane {
        let all = Self.ordered
        return all[min(all.count - 1, max(0, all.firstIndex(of: self)! + step))]
    }
}

/// The sample row under the digit cards: shows the choice at once. The page number is Arabic-Indic in Arabic whatever the digit
/// style says (decided in #88); the score and date follow the style.
struct DigitPreview {
    var language: AppLanguage
    var digits: DigitStyle
    var date = Calendar(identifier: .gregorian).date(from: DateComponents(year: 2026, month: 11, day: 12, hour: 12))!

    private var text: HistoryText { HistoryText(language: language, digits: digits) }
    var page: String { text.num(52, text.pageLocale) }
    var score: String { (0.92).formatted(.percent.precision(.fractionLength(0)).locale(text.locale)) }
    var dateText: String { date.formatted(Date.FormatStyle(locale: text.locale).day().month(.abbreviated).year()) }
}
