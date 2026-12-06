import SwiftUI

/// Where everything of a mushaf page goes in a view of a given size: the same arithmetic the page web view does with its flex rows,
/// `getBBox` calls and viewBox crops, done on a parsed `SVGScene`. Pure, so it can be tested without drawing.
nonisolated struct PageGeometry {
    enum Align: String { case xMin, xMid, xMax
        var fraction: CGFloat { self == .xMin ? 0 : self == .xMax ? 1 : 0.5 }
    }

    /// A cropped region: the part of the page (`viewBox`, page units) shown in `box` (view points), fitted like `meet`.
    struct Crop {
        var viewBox: CGRect
        var box: CGRect
        var alignX: CGFloat = 0.5, alignY: CGFloat = 0.5

        /// Page units -> view points.
        var transform: CGAffineTransform {
            let s = min(box.width / viewBox.width, box.height / viewBox.height)
            let tx = box.minX + alignX * (box.width - viewBox.width * s) - viewBox.minX * s
            let ty = box.minY + alignY * (box.height - viewBox.height * s) - viewBox.minY * s
            return CGAffineTransform(a: s, b: 0, c: 0, d: s, tx: tx, ty: ty)
        }
    }

    struct Frame { var x, y, w, h, inset: CGFloat }
    struct OpenerNumber { var text: String; var rect: CGRect; var leading: Bool }

    // Document changes the page makes to itself before measuring: line spacing, and the opener pages' re-pitching.
    var lineShift: [String: CGFloat] = [:]
    var nameScale: (range: Range<Int>, transform: CGAffineTransform)?
    var frame: Frame?
    var frameTransform = CGAffineTransform.identity

    var surah: Crop?, juz: Crop?, footer: Crop?, content: Crop?, hizb: Crop?
    /// The hizb marker's art (a group of the frame art) and where its centre sits in page units.
    var hizbArt: (id: String, centre: CGPoint)?
    var openerNumber: OpenerNumber?
    /// Where the page's text sits in page units, and the content crop's box; tests read them.
    var textBox = CGRect.zero
    var headerPadding = (left: CGFloat(0), right: CGFloat(0))

    /// The phone page (one page, no frame): points of margin, header and footer rows, and page-unit padding above and below the text.
    /// `band` (a notch phone) is the height of the strip beside the Dynamic Island: the names sit on its shoulders with our clock between them
    /// on one row below it (`PhoneLayout.rowCentre`), and the text starts `rowGap` below that row's centre. 0 = a thin header row with the clock in it.
    enum Phone {
        static let rowGap: CGFloat = 14, shoulderGap: CGFloat = 140, cornerInset: CGFloat = 8, shoulderName: CGFloat = 16
        static let margin: CGFloat = 6, header: CGFloat = 18, footer: CGFloat = 18, headerGlyph: CGFloat = 11, pad: CGFloat = 2
    }

    static let frameY: CGFloat = 48.3, frameXOdd: CGFloat = 21.5, frameXEven: CGFloat = 68, bleed: CGFloat = 3

    /// The final transform of shape `i`: its own, the page's line shifts, and the opener's surah-name scale.
    func transform(of i: Int, in s: SVGScene) -> CGAffineTransform {
        var t = s.ops[i].ctm
        if let n = nameScale, n.range.contains(i) { t = t.concatenating(n.transform) }
        if let l = s.ops[i].line, let dy = lineShift[l], dy != 0 { t = t.concatenating(CGAffineTransform(translationX: 0, y: dy)) }
        return t
    }

    /// `scale`: device pixels per point. A crop's box lands on whole device pixels, as the web view paints its svg elements.
    init(scene s: SVGScene, art: SVGScene?, page: Int, opener: Bool, align: Align, size: CGSize, scale deviceScale: CGFloat = 1, phone: Bool = false, band: CGFloat = 0) {
        // flex items are laid out on a 1/64 grid; the web view paints them with both edges on device pixels
        func snappedEdges(_ r: CGRect) -> CGRect {
            let x0 = (r.minX * deviceScale).rounded() / deviceScale, y0 = (r.minY * deviceScale).rounded() / deviceScale
            return CGRect(x: x0, y: y0, width: (r.maxX * deviceScale).rounded() / deviceScale - x0, height: (r.maxY * deviceScale).rounded() / deviceScale - y0)
        }
        // the origin lands on a device pixel, the size is kept
        func snapped(_ r: CGRect) -> CGRect {
            CGRect(x: (r.minX * deviceScale).rounded() / deviceScale, y: (r.minY * deviceScale).rounded() / deviceScale, width: r.width, height: r.height)
        }
        let hasFrame = !opener && !phone && art?.groups["pf-frame"] != nil
        func lineBox(_ id: String) -> CGRect { let b = s.bbox(of: id) ?? .null; return b.isNull ? .zero : b }
        var centres: [(center: CGFloat, shift: CGFloat)] = []

        // 1. Extra air between lines: each is moved down by its index times 3% of the first line's height.
        if s.lines.count >= 2 && !phone {
            let gap = lineBox(s.lines[0]).height * 0.03
            for (i, l) in s.lines.enumerated() {
                centres.append((lineBox(l).midY, CGFloat(i) * gap))
                lineShift[l, default: 0] += CGFloat(i) * gap
            }
        }

        // 2. The frame follows the line spacing so it still wraps the last line.
        if hasFrame, let g = art?.groups["pf-frame"], let size = g.attrs["data-size"]?.split(separator: " ").compactMap({ Double($0) }), size.count == 2 {
            let x = page % 2 == 1 ? Self.frameXOdd : Self.frameXEven
            let fh = CGFloat(size[1]) + (centres.last?.shift ?? 0)
            frame = Frame(x: x, y: Self.frameY, w: CGFloat(size[0]), h: fh, inset: CGFloat(Double(g.attrs["data-inset"] ?? "0") ?? 0))
            frameTransform = CGAffineTransform(scaleX: 1, y: fh / CGFloat(size[1])).concatenating(CGAffineTransform(translationX: x, y: Self.frameY))
        }

        // 3. Opener pages: one line pitch for both, the surah name set back to a regular page's size, rows on an even pitch.
        if opener {
            let nameLine = s.lines.first { s.groups[$0]?.attrs["data-type"] == "surah-name" }
            let textLines = s.lines.filter { s.groups[$0]?.attrs["data-type"] == "text" }
            let before = self
            if let nameLine, textLines.count > 1, let inner = s.bbox(of: "md-page-inner", adjust: { before.transform(of: $0, in: s) }) {
                let pitch = 0.1028 * inner.width * 1.03
                lineShift[nameLine, default: 0] += -0.575 * pitch
                let line = s.groups[nameLine]!
                if let frameW = s.groups["md-surah-frame"]?.attrs["width"].flatMap(Double.init),
                   let nameG = s.groups.filter({ $0.key.hasPrefix("md-non-quranic-") && line.ops.contains($0.value.ops.lowerBound) && !$0.value.ops.isEmpty })
                       .min(by: { $0.value.ops.lowerBound < $1.value.ops.lowerBound }) {
                    let k = CGFloat(frameW) / 252
                    let nb = s.bbox(of: nameG.key) ?? .zero
                    let (cx, cy) = (nb.midX, nb.midY)
                    nameScale = (nameG.value.ops, CGAffineTransform(translationX: -cx, y: -cy).concatenating(CGAffineTransform(scaleX: k, y: k)).concatenating(CGAffineTransform(translationX: cx, y: cy)))
                }
                var c0: CGFloat?
                for (k, l) in s.lines.filter({ ["text", "bismillah"].contains(s.groups[$0]?.attrs["data-type"]) }).enumerated() {
                    let center = lineBox(l).midY
                    if c0 == nil { c0 = center }
                    lineShift[l, default: 0] += c0! + CGFloat(k) * pitch - center
                }
            }
        }

        // 3b. Phone: the text fills the width; the height left over goes between the lines, evenly (glyphs never stretch).
        if phone, s.lines.count >= 2 {
            let before = self
            if let inner = s.bbox(of: "md-page-inner", adjust: { before.transform(of: $0, in: s) }), !inner.isNull, inner.width > 0 {
                let k = max(size.width - 2 * Phone.margin, 1) / inner.width
                let room = max(size.height - (band > 0 ? PhoneLayout.rowCentre(height: size.height, band: band) + Phone.rowGap : Phone.header) - Phone.footer, 1) / k - (inner.height + 2 * Phone.pad)
                let n = CGFloat(s.lines.count)
                let extra = opener ? 0 : max(room, -0.05 * inner.height)  // a little tighter than the page's own pitch when the lower header needs it; the openers keep theirs (step 3) and sit centred
                for (i, l) in s.lines.enumerated() { lineShift[l, default: 0] += extra * CGFloat(i) / (n - 1) }
            }
        }

        // 4. The regions' boxes (padded by 1.5%), and the content crop widened to the frame and its crowns.
        let settled = self
        func region(_ id: String) -> (box: CGRect, view: CGRect)? {
            guard let box = s.bbox(of: id, adjust: { settled.transform(of: $0, in: s) }), !box.isNull else { return nil }
            let pad = max(box.width, box.height) * 0.015
            return (box, box.insetBy(dx: -pad, dy: -pad))
        }
        let sur = region("md-non-quranic-header-surah-name"), juzR = region("md-non-quranic-header-juz-name"),
            inner = region("md-page-inner"), num = region("md-non-quranic-page-number")
        var contentView = phone ? inner.map { $0.box.insetBy(dx: 0, dy: -Phone.pad) } : inner?.view
        if let inner, let f = frame {
            let b = inner.box
            let x0 = min(b.minX, f.x - Self.bleed), y0 = min(b.minY, f.y - Self.bleed)
            let x1 = max(b.maxX, f.x + f.w + Self.bleed), y1 = max(b.maxY, f.y + f.h + Self.bleed)
            contentView = CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
        }
        textBox = inner?.box ?? .zero

        // The hizb marker: art centred on its text, from the frame art (none without the frame).
        var hizbView: CGRect?, hizbBox: [CGFloat]?, hizbY: CGFloat = 0, onLeft = false
        if !phone, let hbox = s.bbox(of: "md-non-quranic-margin-juz-hisb"), !hbox.isNull, contentView != nil {
            let artID = hbox.height < 19.5 ? "pf-juz-art" : "pf-hizb-art"
            hizbBox = hasFrame ? art?.groups[artID]?.attrs["data-box"]?.split(separator: " ").compactMap { Double($0) }.map { CGFloat($0) } : nil
            let c = CGPoint(x: hbox.midX, y: hbox.midY)
            if let b = hizbBox, b.count == 4 {
                hizbArt = (artID, c)
                hizbView = CGRect(x: c.x + b[0], y: c.y + b[1], width: b[2], height: b[3])
            } else {
                let pad = max(hbox.width, hbox.height) * 0.1
                hizbView = hbox.insetBy(dx: -pad, dy: -pad)
            }
            var hy = hbox.midY
            if let best = centres.min(by: { abs($0.center - hy) < abs($1.center - hy) }) { hy += best.shift }
            hizbY = hy
            let pageW = Double(s.rootAttrs["viewBox"]?.split(whereSeparator: { $0 == " " || $0 == "," }).compactMap { Double($0) }.dropFirst(2).first ?? 0)
            onLeft = hbox.midX < CGFloat(pageW) / 2
        }

        // 5. The page's rows, as the web view lays them out: header 22 pt (25 on openers), content, footer 12.
        let headerH: CGFloat = phone ? (band > 0 ? PhoneLayout.rowCentre(height: size.height, band: band) + Phone.rowGap : Phone.header) : opener ? 25 : 22, footerH: CGFloat = phone ? Phone.footer : opener ? 25 : 14
        let rowW = size.width, rowH = max(size.height - headerH - footerH, 0)
        var W = rowW, H = rowH, baseX: CGFloat = 0
        var contentBox = CGRect(x: 0, y: headerH, width: W, height: H)
        if phone {
            baseX = Phone.margin; W = rowW - 2 * baseX
            contentBox = CGRect(x: baseX, y: headerH, width: W, height: H)
        } else if opener {
            let boxW = min(W, H * 0.61)
            baseX = align.fraction * (W - boxW)
            contentBox = CGRect(x: baseX, y: headerH + H * 0.2, width: boxW, height: H * 0.8)
            W = boxW
        }
        if let cv = contentView {
            content = Crop(viewBox: cv, box: snapped(contentBox), alignX: align.fraction, alignY: opener && !phone ? 0 : 0.5)
            let scale = min(W / cv.width, H / cv.height)
            let used = cv.width * scale
            let offX = align.fraction * (W - used), offY = (H - cv.height * scale) / 2
            let textLeft = offX + (textBox.minX - cv.minX) * scale, textRight = textLeft + textBox.width * scale
            var edgeL = textLeft, edgeR = textRight
            if let f = frame { edgeL = offX + (f.x + f.inset - cv.minX) * scale; edgeR = edgeL + (f.w - 2 * f.inset) * scale }
            // CSS lengths land on a 1/64 grid (rounded down)
            func q(_ v: CGFloat) -> CGFloat { (v * 64).rounded(.down) / 64 }
            headerPadding = (q(baseX + edgeL), q(rowW - baseX - edgeR))

            // header: two crops, `min(208, 40%)` wide and 26 tall, space-between with the frame, else centred with a gap
            if phone {
                let shoulder = (rowW - Phone.shoulderGap) / 2  // screen edge to island
                let edge = band > 0 ? Phone.cornerInset : baseX
                let w = band > 0 ? max(shoulder - 2 * edge, 40) : min(120, 0.4 * rowW)  // a name is centred in its shoulder and shrinks only if it would clip
                let gh = band > 0 ? Phone.shoulderName : Phone.headerGlyph
                let y = band > 0 ? PhoneLayout.rowCentre(height: size.height, band: band) - gh / 2 : 3
                if let sur { surah = Crop(viewBox: sur.view, box: snapped(CGRect(x: edge, y: y, width: w, height: gh)), alignX: band > 0 ? 0.5 : 0) }
                if let juzR { juz = Crop(viewBox: juzR.view, box: snapped(CGRect(x: rowW - edge - w, y: y, width: w, height: gh)), alignX: band > 0 ? 0.5 : 1) }
            } else if !opener {
                let cw = rowW - headerPadding.left - headerPadding.right
                // the gap holds in both layouts, and the crops shrink to leave it
                let gap = q(min(360, 0.3 * cw)), w = q(min(208, 0.4 * cw, (cw - gap) / 2))
                let x1: CGFloat, x2: CGFloat
                if frame != nil { x1 = headerPadding.left; x2 = rowW - headerPadding.right - w }
                else { x1 = headerPadding.left + (cw - (2 * w + gap)) / 2; x2 = x1 + w + gap }
                if let sur { surah = Crop(viewBox: sur.view, box: snapped(CGRect(x: x1, y: 2, width: w, height: 26))) }
                if let juzR { juz = Crop(viewBox: juzR.view, box: snapped(CGRect(x: x2, y: 2, width: w, height: 26))) }
            }
            // footer: the page number, 22 x 12, centred between the text's edges; opener pages a numeral at one end instead
            let fl = q(baseX + textLeft), fr = q(rowW - baseX - textRight), top = size.height - footerH
            if opener {
                let leading = page != 1
                let area = CGRect(x: fl, y: top, width: max(rowW - fl - fr, 0), height: footerH - 2)
                openerNumber = OpenerNumber(text: page == 1 ? "١" : "٢", rect: area, leading: leading)
            } else if let num {
                footer = Crop(viewBox: num.view, box: snapped(phone ? CGRect(x: (rowW - 24) / 2, y: top + 3, width: 24, height: 12) : CGRect(x: fl + (rowW - fl - fr - 22) / 2, y: top, width: 22, height: 12)))
            }

            // hizb marker: in the margin outside the frame, drawn at page scale if it fits, hidden if there is no room
            if let hv = hizbView {
                let margin = onLeft ? edgeL : W - edgeR
                let yPx = offY + (hizbY - cv.minY) * scale
                let gap = 2 * scale
                var host: CGRect?
                if let b = hizbBox, b.count == 4 {
                    let size = b[2] * min(scale, (margin - gap - 2) / b[2])
                    if size >= 16 {
                        let k = size / b[2]
                        host = CGRect(x: onLeft ? edgeL - gap - size : edgeR + gap, y: yPx + b[1] * k, width: size, height: b[3] * k)
                    }
                } else {
                    let size = min(70, margin - 4)
                    if size >= 16 { host = CGRect(x: onLeft ? 2 : W - 2 - size, y: yPx - size / 2, width: size, height: size) }
                }
                if let host { hizb = Crop(viewBox: hv, box: snapped(host.offsetBy(dx: 0, dy: headerH))) }
            }
        }
    }
}
