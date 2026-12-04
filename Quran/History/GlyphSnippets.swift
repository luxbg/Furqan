import SwiftUI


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

/// An SVG path `d` string as a CGPath. The mushaf pages use only M m L l H h V v C c Z z, written compactly (".0-.20" is two numbers).
nonisolated enum SVGPath {
    static func parse(_ d: ArraySlice<UInt8>) -> CGPath {
        let b = Array(d), path = CGMutablePath()
        var i = 0, cmd: UInt8 = 0, cur = CGPoint.zero, start = CGPoint.zero
        func skip() { while i < b.count, b[i] == 32 || b[i] == 44 || b[i] == 10 || b[i] == 9 || b[i] == 13 { i += 1 } }
        func number() -> CGFloat? {
            skip()
            var neg = false, mantissa = 0.0, scale = 1.0, digits = 0
            if i < b.count, b[i] == 45 || b[i] == 43 { neg = b[i] == 45; i += 1 }
            while i < b.count, b[i] >= 48 && b[i] <= 57 { mantissa = mantissa * 10 + Double(b[i] - 48); digits += 1; i += 1 }
            if i < b.count, b[i] == 46 {
                i += 1
                while i < b.count, b[i] >= 48 && b[i] <= 57 { mantissa = mantissa * 10 + Double(b[i] - 48); scale *= 10; digits += 1; i += 1 }
            }
            guard digits > 0 else { return nil }
            return CGFloat((neg ? -mantissa : mantissa) / scale)
        }
        func point(_ rel: Bool) -> CGPoint? {
            guard let x = number(), let y = number() else { return nil }
            return rel ? CGPoint(x: cur.x + x, y: cur.y + y) : CGPoint(x: x, y: y)
        }
        while true {
            skip()
            guard i < b.count else { break }
            if (b[i] >= 65 && b[i] <= 90) || (b[i] >= 97 && b[i] <= 122) { cmd = b[i]; i += 1 }
            let rel = cmd >= 97
            switch cmd {
            case UInt8(ascii: "M"), UInt8(ascii: "m"):
                guard let p = point(rel) else { return path }
                path.move(to: p); cur = p; start = p; cmd = rel ? UInt8(ascii: "l") : UInt8(ascii: "L")  // extra pairs are lines
            case UInt8(ascii: "L"), UInt8(ascii: "l"):
                guard let p = point(rel) else { return path }
                path.addLine(to: p); cur = p
            case UInt8(ascii: "H"), UInt8(ascii: "h"):
                guard let x = number() else { return path }
                cur.x = rel ? cur.x + x : x; path.addLine(to: cur)
            case UInt8(ascii: "V"), UInt8(ascii: "v"):
                guard let y = number() else { return path }
                cur.y = rel ? cur.y + y : y; path.addLine(to: cur)
            case UInt8(ascii: "C"), UInt8(ascii: "c"):
                // relative control points are all from the start point of the segment
                let o = cur
                func q() -> CGPoint? { guard let x = number(), let y = number() else { return nil }; return rel ? CGPoint(x: o.x + x, y: o.y + y) : CGPoint(x: x, y: y) }
                guard let c1 = q(), let c2 = q(), let p = q() else { return path }
                path.addCurve(to: p, control1: c1, control2: c2); cur = p
            case UInt8(ascii: "Z"), UInt8(ascii: "z"):
                path.closeSubpath(); cur = start; cmd = 0
            default: return path  // a command the pages do not use
            }
        }
        return path
    }
}

/// The paths of one glyph of a page (a word, or a verse-end mark). `fill` is the colour the page gives a part itself (the end
/// mark's ornament and number); nil takes the run's colour.
nonisolated struct GlyphShape {
    var pieces: [(path: CGPath, fill: Color?)]
    var box: CGRect
    /// The glyph's line on its page: words of one line share one vertical band, so they sit on one baseline.
    var line: String
    var band: CGRect
}

/// Glyph shapes parsed from the page SVGs. A page is parsed once, whole, and every glyph of it kept (so is a missing one); drawing
/// after that touches only paths. `warm` does the parsing off the main thread ahead of the first scroll.
nonisolated enum GlyphShapes {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var pages: [Int: [String: GlyphShape]] = [:]

    static func shape(page: Int, id: String) -> GlyphShape? {
        lock.lock(); defer { lock.unlock() }  // held while a page parses: a second caller of the same page waits for it, not repeats it
        if pages[page] == nil { pages[page] = parse(page: page) }
        return pages[page]?[id]
    }

    /// Parses these pages now, in order.
    static func warm(pages: [Int]) { for p in pages { _ = shape(page: p, id: "") } }

    private static let g = Array("<g".utf8), gClose = Array("</g".utf8), path = Array("<path".utf8)

    private static func attr(_ name: String, in tag: ArraySlice<UInt8>) -> String? {
        let t = Array(tag), key = " \(name)=\""
        guard let at = PageMarkup.find(key, in: t) else { return nil }
        let from = at + key.utf8.count
        guard let end = t[from...].firstIndex(of: UInt8(ascii: "\"")) else { return nil }
        return String(decoding: t[from..<end], as: UTF8.self)
    }

    /// Walks the page's tags once. A stack of open groups (id, fill); every path takes the nearest fill, and belongs to the word or
    /// end mark group it sits in. A line group closes into its glyphs, sharing the line's band.
    private static func parse(page: Int) -> [String: GlyphShape] {
        guard let b = PageMarkup.bytes(page: page) else { return [:] }
        var out: [String: GlyphShape] = [:]
        var stack: [(id: String?, fill: Color?)] = [], line: (id: String, depth: Int)?
        var members: [String: (pieces: [(CGPath, Color?)], box: CGRect)] = [:], band = CGRect.null
        var i = 0
        while i < b.count {
            guard b[i] == UInt8(ascii: "<"), let close = b[i...].firstIndex(of: UInt8(ascii: ">")) else { i += 1; continue }
            let tag = b[i...close]
            i = close + 1
            if tag.starts(with: gClose) {
                guard let top = stack.popLast() else { continue }
                if let l = line, stack.count == l.depth, top.id == l.id {
                    for (gid, m) in members { out[gid] = GlyphShape(pieces: m.pieces, box: m.box, line: "\(page):\(l.id)", band: band) }
                    members = [:]; band = .null; line = nil
                }
            } else if tag.starts(with: g), tag.count > 2, tag[tag.startIndex + 2] == 32 || tag[tag.startIndex + 2] == 62 {
                let id = attr("id", in: tag), fill = attr("fill", in: tag).map { raw in
                    let hex = raw.replacingOccurrences(of: "#", with: "")
                    return hex.lowercased() == "ffffff" ? Theme.text : Color(hex: hex)  // white written out is the text colour
                }
                if line == nil, let id, id.hasPrefix("md-line-") { line = (id, stack.count) }
                stack.append((id, fill))
            } else if line != nil, tag.starts(with: path), let d = attr("d", in: tag) {
                let p = SVGPath.parse(ArraySlice(Array(d.utf8))), r = p.boundingBoxOfPath
                if !r.isNull { band = band.union(r) }
                guard let owner = stack.last(where: { $0.id.map { $0.hasPrefix("md-word-") || $0.hasPrefix("md-aya-mark-") } ?? false })?.id else { continue }
                var m = members[owner] ?? ([], .null)
                m.pieces.append((p, stack.last(where: { $0.fill != nil })?.fill))
                if !r.isNull { m.box = m.box.union(r) }
                members[owner] = m
            }
        }
        return out
    }
}

/// One run of glyphs laid out like words in a line: a verse (wrapping, read from the right) or one word. Pure arithmetic over the
/// shapes, so it can be tested without drawing. Spacing follows the page: a joined waw touches its word, a jump between lines gets an
/// ordinary gap, and a verse-end mark stays on the line of the word before it.
nonisolated struct GlyphRun {
    struct Item { var shape: GlyphShape; var tone: GlyphTone; var rect: CGRect }
    var items: [Item]
    var size: CGSize

    /// In `GlyphTone` order: text, marked correct, mistake, playing, hint.
    static let colors = [Theme.text, Theme.good, Theme.dynamic("a51d17", String(MushafPage.mistakeRedHex.dropFirst())), Theme.goldInk,
                         Theme.dynamic("6d1f7a", String(MushafPage.hintPlumHex.dropFirst()))]

    /// `px` is the height of one line of text. `width`: where a wrapping run breaks; ignored when `wraps` is false.
    init(_ refs: [GlyphRef], px: Double, width: CGFloat, wraps: Bool) {
        let glyphs = refs.compactMap { r in GlyphShapes.shape(page: r.page, id: r.id).map { (r, $0) } }
        let H = max(glyphs.map { $0.1.band.height }.max() ?? 1, 1), k = px / H, pad = 0.8, gap = px * 0.2
        // A unit is one glyph, or a glyph with the verse-end mark that follows it.
        struct Unit { var parts: [Int]; var width: CGFloat; var after: CGFloat = 0 }
        var units: [Unit] = []
        func w(_ g: GlyphShape) -> CGFloat { (g.box.width + 2 * pad) * k }
        for (n, g) in glyphs.enumerated() {
            if g.0.id.hasPrefix("md-aya-mark"), !units.isEmpty {
                units[units.count - 1].parts.append(n); units[units.count - 1].width += px * 0.3 + w(g.1)
            } else { units.append(Unit(parts: [n], width: w(g.1))) }
        }
        for u in units.indices where u > 0 {
            let p = glyphs[units[u - 1].parts.last!].1, g = glyphs[units[u].parts[0]].1
            let nat = max(p.box.minX - g.box.maxX, 0) * k
            units[u - 1].after = p.line == g.line ? min(w(p) - 2 * pad * k < px * 0.45 ? nat : max(nat, px * 0.2), px * 0.5) : px * 0.3
        }
        var out: [Item] = [], x: CGFloat = 0, row = 0, widest: CGFloat = 0
        let limit = wraps ? width : .infinity
        func place(_ u: Unit, at left: CGFloat) {
            var cursor = left + u.width   // right to left: the word first, its end mark to its left
            for n in u.parts {
                let g = glyphs[n].1, gw = w(g)
                cursor -= gw
                out.append(Item(shape: g, tone: glyphs[n].0.tone, rect: CGRect(x: cursor, y: CGFloat(row) * (px + gap), width: gw, height: px)))
                cursor -= px * 0.3
            }
        }
        var rows: [[Unit]] = [[]]
        for u in units {
            let rowW = rows[rows.count - 1].reduce(0) { $0 + $1.width + $1.after }
            if !rows[rows.count - 1].isEmpty, rowW + u.width + u.after > limit { rows.append([]) }
            rows[rows.count - 1].append(u)
        }
        for (r, line) in rows.enumerated() {
            row = r
            let natural = line.reduce(0) { $0 + $1.width + $1.after }
            widest = max(widest, natural)
            x = wraps ? width : natural   // the run's right edge; units run leftward from it
            for u in line { place(u, at: x - u.width); x -= u.width + u.after }
        }
        items = out
        size = CGSize(width: wraps ? width : widest, height: units.isEmpty ? 0 : CGFloat(rows.count) * px + CGFloat(rows.count - 1) * gap)
    }
}

private struct GlyphRunLayout: Layout {
    var refs: [GlyphRef], px: Double, wraps: Bool
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let w = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? 10_000
        let s = GlyphRun(refs, px: px, width: w, wraps: wraps).size
        return CGSize(width: wraps && w < 10_000 ? w : s.width, height: s.height == 0 ? px * 1.3 : s.height)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

/// Glyphs from the mushaf pages drawn as a run of words: a verse, or one word. Vector, not text: the paths of the page SVG, drawn
/// natively. A wrapping run fills the width and takes the height it needs; a lone word takes its own size.
struct GlyphText: View {
    var refs: [GlyphRef]
    var px: Double
    var wraps = true
    /// What VoiceOver reads (the drawing itself has no text).
    var accessibilityText = ""

    var body: some View {
        GlyphRunLayout(refs: refs, px: px, wraps: wraps) {
            Canvas { ctx, size in
                let run = GlyphRun(refs, px: px, width: size.width, wraps: wraps)
                let k = px / max(run.items.map { $0.shape.band.height }.max() ?? 1, 1)
                for item in run.items {
                    var c = ctx
                    let g = item.shape
                    c.translateBy(x: item.rect.minX, y: item.rect.minY)
                    c.scaleBy(x: k, y: k)
                    c.translateBy(x: -(g.box.minX - 0.8), y: -(g.band.midY - (item.rect.height / k) / 2))
                    for piece in g.pieces {
                        c.fill(Path(piece.path), with: .color(piece.fill ?? GlyphRun.colors[item.tone.rawValue]))
                    }
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(accessibilityText))
    }
}
