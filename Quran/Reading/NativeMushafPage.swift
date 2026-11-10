import SwiftUI

/// Parsed pages, kept for the session: a few at a time (a spread, and its neighbours), parsed once.
nonisolated enum PageScenes {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var cache: [(page: Int, scene: SVGScene)] = []
    static let limit = 4

    /// The page's scene if it is already parsed.
    static func cached(page: Int) -> SVGScene? {
        lock.lock(); defer { lock.unlock() }
        return cache.first { $0.page == page }?.scene
    }

    /// Parses the page if needed (call off the main thread to warm it).
    static func scene(page: Int) -> SVGScene? {
        if let hit = cached(page: page) { return hit }
        guard let url = QuranPageStore().svgURL(for: page), let data = try? Data(contentsOf: url), let s = SVGScene(data: data) else { return nil }
        lock.lock(); defer { lock.unlock() }
        cache = Array((cache.filter { $0.page != page } + [(page, s)]).suffix(limit))
        return s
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
    /// The colour a word state gives its glyphs (WordRenderState raw values); nil = the page's own.
    static func stateColor(_ state: Int) -> Color? {
        switch state {
        case 2: return Color(hex: String(MushafPageView.mistakeRedHex.dropFirst()))
        case 4: return Color(hex: "6FB3F2")
        case 5: return Color(hex: "FFC94A")
        case 6: return Color(hex: ahead)
        default: return nil
        }
    }

    /// Words with state 1 (masked) or 3 (masked, underlined) are not drawn.
    static func isHidden(_ state: Int) -> Bool { state == 1 || state == 3 }

    static func draw(_ ctx: GraphicsContext, scene s: SVGScene, art: SVGScene?, geo: PageGeometry, states: [String: Int]?) {
        let states = states ?? [:]
        func shapes(_ scene: SVGScene, _ range: Range<Int>, _ ctx: GraphicsContext, _ moved: (Int) -> CGAffineTransform, words: Bool) {
            for i in range {
                let op = scene.ops[i]
                let state = words ? op.word.flatMap { states[$0] } ?? 0 : 0
                if isHidden(state) { continue }
                var t = moved(i)
                if let fill = op.fill, let p = op.path.copy(using: &t) {
                    ctx.fill(Path(p), with: .color(op.fillExplicit ? fill : stateColor(state) ?? fill))
                }
                if let stroke = op.stroke {
                    let outline = Path(op.path).strokedPath(StrokeStyle(lineWidth: op.strokeWidth, lineCap: op.cap, lineJoin: op.join)).applying(t)
                    ctx.fill(outline, with: .color(stroke))
                }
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
            for (word, state) in states where state == 3 {
                guard let g = s.groups[word], let line = s.ops[safe: g.ops.lowerBound]?.line, let lg = s.groups[line],
                      let b = s.bbox(of: word), let lb = s.bbox(of: line) else { continue }
                let dy = geo.lineShift[line] ?? 0
                let m = lg.ctm.concatenating(CGAffineTransform(translationX: 0, y: dy)).concatenating(T)
                c.fill(Path(CGRect(x: b.minX, y: lb.maxY, width: b.width, height: 1.2)).applying(m), with: .color(stateColor(2)!))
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
        if let a = geo.hizbArt {
            region(geo.hizb, id: "md-non-quranic-margin-juz-hisb", art: (a.id, CGAffineTransform(translationX: a.centre.x, y: a.centre.y)))
        } else {
            region(geo.hizb, id: "md-non-quranic-margin-juz-hisb")
        }
        if let n = geo.openerNumber {
            let text = Text(n.text).font(.custom("Geeza Pro", size: 17)).foregroundColor(Color(hex: "C7C2B8"))
            ctx.draw(text, at: CGPoint(x: n.leading ? n.rect.minX : n.rect.maxX, y: n.rect.midY), anchor: n.leading ? .leading : .trailing)
        }
    }
}

private extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}

private typealias Crop = PageGeometry.Crop

/// The mushaf page, drawn natively. Takes what `MushafPageView` takes for drawing; hit testing, VoiceOver and the reveal animation
/// are still the web view's (steps B2 and B3).
struct NativeMushafPage: View {
    let svgURL: URL
    var isOpenerPage = false
    var textAlign: MushafPageView.TextAlign = .center
    var wordStates: [String: Int]?
    var accessibilityLabel = ""

    @State private var loaded: (page: Int, scene: SVGScene)?
    @State private var memo = GeometryMemo()
    @Environment(\.displayScale) private var displayScale

    private var page: Int { Int(svgURL.lastPathComponent.prefix(3)) ?? 0 }
    private var align: PageGeometry.Align { textAlign == .leading ? .xMin : textAlign == .trailing ? .xMax : .xMid }

    var body: some View {
        let scene = loaded?.page == page ? loaded?.scene : PageScenes.cached(page: page)
        Canvas { ctx, size in
            guard let scene else { return }
            let geo = memo.geometry(scene: scene, page: page, opener: isOpenerPage, align: align, size: size, scale: displayScale)
            PageRenderer.draw(ctx, scene: scene, art: PageScenes.art, geo: geo, states: wordStates)
        }
        .task(id: page) {
            let p = page
            let s = await Task.detached(priority: .userInitiated) { PageScenes.scene(page: p) }.value
            if let s { loaded = (p, s) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(accessibilityLabel))
    }
}

/// The last geometry computed: it depends on the page and the size only, not on word states.
final class GeometryMemo {
    private var key = ""
    private var value: PageGeometry?
    func geometry(scene: SVGScene, page: Int, opener: Bool, align: PageGeometry.Align, size: CGSize, scale: CGFloat) -> PageGeometry {
        let k = "\(page)|\(opener)|\(align)|\(size.width)x\(size.height)|\(scale)"
        if k == key, let value { return value }
        let g = PageGeometry(scene: scene, art: PageScenes.art, page: page, opener: opener, align: align, size: size, scale: scale)
        key = k; value = g
        return g
    }
}

/// Draws the reading page natively instead of in the web view: QURAN_NATIVE_PAGE=1, or the `nativeReadingPage` default. Off unless set.
enum NativePageFlag {
    static var enabled: Bool {
        ProcessInfo.processInfo.environment["QURAN_NATIVE_PAGE"] == "1" || UserDefaults.standard.bool(forKey: "nativeReadingPage")
    }
}
