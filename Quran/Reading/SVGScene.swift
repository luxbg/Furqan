import SwiftUI

/// A mushaf page (or the frame art) as drawable shapes: every path, rect, ellipse and circle, with its transform, fill and stroke, in
/// document order. Groups with an id keep their transform and the range of shapes inside them, so a region (`md-page-inner`) can be
/// drawn, measured (`bbox`, like the SVG `getBBox`) and its words found without a DOM.
nonisolated struct SVGScene {
    struct Op {
        var path: CGPath
        /// Shape space -> document space (the root svg's user space).
        var ctm: CGAffineTransform
        /// nil = no paint. `fillExplicit`: the file sets it (a word's state colour never overrides it).
        var fill: Color?
        var fillExplicit: Bool
        var stroke: Color?
        var strokeWidth: CGFloat
        var cap: CGLineCap
        var join: CGLineJoin
        /// The `md-word-*` / `md-aya-mark-*` group the shape sits in, and the line group it sits in.
        var word: String?
        var line: String?
    }

    struct Group {
        /// The group's own space -> document space (its transform attribute included).
        var ctm: CGAffineTransform
        var ops: Range<Int>
        var attrs: [String: String]
    }

    var ops: [Op] = []
    var groups: [String: Group] = [:]
    /// Line groups (`md-line-NN`) in document order.
    var lines: [String] = []
    /// Attributes of the root svg element (viewBox).
    var rootAttrs: [String: String] = [:]

    /// The default fill of a shape that sets none (the page web view's `.crop { fill: #FFF }`). Drawn in the page shade's ink.
    static let defaultFill = Color.white

    /// Bounding box of the shapes `range`, each moved by `transform(op)`, exact (tight) bounds of the curves.
    func bbox(_ range: Range<Int>, _ transform: (Int) -> CGAffineTransform) -> CGRect {
        var box = CGRect.null
        for i in range {
            var t = transform(i)
            if let moved = ops[i].path.copy(using: &t) { box = box.union(moved.boundingBoxOfPath) }
        }
        return box
    }

    /// The bounds in document space of the shapes at `indices`.
    func bbox(of indices: [Int]) -> CGRect {
        indices.reduce(.null) { $0.union(bbox($1..<$1 + 1) { ops[$0].ctm }) }
    }

    /// `getBBox` of the group `id`: in the group's own space (its transform attribute not applied).
    func bbox(of id: String, adjust: ((Int) -> CGAffineTransform)? = nil) -> CGRect? {
        guard let g = groups[id] else { return nil }
        let inv = g.ctm.inverted()
        return bbox(g.ops) { (adjust?($0) ?? ops[$0].ctm).concatenating(inv) }
    }

    // MARK: Parsing

    init() {}

    init?(data: Data) {
        let p = Parser()
        let xml = XMLParser(data: data)
        xml.delegate = p
        guard xml.parse() || !p.scene.ops.isEmpty else { return nil }
        self = p.scene
    }

    private final class Parser: NSObject, XMLParserDelegate {
        struct Style { var fill: Color? = SVGScene.defaultFill; var fillSet = false; var stroke: Color?; var width: CGFloat = 1; var cap = CGLineCap.butt; var join = CGLineJoin.miter }
        struct Frame { var ctm: CGAffineTransform; var style: Style; var id: String?; var start: Int; var attrs: [String: String]; var word: String?; var line: String? }
        var scene = SVGScene()
        var stack: [Frame] = []

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes a: [String: String]) {
            if stack.isEmpty { scene.rootAttrs = a }
            let parent = stack.last ?? Frame(ctm: .identity, style: Style(), id: nil, start: 0, attrs: [:], word: nil, line: nil)
            var f = parent
            f.start = scene.ops.count
            f.id = a["id"]
            f.attrs = a
            var local = CGAffineTransform.identity
            if name == "svg", !stack.isEmpty, let w = a["width"].flatMap(Double.init), let h = a["height"].flatMap(Double.init) {
                let x = a["x"].flatMap(Double.init) ?? 0, y = a["y"].flatMap(Double.init) ?? 0
                local = CGAffineTransform(translationX: x, y: y)
                if let vb = a["viewBox"]?.split(whereSeparator: { $0 == " " || $0 == "," }).compactMap({ Double($0) }), vb.count == 4, vb[2] > 0, vb[3] > 0 {
                    // preserveAspectRatio="none" on the surah frame: stretched to the box
                    local = CGAffineTransform(scaleX: w / vb[2], y: h / vb[3]).translatedBy(x: -vb[0], y: -vb[1]).concatenating(local)
                }
            }
            if let t = a["transform"] { local = local.concatenating(Self.transform(t)) }
            f.ctm = local.concatenating(parent.ctm)
            applyStyle(a, to: &f.style)
            if let id = f.id {
                if id.hasPrefix("md-word-") || id.hasPrefix("md-aya-mark-") { f.word = id }
                if id.hasPrefix("md-line-") { f.line = id; scene.lines.append(id) }
            }
            if let path = shape(name, a) {
                scene.ops.append(Op(path: path, ctm: f.ctm, fill: f.style.fill, fillExplicit: f.style.fillSet, stroke: f.style.stroke,
                                    strokeWidth: f.style.width, cap: f.style.cap, join: f.style.join, word: f.word, line: f.line))
            }
            stack.append(f)
        }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            guard let f = stack.popLast() else { return }
            if let id = f.id, name == "g" || name == "svg" { scene.groups[id] = Group(ctm: f.ctm, ops: f.start..<scene.ops.count, attrs: f.attrs) }
        }

        func applyStyle(_ a: [String: String], to s: inout Style) {
            if let v = a["fill"] { s.fill = Self.color(v); s.fillSet = true }
            if let v = a["stroke"] { s.stroke = Self.color(v) }
            if let v = a["stroke-width"].flatMap(Double.init) { s.width = CGFloat(v) }
            if let v = a["stroke-linecap"] { s.cap = v == "round" ? .round : v == "square" ? .square : .butt }
            if let v = a["stroke-linejoin"] { s.join = v == "round" ? .round : v == "bevel" ? .bevel : .miter }
        }

        func shape(_ name: String, _ a: [String: String]) -> CGPath? {
            func n(_ k: String) -> CGFloat { CGFloat(a[k].flatMap(Double.init) ?? 0) }
            switch name {
            case "path": return a["d"].map { SVGPath.parse(ArraySlice(Array($0.utf8))) }
            case "rect":
                let r = CGRect(x: n("x"), y: n("y"), width: n("width"), height: n("height")), rx = n("rx")
                return rx > 0 ? CGPath(roundedRect: r, cornerWidth: rx, cornerHeight: a["ry"] == nil ? rx : n("ry"), transform: nil) : CGPath(rect: r, transform: nil)
            case "ellipse": return CGPath(ellipseIn: CGRect(x: n("cx") - n("rx"), y: n("cy") - n("ry"), width: 2 * n("rx"), height: 2 * n("ry")), transform: nil)
            case "circle": return CGPath(ellipseIn: CGRect(x: n("cx") - n("r"), y: n("cy") - n("r"), width: 2 * n("r"), height: 2 * n("r")), transform: nil)
            default: return nil
            }
        }

        static func color(_ v: String) -> Color? {
            guard v.hasPrefix("#") else { return nil }  // "none"
            var h = String(v.dropFirst())
            if h.count == 3 { h = h.map { "\($0)\($0)" }.joined() }
            return h.lowercased() == "ffffff" ? SVGScene.defaultFill : Color(hex: h)  // white written out is page ink too (ayah numbers)
        }

        /// `translate(a b) scale(a b) rotate(a cx cy) matrix(...)`, applied right to left like the SVG attribute.
        static func transform(_ s: String) -> CGAffineTransform {
            var result = CGAffineTransform.identity
            var rest = Substring(s)
            while let open = rest.firstIndex(of: "("), let close = rest.firstIndex(of: ")") {
                let name = rest[..<open].trimmingCharacters(in: .whitespaces.union(.init(charactersIn: ",")))
                let v = rest[rest.index(after: open)..<close].split(whereSeparator: { $0 == " " || $0 == "," }).compactMap { Double($0) }.map { CGFloat($0) }
                var t = CGAffineTransform.identity
                switch name {
                case "translate" where !v.isEmpty: t = CGAffineTransform(translationX: v[0], y: v.count > 1 ? v[1] : 0)
                case "scale" where !v.isEmpty: t = CGAffineTransform(scaleX: v[0], y: v.count > 1 ? v[1] : v[0])
                case "rotate" where !v.isEmpty:
                    t = CGAffineTransform(rotationAngle: v[0] * .pi / 180)
                    if v.count == 3 { t = CGAffineTransform(translationX: -v[1], y: -v[2]).concatenating(t).concatenating(CGAffineTransform(translationX: v[1], y: v[2])) }
                case "matrix" where v.count == 6: t = CGAffineTransform(a: v[0], b: v[1], c: v[2], d: v[3], tx: v[4], ty: v[5])
                default: break
                }
                result = t.concatenating(result)  // later items are applied first: the list reads outermost to innermost
                rest = rest[rest.index(after: close)...]
            }
            return result
        }
    }
}
