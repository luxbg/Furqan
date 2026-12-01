import SwiftUI

/// The words of a page that are changing state right now, and how far along each is: the reveal animation of the page web view
/// (blur and fade in, in reading order; fade out; gold settling to white), as a value that is planned when the states change and read
/// at any later time. Times are seconds on one clock (`Date.timeIntervalSinceReferenceDate` in the app).
nonisolated struct WordReveal: Equatable {
    enum Kind { case fadeIn, fadeOut, settle }

    struct Item: Equatable {
        var kind: Kind
        var to: Int
        var start: Double, delay: Double, duration: Double
        var o0 = 1.0, o1 = 1.0
        var k0 = 0, k1 = 0
        var end: Double { start + delay + duration }
    }

    /// What a word looks like at an instant of its animation.
    struct Visual: Equatable {
        var opacity: Double
        /// 0...8: the web view's blur steps; the blur is `RevealTiming.blur * step / 8` page units.
        var blur: Int
        var fill: Fill
        enum Fill: Equatable { case state(Int), gold(progress: Double) }
    }

    /// The hint's first step (#44): the glyph at a light blur, 3/8 of the reveal's start blur. The owner chose 1.5 px on a 620 px wide
    /// page in the browser mock; the page is 382.68 units wide, so about 0.93 units, and 3/8 of 2.4 is 0.9.
    static let hintBlurredState = 9, hintBlurStep = 3

    var items: [String: Item] = [:]
    var isEmpty: Bool { items.isEmpty }
    var end: Double { items.values.map(\.end).max() ?? 0 }

    func visual(of word: String, at now: Double) -> Visual? {
        guard let it = items[word] else { return nil }
        let t = now - it.start - it.delay
        if t >= it.duration { return nil }
        let e = t <= 0 ? 0 : { let p = t / it.duration; return p * p * (3 - 2 * p) }()
        switch it.kind {
        case .settle: return Visual(opacity: 1, blur: 0, fill: .gold(progress: e))
        case .fadeIn: return Visual(opacity: it.o0 + (it.o1 - it.o0) * e, blur: Int((Double(it.k0) + Double(it.k1 - it.k0) * e).rounded()), fill: .state(it.to))
        case .fadeOut: return Visual(opacity: it.o0 + (it.o1 - it.o0) * e, blur: Int((Double(it.k0) + Double(it.k1 - it.k0) * e).rounded()), fill: .state(PageRenderer.aheadState))
        }
    }

    /// The animations after the page's states go from `old` to `new` at `now`. Words still mid-animation keep going unless their
    /// state changed again (then they continue from where they are). `order` gives a word's row and right edge, for reading order;
    /// `has` says whether the word is on this page. With Reduce Motion nothing animates.
    ///
    /// `leadIn`: seconds the eye's reveal of this page waits (the words of state 6 fading in), for the page before it in the spread to
    /// finish first. See `leadIn(precedingAheadCounts:)`.
    static func plan(old: [String: Int], new: [String: Int], now: Double, previous: WordReveal, reduceMotion: Bool, leadIn: Double = 0,
                     has: (String) -> Bool, order: (String) -> (row: Int, x: Double)) -> WordReveal {
        var items = previous.items.filter { $0.value.end > now }
        var ins: [String] = [], outs: [String] = [], settles: [String] = [], sharpen: [String] = [], carried: [String: (Double, Int)] = [:]
        for id in Set(old.keys).union(new.keys) {
            let was = old[id] ?? 0, to = new[id] ?? 0
            if was == to || !has(id) { continue }
            if let v = previous.visual(of: id, at: now) { carried[id] = (v.opacity, v.blur) }
            items[id] = nil
            if reduceMotion { continue }
            let hidden = was == 1 || was == 3
            if was == 5 && to == 0 { settles.append(id) }
            else if was == hintBlurredState && to == 4 { sharpen.append(id) }
            else if hidden && [0, 2, 4, 5, 6, 8, hintBlurredState].contains(to) { ins.append(id) }
            else if was == 6 && to == 1 { outs.append(id) }
        }
        ins.sort { a, b in let (x, y) = (order(a), order(b)); return x.row != y.row ? x.row < y.row : x.x > y.x }
        for (i, id) in ins.enumerated() {
            // A blurred hint fades in already blurred and stays so: it never flashes sharp.
            let k1 = new[id] == hintBlurredState ? hintBlurStep : 0
            items[id] = Item(kind: .fadeIn, to: new[id] ?? 0, start: now, delay: RevealTiming.delay(index: i, count: ins.count) + ((new[id] ?? 0) == PageRenderer.aheadState ? leadIn : 0), duration: RevealTiming.duration,
                             o0: carried[id]?.0 ?? 0, o1: 1, k0: k1 > 0 ? k1 : carried[id]?.1 ?? 8, k1: k1)
        }
        for id in sharpen { items[id] = Item(kind: .fadeIn, to: 4, start: now, delay: 0, duration: RevealTiming.duration, o0: 1, o1: 1, k0: hintBlurStep, k1: 0) }
        for id in outs { items[id] = Item(kind: .fadeOut, to: new[id] ?? 0, start: now, delay: 0, duration: RevealTiming.outDuration, o0: carried[id]?.0 ?? 1, o1: 0, k0: carried[id]?.1 ?? 0, k1: 0) }
        for id in settles { items[id] = Item(kind: .settle, to: 0, start: now, delay: 0, duration: RevealTiming.settle) }
        return WordReveal(items: items)
    }

    /// The eye showing the whole page reveals the spread's pages one after the other, in reading order: the page being recited from
    /// the current line on, then the next page from its first line. A page waits for the reveals of the pages before it, each as long as
    /// its own (`counts` = how many words of each earlier page fade in; a page already fully visible has none and costs nothing).
    static func leadIn(precedingAheadCounts counts: [Int]) -> Double {
        counts.filter { $0 > 0 }.reduce(0) { $0 + RevealTiming.total(count: $1) }
    }
}
