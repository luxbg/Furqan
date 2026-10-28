import Foundation

/// What the reciter did at a counted mistake - for the tap-to-inspect popover.
struct MistakeInfo: Equatable {
    let flatIndex: Int
    /// The word as written (with tashkeel).
    let expected: String
    /// What the recognizer heard instead; empty when unknown or the word was skipped.
    let heard: String
    let reason: HaltReason?
}

struct RecitationProgressSnapshot: Equatable {
    /// Page to follow: the page of the frontier word (next un-recited
    /// word). `nil` before the first lock of the session.
    let activePage: Int?
    /// Revealed SVG ids per page, for the active page and the highlight
    /// page only - every page strictly before `activePage` otherwise shows
    /// unmasked, every page after stays fully hidden. Ids are only unique
    /// per page, hence the page key.
    let revealedIDsByPage: [Int: Set<String>]
    let highlightPage: Int?
    /// Glyph(s) of the most recently matched word - at most one logical
    /// word, always already revealed.
    let highlightedWordIDs: Set<String>
    /// Hidden word the reciter is stuck on (halted), if any: stays hidden,
    /// only its placeholder is tinted - no answer leak.
    let errorWordIDs: Set<String>
    /// The next never-recited word (hidden) - drawn as a faint tick so
    /// the reciter can see where the frontier is after a backtrack.
    let frontierWordIDs: Set<String>
    let halt: HaltReason?
    /// SVG ids of counted mistakes already recited, per page - tinted red for
    /// the rest of the session. A mistake not yet recited stays hidden.
    let mistakeIDsByPage: [Int: Set<String>]
    /// Counted mistakes (wrong spots).
    let mistakeCount: Int
    /// Words recited so far, incl. a mistaken word still being retried.
    let attemptedCount: Int
    /// Detail of each counted mistake already recited, keyed per page by SVG id (same ids as `mistakeIDsByPage`).
    var mistakeInfoByPage: [Int: [String: MistakeInfo]] = [:]

    var accuracy: Int { MistakeLedger.accuracy(attempted: attemptedCount, wrong: mistakeCount) }

    static let empty = RecitationProgressSnapshot(
        activePage: nil, revealedIDsByPage: [:], highlightPage: nil, highlightedWordIDs: [], errorWordIDs: [], frontierWordIDs: [], halt: nil,
        mistakeIDsByPage: [:], mistakeCount: 0, attemptedCount: 0
    )
}

/// Projects `TrackState` to word-reveal/highlight state
/// for the mushaf UI. Stateless: reveal is a pure function of the
/// frontier, so it can only grow within a lock.
///
/// Revealed = every flat word before the frontier F (pre-start words
/// included, per the "only words from lock start onward are gated" rule).
/// A glyph fused across several Tanzil words (see `WordSlot`) reveals only
/// once every word sharing it is recited.
/// Why and with what a word was flagged, remembered by the tracker for the popover.
struct MistakeNote: Equatable {
    let reason: HaltReason
    let heard: String
}

enum RecitationProgressTracker {
    static func snapshot(
        state: TrackState, database: QuranDatabase, mistakes: Set<Int> = [], attempted: Int = 0, notes: [Int: MistakeNote] = [:]
    ) -> RecitationProgressSnapshot {
        guard state.isLocked, !database.flatWords.isEmpty else { return .empty }
        let flat = database.flatWords
        let frontier = state.frontier
        let frontierSlotIndex = min(frontier, flat.count - 1)
        let activePage = database.slot(atFlatIndex: frontierSlotIndex).page

        // Slots sharing a glyph with the (not yet recited) frontier word
        // stay hidden even though their own word is recited.
        var limit = min(frontier, flat.count)
        if frontier < flat.count {
            let frontierIDs = database.slot(atFlatIndex: frontier).svgElementIds
            while limit > 0, !frontierIDs.isEmpty, flat[limit - 1].ayahIndex == flat[frontier].ayahIndex,
                  database.slot(atFlatIndex: limit - 1).svgElementIds == frontierIDs {
                limit -= 1
            }
        }

        var highlightPage: Int?
        var highlighted: Set<String> = []
        if let last = state.lastMatched, last < limit {
            let slot = database.slot(atFlatIndex: last)
            highlightPage = slot.page
            highlighted = Set(slot.svgElementIds)
        }

        var pages: Set<Int> = [activePage]
        if let highlightPage { pages.insert(highlightPage) }
        var revealed: [Int: Set<String>] = [:]
        for page in pages {
            var ids: Set<String> = []
            for index in database.flatIndicesByPage[page] ?? [] where index < limit {
                let slot = database.slot(atFlatIndex: index)
                ids.formUnion(slot.svgElementIds)
                ids.formUnion(slot.markerSvgElementIds)
            }
            revealed[page] = ids
        }

        var frontierIDs: Set<String> = []
        if frontier < flat.count {
            frontierIDs = Set(database.slot(atFlatIndex: frontier).svgElementIds)
        }
        let errorIDs = state.halt != nil ? frontierIDs : []
        var mistakeIDsByPage: [Int: Set<String>] = [:]
        var mistakeInfoByPage: [Int: [String: MistakeInfo]] = [:]
        // the word strict mode is halted on stays hidden, but can be tapped to overrule it
        let tappable = mistakes.filter { $0 < limit || (state.halt != nil && $0 == frontier) }
        for index in tappable {
            let slot = database.slot(atFlatIndex: index)
            mistakeIDsByPage[slot.page, default: []].formUnion(slot.svgElementIds)
            let info = MistakeInfo(
                flatIndex: index, expected: flat[index].groundTruth, heard: notes[index]?.heard ?? "", reason: notes[index]?.reason
            )
            for id in slot.svgElementIds { mistakeInfoByPage[slot.page, default: [:]][id] = info }
        }
        return RecitationProgressSnapshot(
            activePage: activePage, revealedIDsByPage: revealed, highlightPage: highlightPage,
            highlightedWordIDs: highlighted, errorWordIDs: errorIDs, frontierWordIDs: frontierIDs, halt: state.halt,
            mistakeIDsByPage: mistakeIDsByPage, mistakeCount: mistakes.count, attemptedCount: attempted,
            mistakeInfoByPage: mistakeInfoByPage
        )
    }
}
