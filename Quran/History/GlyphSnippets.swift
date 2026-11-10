import SwiftUI
import WebKit

/// Reads glyph groups out of a page's SVG text. A page file is read once and kept (a handful at a time).
nonisolated enum PageMarkup {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var cache: [(page: Int, bytes: [UInt8])] = []

    static func bytes(page: Int) -> [UInt8]? {
        lock.lock(); defer { lock.unlock() }
        if let hit = cache.first(where: { $0.page == page }) { return hit.bytes }
        guard let url = QuranPageStore().svgURL(for: page), let data = try? Data(contentsOf: url) else { return nil }
        let b = [UInt8](data)
        cache = Array((cache + [(page, b)]).suffix(6))
        return b
    }

    /// Offset of the first `needle` at or after `from`.
    static func find(_ needle: String, in b: [UInt8], from: Int = 0) -> Int? {
        let n = Array(needle.utf8)
        guard !n.isEmpty, b.count >= n.count, from <= b.count - n.count else { return nil }
        return b.withUnsafeBufferPointer { hay -> Int? in
            guard let p = memmem(hay.baseAddress! + from, hay.count - from, n, n.count) else { return nil }
            return hay.baseAddress!.distance(to: p.assumingMemoryBound(to: UInt8.self))
        }
    }

    /// Start of the `<g ` tag that holds the `id="..."` at `offset`.
    private static func tagStart(before offset: Int, in b: [UInt8]) -> Int? {
        var i = offset
        while i >= 0 { if b[i] == UInt8(ascii: "<") { return i }; i -= 1 }
        return nil
    }

    /// The whole `<g>` element whose tag starts at `start`: to its matching close, counting nested groups.
    static func element(at start: Int, in b: [UInt8]) -> Range<Int>? {
        var depth = 0, i = start
        let lt = UInt8(ascii: "<"), g = UInt8(ascii: "g"), slash = UInt8(ascii: "/")
        while i < b.count - 3 {
            if b[i] == lt {
                if b[i + 1] == g, b[i + 2] == UInt8(ascii: " ") || b[i + 2] == UInt8(ascii: ">") { depth += 1 }
                else if b[i + 1] == slash, b[i + 2] == g { depth -= 1; if depth == 0 { return start..<(i + 4) } }
            }
            i += 1
        }
        return nil
    }

    /// The line group (`md-line-NN`) a glyph id sits in, as markup, with the line's id. The glyph is found inside it by id.
    static func line(containing id: String, page: Int) -> (id: String, markup: String)? {
        guard let b = bytes(page: page), let at = find("id=\"\(id)\"", in: b) else { return nil }
        // the last line group opened before the glyph
        var from = 0, last: Int?
        while let f = find("<g id=\"md-line-", in: b, from: from), f < at { last = f; from = f + 1 }
        guard let start = last, let r = element(at: start, in: b) else { return nil }
        let text = String(decoding: b[r], as: UTF8.self)
        guard let q = text.range(of: "id=\"")?.upperBound, let e = text[q...].firstIndex(of: "\"") else { return nil }
        return (String(text[q..<e]), text)
    }

    /// The id of verse `ayah`'s end mark (the numbered ornament) on `page`, if that page draws it.
    static func endMarkID(surah: Int, ayah: Int, page: Int) -> String? {
        guard let b = bytes(page: page) else { return nil }
        let key = "data-surah=\"\(String(format: "%03d", surah))\" data-aya=\"\(String(format: "%03d", ayah))\" data-line-number=\""
        var from = 0
        while let f = find(key, in: b, from: from) {
            // the tag this attribute list belongs to must be an aya-mark
            if let s = tagStart(before: f, in: b), let close = b[f...].firstIndex(of: UInt8(ascii: ">")) {
                let tag = String(decoding: b[s..<close], as: UTF8.self)
                if tag.contains("data-type=\"aya-mark\""), let q = tag.range(of: "id=\"")?.upperBound, let e = tag[q...].firstIndex(of: "\"") { return String(tag[q..<e]) }
            }
            from = f + 1
        }
        return nil
    }
}

/// The small web page that draws a run of glyphs. Each glyph is a copy of the group in the page SVG (same paths, same
/// coordinates), cropped to its own box and laid out like words in a line. The page's own markup is what is drawn.
nonisolated enum GlyphDocument {
    static let textHex = "#f2efe8", fixedHex = "#7fc08a"

    /// `px` is the height of one line of text. `rightToLeft`: where a short run starts (a verse is always read from the right).
    static func html(_ refs: [GlyphRef], px: Double, rightToLeft: Bool, wraps: Bool) -> String {
        var sources: [Int: [String]] = [:], seen = Set<String>(), words: [String] = []
        for ref in refs {
            guard let line = PageMarkup.line(containing: ref.id, page: ref.page) else { continue }
            if seen.insert("\(ref.page):\(line.id)").inserted { sources[ref.page, default: []].append(line.markup) }
            words.append("[\(ref.page),\"\(ref.id)\",\(ref.tone.rawValue)]")
        }
        let src = sources.keys.sorted().map { p in #"<svg data-page="\#(p)" width="0" height="0">\#(sources[p]!.joined())</svg>"# }.joined()
        return """
        <!doctype html><html><head><meta charset="utf-8"><style>
        html, body { margin: 0; background: transparent; overflow: hidden; }
        #src { position: absolute; left: 0; top: 0; width: 0; height: 0; overflow: hidden; visibility: hidden; }
        #flow { display: flex; flex-wrap: \(wraps ? "wrap" : "nowrap"); direction: \(rightToLeft ? "rtl" : "ltr"); justify-content: flex-start; align-items: center; gap: \(px * 0.2)px 0; }
        #flow svg { display: block; flex: none; overflow: visible; fill: \(textHex); }
        </style></head><body><div id="src">\(src)</div><div id="flow"></div>
        <script>
        var WORDS = [\(words.joined(separator: ","))], PX = \(px), FILL = ['\(textHex)', '\(fixedHex)', '\(MushafPageView.mistakeRedHex)'];
        var NS = 'http://www.w3.org/2000/svg', flow = document.getElementById('flow'), lineBox = {}, items = [];
        function find(p, id) { return document.querySelector('svg[data-page="' + p + '"] [id="' + id + '"]'); }
        // The line's own box sets the vertical band, so words from one line sit on the same baseline.
        function band(el) {
            var line = el.closest('[id^="md-line-"]'), key = el.ownerSVGElement.dataset.page + line.id;
            if (!lineBox[key]) lineBox[key] = line.getBBox();
            return lineBox[key];
        }
        WORDS.forEach(function(w) {
            var el = find(w[0], w[1]);
            if (!el) return;
            var b = el.getBBox(), l = band(el);
            items.push({ el: el, b: b, cy: l.y + l.height / 2, h: l.height, tone: w[2], line: el.ownerSVGElement.dataset.page + l.id });
        });
        var H = Math.max.apply(null, items.map(function(i) { return i.h; }).concat([1])), k = PX / H;
        items.forEach(function(i, n) {
            var svg = document.createElementNS(NS, 'svg'), pad = 0.8;
            svg.setAttribute('viewBox', [i.b.x - pad, i.cy - H / 2, i.b.width + 2 * pad, H].join(' '));
            svg.setAttribute('width', (i.b.width + 2 * pad) * k);
            svg.setAttribute('height', PX);
            var c = i.el.cloneNode(true);
            c.removeAttribute('id');
            if (i.tone) c.style.fill = FILL[i.tone];
            svg.appendChild(c);
            // The verse-end mark stays on the line of the word before it: they travel as one item.
            var prev = flow.lastElementChild;
            if (i.el.id.indexOf('md-aya-mark') === 0 && prev) {
                if (prev.tagName !== 'SPAN') {
                    var span = document.createElement('span');
                    span.style.cssText = 'display:flex;flex:none;gap:' + (PX * 0.3) + 'px';
                    flow.replaceChild(span, prev); span.appendChild(prev); prev = span;
                }
                prev.appendChild(svg);
            } else flow.appendChild(svg);
            i.svg = svg;
        });
        // Words keep the spacing the page gives them (a joined waw touches its word); a jump between lines gets an ordinary gap. The
        // space trails the word before, so a wrapped line's ragged end takes it, not its start.
        items.forEach(function(i, n) {
            if (!n) return;
            var p = items[n - 1], node = p.svg.parentNode.tagName === 'SPAN' ? p.svg.parentNode : p.svg;
            if (i.svg.parentNode === node) return;
            var nat = Math.max(p.b.x - (i.b.x + i.b.width), 0) * k;
            // a one-letter prefix (the waw) stays joined to its word; other words are never closer than a small gap
            var sp = i.line === p.line ? Math.min(p.b.width * k < PX * 0.45 ? nat : Math.max(nat, PX * 0.2), PX * 0.5) : PX * 0.3;
            node.style.marginInlineEnd = sp + 'px';
            p.gap = sp;
        });
        // Height of the run, and its natural width (what a lone word needs).
        function report() {
            var w = 0, n = 0;
            for (var c = flow.firstElementChild; c; c = c.nextElementSibling) { w += c.getBoundingClientRect().width + (parseFloat(c.style.marginInlineEnd) || 0); n++; }
            webkit.messageHandlers.size.postMessage([Math.ceil(w), Math.ceil(flow.getBoundingClientRect().height)]);
        }
        new ResizeObserver(report).observe(flow);
        report();
        </script></body></html>
        """
    }
}

/// A web view that never takes the scroll wheel: the page's own scroll view above it does.
private final class PassiveWebView: WKWebView {
    override func scrollWheel(with event: NSEvent) { nextResponder?.scrollWheel(with: event) }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { false }
}

/// Glyphs from the mushaf pages drawn as a run of words: a verse, or one word. Vector, not text: the paths of the page SVG.
struct GlyphFlow: NSViewRepresentable {
    var refs: [GlyphRef]
    var px: Double
    var wraps = true
    /// What VoiceOver reads (the web view's own content is a drawing).
    var accessibilityText = ""
    @Binding var size: CGSize
    @Environment(\.layoutDirection) private var layoutDirection

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.userContentController.add(context.coordinator, name: "size")
        let web = PassiveWebView(frame: .zero, configuration: config)
        web.setValue(false, forKey: "drawsBackground")
        context.coordinator.size = $size
        return web
    }

    func updateNSView(_ web: WKWebView, context: Context) {
        context.coordinator.size = $size
        web.setAccessibilityLabel(accessibilityText)
        // A verse is read from the right whatever the app's direction; a lone word sits at the start of its row.
        let key = "\(refs.map { "\($0.page):\($0.id):\($0.tone.rawValue)" }.joined(separator: ","))|\(px)|\(wraps)|\(layoutDirection == .rightToLeft)"
        guard context.coordinator.loaded != key else { return }
        context.coordinator.loaded = key
        web.loadHTMLString(GlyphDocument.html(refs, px: px, rightToLeft: wraps || layoutDirection == .rightToLeft, wraps: wraps),
                           baseURL: nil)
    }

    static func dismantleNSView(_ web: WKWebView, coordinator: Coordinator) {
        web.configuration.userContentController.removeScriptMessageHandler(forName: "size")
    }

    final class Coordinator: NSObject, WKScriptMessageHandler {
        var loaded = ""
        var size: Binding<CGSize>?
        func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let v = message.body as? [NSNumber], v.count == 2 else { return }
            let next = CGSize(width: CGFloat(truncating: v[0]), height: CGFloat(truncating: v[1]))
            guard next.height > 0, let current = size?.wrappedValue, abs(next.height - current.height) > 0.5 || abs(next.width - current.width) > 0.5 else { return }
            DispatchQueue.main.async { self.size?.wrappedValue = next }
        }
    }
}

/// `GlyphFlow` that sizes itself to what it draws: a wrapping run fills the width and takes the height it needs; a lone word
/// takes its own width.
struct GlyphText: View {
    var refs: [GlyphRef]
    var px: Double
    var wraps = true
    var accessibilityText = ""
    @State private var size = CGSize.zero

    var body: some View {
        let flow = GlyphFlow(refs: refs, px: px, wraps: wraps, accessibilityText: accessibilityText, size: $size)
        if wraps { flow.frame(height: size.height == 0 ? px * 1.3 : size.height) }
        else { flow.frame(width: size.width == 0 ? px * 2 : size.width, height: size.height == 0 ? px * 1.3 : size.height) }
    }
}
