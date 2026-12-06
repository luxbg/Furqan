import SwiftUI

/// Parsed pages, kept for the session: a few at a time (a spread, and its neighbours), parsed once. A page being parsed is shared: asking
/// again (a view mounting after a prefetch) waits for that parse instead of repeating it, and a more urgent ask raises its priority.
nonisolated enum PageScenes {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var cache: [(page: Int, scene: SVGScene)] = []
    nonisolated(unsafe) private static var inflight: [Int: (id: UInt64, task: Task<SVGScene?, Never>)] = [:]
    nonisolated(unsafe) private static var nextID: UInt64 = 0
    static let limit = 8

    /// The page's scene if it is already parsed.
    static func cached(page: Int) -> SVGScene? {
        lock.lock(); defer { lock.unlock() }
        return cache.first { $0.page == page }?.scene
    }

    /// The page's parse, started if needed at `priority` (never on the calling thread).
    static func request(page: Int, priority: TaskPriority = .userInitiated) -> Task<SVGScene?, Never> {
        lock.lock(); defer { lock.unlock() }
        if let hit = cache.first(where: { $0.page == page }) { return Task { hit.scene } }
        if let running = inflight[page] { return running.task }
        nextID += 1
        let id = nextID
        let task = Task.detached(priority: priority) { () -> SVGScene? in
            guard !Task.isCancelled else { return nil }  // dropped by `cancel` before it started: leave `inflight` to whoever asks next
            let s = parse(page: page)
            settle(page, id: id, scene: s)
            return s
        }
        inflight[page] = (id, task)
        return task
    }

    /// A parse is done: keeps its scene, and frees the page's inflight slot only if it is still this parse's (a cancelled one that was
    /// running must not clear the newer parse started after it). Returns whether it freed the slot.
    @discardableResult static func settle(_ page: Int, id: UInt64, scene: SVGScene?) -> Bool {
        lock.lock(); defer { lock.unlock() }
        if let scene { cache = Array((cache.filter { $0.page != page } + [(page, scene)]).suffix(limit)) }
        guard inflight[page]?.id == id else { return false }
        inflight[page] = nil
        return true
    }

    static func inflightID(page: Int) -> UInt64? { lock.lock(); defer { lock.unlock() }; return inflight[page]?.id }

    /// Drops the parses of every page not in `keep` (a rapid jump leaves the old spreads' prefetches queued; a parse already running
    /// finishes, only queued ones stop). Whoever asks for a dropped page again starts it afresh.
    static func cancel(except keep: Set<Int>) {
        lock.lock(); defer { lock.unlock() }
        for (page, entry) in inflight where !keep.contains(page) { entry.task.cancel(); inflight[page] = nil }
    }

    static var inflightPages: Set<Int> { lock.lock(); defer { lock.unlock() }; return Set(inflight.keys) }

    /// Starts parsing these pages in the background (a jump, or the pages a turn will reach).
    static func prefetch(_ pages: [Int], priority: TaskPriority = .userInitiated) { for p in pages { _ = request(page: p, priority: priority) } }

    /// Parses the page now, on the calling thread (tests, and warming off the main thread).
    static func scene(page: Int) -> SVGScene? {
        if let hit = cached(page: page) { return hit }
        guard let s = parse(page: page) else { return nil }
        lock.lock(); defer { lock.unlock() }
        cache = Array((cache.filter { $0.page != page } + [(page, s)]).suffix(limit))
        return s
    }

    private static func parse(page: Int) -> SVGScene? {
        guard let url = QuranPageStore().svgURL(for: page), let data = try? Data(contentsOf: url) else { return nil }
        return SVGScene(data: data)
    }

    /// Frame and hizb-marker art shared by every page, read once.
    static let art: SVGScene? = {
        let url = Bundle.main.url(forResource: "PageFrameArt", withExtension: "svg")
            ?? Bundle.main.url(forResource: "PageFrameArt", withExtension: "svg", subdirectory: "Resources")
        return url.flatMap { try? Data(contentsOf: $0) }.flatMap { SVGScene(data: $0) }
    }()
}

/// Draws a mushaf page natively from its parsed SVG: the same shapes the page web view shows, laid out by `PageGeometry`.
nonisolated enum PageRenderer {
    static let ahead = "8A857B"
    static let aheadState = 6
    static func goldRGB(_ shade: PageShade) -> (r: Double, g: Double, b: Double) { shade.isLight ? (138, 90, 0) : (255, 201, 74) }
    /// The colour a word state gives its glyphs (WordRenderState raw values); nil = the page's own. A light page takes darker ones.
    static func stateColor(_ state: Int, _ shade: PageShade = .original) -> Color? {
        let light = shade.isLight
        switch state {
        case 2, 8: return Color(hex: light ? "A51D17" : String(MushafPage.mistakeRedHex.dropFirst()))
        case 4, 9: return Color(hex: light ? "6D1F7A" : String(MushafPage.hintPlumHex.dropFirst()))
        case 5: return Color(hex: light ? "8A5A00" : "FFC94A")
        case 6: return Color(hex: light ? "77726A" : ahead)
        case 7: return Color(hex: light ? "2F7D4B" : "7FC08A")  // marked correct (#66)
        default: return nil
        }
    }

    /// The states drawn with a line under the word: the hidden mistake on every page, and on a light page the shown one too,
    /// where red and the green of "marked correct" are close in brightness.
    static func isUnderlined(_ state: Int, _ shade: PageShade) -> Bool { state == 3 || (shade.isLight && (state == 2 || state == 8)) }

    /// Words with state 1 (masked) or 3 (masked, underlined) are not drawn.
    static func isHidden(_ state: Int) -> Bool { state == 1 || state == 3 }

    static func goldToInk(_ p: Double, _ shade: PageShade) -> Color {
        let ink = shade.inkRGB, goldRGB = goldRGB(shade)
        return Color(red: (goldRGB.r + (ink.r - goldRGB.r) * p) / 255, green: (goldRGB.g + (ink.g - goldRGB.g) * p) / 255, blue: (goldRGB.b + (ink.b - goldRGB.b) * p) / 255)
    }

    /// A shape's own paint, with the page's white replaced by the shade's ink.
    static func paint(_ c: Color, _ shade: PageShade) -> Color { c == SVGScene.defaultFill ? shade.ink : shade.art(c) }

    /// A few lines of a page fitted into `rect`: the Appearance previews.
    static func drawLines(_ ctx: GraphicsContext, scene s: SVGScene, lines: [String], in rect: CGRect, shade: PageShade) {
        let ops = lines.compactMap { s.groups[$0]?.ops }.flatMap { $0 }
        let box = s.bbox(of: ops)
        guard !box.isNull, box.width > 0, box.height > 0 else { return }
        let k = min(rect.width / box.width, rect.height / box.height)
        let fit = CGAffineTransform(translationX: -box.midX, y: -box.midY).concatenating(CGAffineTransform(scaleX: k, y: k))
            .concatenating(CGAffineTransform(translationX: rect.midX, y: rect.midY))
        for i in ops {
            var t = s.ops[i].ctm.concatenating(fit)
            if let fill = s.ops[i].fill, let p = s.ops[i].path.copy(using: &t) { ctx.fill(Path(p), with: .color(paint(fill, shade))) }
        }
    }

    static func draw(_ ctx: GraphicsContext, scene s: SVGScene, art: SVGScene?, geo: PageGeometry, states: [String: Int]?, reveal: WordReveal = WordReveal(), now: Double = 0, shade: PageShade = .black, reciteAgainMark: String? = nil) {
        let states = states ?? [:]
        func shapes(_ scene: SVGScene, _ range: Range<Int>, _ ctx: GraphicsContext, _ moved: (Int) -> CGAffineTransform, words: Bool) {
            func one(_ i: Int, _ ctx: GraphicsContext, fill override: Color?) {
                let op = scene.ops[i]
                var t = moved(i)
                if let fill = op.fill, let p = op.path.copy(using: &t) {
                    ctx.fill(Path(p), with: .color(op.fillExplicit ? paint(fill, shade) : override ?? paint(fill, shade)))
                }
                if let stroke = op.stroke {
                    let outline = Path(op.path).strokedPath(StrokeStyle(lineWidth: op.strokeWidth, lineCap: op.cap, lineJoin: op.join)).applying(t)
                    ctx.fill(outline, with: .color(paint(stroke, shade)))
                }
            }
            var i = range.lowerBound
            while i < range.upperBound {
                let op = scene.ops[i]
                guard words, let word = op.word else { one(i, ctx, fill: nil); i += 1; continue }
                var j = i
                while j < range.upperBound, scene.ops[j].word == word { j += 1 }
                if word == reciteAgainMark, word.hasPrefix("md-aya-mark-") {  // an end mark stays drawn; a first word keeps its state (no spoiler)
                    for k in i..<j { one(k, ctx, fill: nil) }
                } else if let v = reveal.visual(of: word, at: now) {
                    // an animating word: its own layer, with the fade and blur
                    let fill: Color? = { switch v.fill { case .state(let s): return stateColor(s, shade); case .gold(let p): return goldToInk(p, shade) } }()
                    if v.opacity > 0.004 {
                        ctx.drawLayer { layer in
                            layer.opacity = v.opacity
                            if v.blur > 0 { layer.addFilter(.blur(radius: RevealTiming.blur * Double(v.blur) / 8 * sqrt(abs(moved(i).a * moved(i).d - moved(i).b * moved(i).c)))) }
                            for k in i..<j { one(k, layer, fill: fill) }
                        }
                    }
                } else {
                    let state = states[word] ?? 0
                    if state == WordReveal.hintBlurredState {
                        ctx.drawLayer { layer in
                            layer.addFilter(.blur(radius: RevealTiming.blur * Double(WordReveal.hintBlurStep) / 8 * sqrt(abs(moved(i).a * moved(i).d - moved(i).b * moved(i).c))))
                            for k in i..<j { one(k, layer, fill: stateColor(state, shade)) }
                        }
                    } else if !isHidden(state) { for k in i..<j { one(k, ctx, fill: stateColor(state, shade)) } }
                }
                i = j
            }
        }
        func region(_ crop: Crop?, id: String, words: Bool = false, art underlay: (id: String, move: CGAffineTransform)? = nil) {
            guard let crop, let g = s.groups[id] else { return }
            var c = ctx
            c.clip(to: Path(crop.box))
            let T = crop.transform
            if let underlay, let artScene = art, let ag = artScene.groups[underlay.id] {
                shapes(artScene, ag.ops, c, { artScene.ops[$0].ctm.concatenating(underlay.move).concatenating(T) }, words: false)
            }
            shapes(s, g.ops, c, { geo.transform(of: $0, in: s).concatenating(T) }, words: words)
            if words { underlines(c, T) }
        }
        func underlines(_ c: GraphicsContext, _ T: CGAffineTransform) {
            for (word, state) in states where isUnderlined(state, shade) && reveal.items[word] == nil {
                guard let g = s.groups[word], let line = s.ops[safe: g.ops.lowerBound]?.line, let lg = s.groups[line],
                      let b = s.bbox(of: word), let lb = s.bbox(of: line) else { continue }
                let dy = geo.lineShift[line] ?? 0
                let m = lg.ctm.concatenating(CGAffineTransform(translationX: 0, y: dy)).concatenating(T)
                c.fill(Path(CGRect(x: b.minX, y: lb.maxY, width: b.width, height: 1.2)).applying(m), with: .color(stateColor(2, shade)!))
            }
        }
        region(geo.surah, id: "md-non-quranic-header-surah-name")
        region(geo.juz, id: "md-non-quranic-header-juz-name")
        region(geo.footer, id: "md-non-quranic-page-number")
        if let c = geo.content, let f = geo.frame, let artScene = art, let fg = artScene.groups["pf-frame"] {
            var cc = ctx
            cc.clip(to: Path(c.box))
            shapes(artScene, fg.ops, cc, { artScene.ops[$0].ctm.concatenating(geo.frameTransform).concatenating(c.transform) }, words: false)
            _ = f
        }
        region(geo.content, id: "md-page-inner", words: true)
        if let id = reciteAgainMark, let mark = s.groups[id], let crop = geo.content {
            let box = s.bbox(mark.ops) { geo.transform(of: $0, in: s).concatenating(crop.transform) }
            if !box.isNull {
                let radius = max(box.width, box.height) / 2 + 3
                let ring = CGRect(x: box.midX - radius, y: box.midY - radius, width: radius * 2, height: radius * 2)
                ctx.stroke(Path(ellipseIn: ring), with: .color(Color(hex: shade.isLight ? "8A6914" : "C9A24A")), lineWidth: 2)
            }
        }
        if let a = geo.hizbArt {
            region(geo.hizb, id: "md-non-quranic-margin-juz-hisb", art: (a.id, CGAffineTransform(translationX: a.centre.x, y: a.centre.y)))
        } else {
            region(geo.hizb, id: "md-non-quranic-margin-juz-hisb")
        }
        if let n = geo.openerNumber {
            let text = Text(n.text).font(.custom("Geeza Pro", size: 17)).foregroundColor(Color(hex: shade.isLight ? "4D4940" : "C7C2B8"))
            ctx.draw(text, at: CGPoint(x: n.leading ? n.rect.minX : n.rect.maxX, y: n.rect.midY), anchor: n.leading ? .leading : .trailing)
        }
    }
}

private extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}

private typealias Crop = PageGeometry.Crop

/// The page's picture at one instant: the canvas, drawn off the main thread. Used by `NativeMushafPage`, and by the parity tests at a
/// chosen time.
struct PageCanvas: View {
    let scene: SVGScene?
    let page: Int
    var opener = false
    var align = PageGeometry.Align.xMid
    var states: [String: Int]?
    var reveal = WordReveal()
    var now = 0.0
    var memo = GeometryMemo()
    var shade = PageShade.black
    var reciteAgainMark: String?
    var phone = false
    var band: CGFloat = 0
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        // Drawn off the main thread: a page is ~1000 paths, and drawing one on the main thread costs tens of ms (page turns stalled on it).
        Canvas(rendersAsynchronously: true) { ctx, size in
            guard let scene else { return }
            #if DEBUG
            let drawnPage = page
            DispatchQueue.main.async { PageBench.mark(drawnPage) }
            #endif
            let geo = memo.geometry(scene: scene, page: page, opener: opener, align: align, size: size, scale: displayScale, phone: phone, band: band)
            PageRenderer.draw(ctx, scene: scene, art: PageScenes.art, geo: geo, states: states, reveal: reveal, now: now, shade: shade, reciteAgainMark: reciteAgainMark)
        }
    }
}

/// The mushaf page, drawn natively. Draws the page, animates word changes, and answers taps and VoiceOver through the
/// overlay layer (`NativePageAccessLayer`).
struct NativeMushafPage: View {
    let svgURL: URL
    var isOpenerPage = false
    var textAlign: MushafPage.TextAlign = .center
    var wordStates: [String: Int]?
    var reciteAgainMark: String?
    var accessibilityLabel = ""
    /// How soon this page is needed: the spread on screen (`.userInitiated`), or one mounted ahead of time (`.utility`).
    var priority: TaskPriority = .userInitiated
    /// Seconds this page's eye reveal waits for the pages before it in the spread (`WordReveal.leadIn`).
    var revealLeadIn = 0.0
    /// A red word was tapped: its glyph id and its rect in this page's coordinates. Returns whether it was handled (a popover opened).
    var onMistakeTap: (String, CGRect, PlatformView) -> Bool = { _, _, _ in false }
    /// Names a mistake word for VoiceOver, asked only when VoiceOver reads it. nil = mistakes are not tappable on this page right now.
    var mistakeSpeech: ((String) -> (title: String, word: String)?)?
    /// The phone's notch strip (see `PhoneLayout.band`), from the screen that lays the page out, so the page and the clock agree.
    var band: CGFloat = 0

    @State private var loaded: (page: Int, scene: SVGScene)?
    @State private var memo = GeometryMemo()
    @State private var reveal = WordReveal()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    private var page: Int { Int(svgURL.lastPathComponent.prefix(3)) ?? 0 }
    private var align: PageGeometry.Align { textAlign == .leading ? .xMin : textAlign == .trailing ? .xMax : .xMid }

    var body: some View {
        let scene = loaded?.page == page ? loaded?.scene : PageScenes.cached(page: page)
        TimelineView(.animation(paused: reveal.isEmpty)) { timeline in
            PageCanvas(scene: scene, page: page, opener: isOpenerPage, align: align, states: wordStates, reveal: reveal,
                       now: timeline.date.timeIntervalSinceReferenceDate, memo: memo, shade: AppSettings.shared.pageShade(dark: colorScheme == .dark),
                       reciteAgainMark: reciteAgainMark, phone: PhoneLayout.isPhone, band: band)
        }
        .task(id: "\(page)-\(priority.rawValue)") {
            let p = page
            if let s = await PageScenes.request(page: p, priority: priority).value, !Task.isCancelled { loaded = (p, s) }
        }
        .onChange(of: wordStates) { old, new in
            guard let scene = loaded?.page == page ? loaded?.scene : PageScenes.cached(page: page) else { return }
            reveal = WordReveal.plan(old: old ?? [:], new: new ?? [:], now: Date.timeIntervalSinceReferenceDate, previous: reveal, reduceMotion: reduceMotion, leadIn: revealLeadIn,
                                     has: { scene.groups[$0] != nil }, order: { scene.readingOrder(of: $0) })
        }
        .task(id: reveal.end) {  // the animations are over: stop the timeline
            let wait = reveal.end - Date.timeIntervalSinceReferenceDate
            guard !reveal.isEmpty else { return }
            try? await Task.sleep(for: .seconds(max(wait, 0) + 0.02))
            if !Task.isCancelled { reveal = WordReveal() }
        }
        #if DEBUG
        .onDisappear { PageBench.clear(page) }
        #endif
        .overlay {
            NativePageAccessLayer(scene: scene, page: page, opener: isOpenerPage, align: align, states: wordStates, phone: PhoneLayout.isPhone, band: band, onMistakeTap: onMistakeTap, mistakeSpeech: mistakeSpeech)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(accessibilityLabel))
    }
}

extension SVGScene {
    /// A word's row (the line's place in the page) and right edge, to order words as they are read: rows top to bottom, right to left.
    func readingOrder(of word: String) -> (row: Int, x: Double) {
        guard let g = groups[word], let line = ops[safe: g.ops.lowerBound]?.line, let row = lines.firstIndex(of: line), let b = bbox(of: word) else { return (0, 0) }
        return (row, Double(b.maxX))
    }
}

/// The last geometry computed: it depends on the page and the size only, not on word states.
final class GeometryMemo: @unchecked Sendable {
    private var key = ""
    private var value: PageGeometry?
    private let lock = NSLock()
    func geometry(scene: SVGScene, page: Int, opener: Bool, align: PageGeometry.Align, size: CGSize, scale: CGFloat, phone: Bool = false, band: CGFloat = 0) -> PageGeometry {
        lock.lock(); defer { lock.unlock() }
        let k = "\(page)|\(opener)|\(align)|\(size.width)x\(size.height)|\(scale)|\(phone)|\(band)"
        if k == key, let value { return value }
        let g = PageGeometry(scene: scene, art: PageScenes.art, page: page, opener: opener, align: align, size: size, scale: scale, phone: phone, band: band)
        key = k; value = g
        return g
    }
}
