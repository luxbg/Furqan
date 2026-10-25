import SwiftUI
import WebKit

/// Renders a full mushaf page - running headers, page number, and
/// Quranic text - as independently-cropped regions within a SINGLE
/// WKWebView. Each region is a `<use>` reference into one shared,
/// hidden copy of the page's SVG markup, so the document (hundreds of
/// glyph paths) is parsed once per page instead of once per region:
/// that redundant 4x re-parse - not the crop or the layout - was what
/// page turns were actually spending their time on.
struct MushafPageView: NSViewRepresentable {
    let svgURL: URL
    /// Pages 1-2 only: give the Quranic text more crop padding than
    /// normal pages (0.03) so it reads a bit smaller/less zoomed.
    var isOpenerPage: Bool = false
    /// Live-recitation word masking, driven by `RecitationProgress`.
    /// `.unmasked` (the default) leaves every word at its normal color -
    /// no recitation session in progress, or this page's ayahs are already
    /// fully revealed for the session.
    var wordDisplayState: WordDisplayState = .unmasked
    /// Counted-mistake words that have been recited: tinted red (never revealed early; a hidden one shows the error line).
    var mistakeIDs: Set<String> = []
    /// A red (counted-mistake) word was clicked: its SVG id and its rect in this web view's coordinates.
    var onMistakeTap: (String, CGRect, NSView) -> Void = { _, _, _ in }
    /// Where the Quranic text sits horizontally inside the page's frame.
    /// Facing pages pin their text to the inner edge so the gap between
    /// the two blocks of text stays fixed however wide the window is.
    var textAlign: TextAlign = .center

    enum TextAlign: String {
        case center = "xMidYMid", leading = "xMinYMid", trailing = "xMaxYMid"
    }

    enum WordDisplayState: Equatable {
        case unmasked
        /// `revealedIDs` empty means every word on the page is hidden
        /// (not yet reached). `highlightedIDs` (a slot can be more than one
        /// SVG glyph - see `WordSlot.svgElementIds`) are always also
        /// included in `revealedIDs`.
        ///
        /// `errorIDs`: a hidden word the reciter is halted on - stays
        /// hidden, only its placeholder is tinted.
        case masked(revealedIDs: Set<String>, highlightedIDs: Set<String>, errorIDs: Set<String>, frontierIDs: Set<String>)
    }

    /// The only tunable knob for pages 1-2 - not used by any other page.
    private enum OpenerLayout {
        static let contentPadFraction: Double = 0.015
    }

    private func jsonLiteral<T: Encodable>(_ value: T) -> String {
        (try? JSONEncoder().encode(value)).flatMap { String(data: $0, encoding: .utf8) } ?? "null"
    }

    /// JS call that fully applies `state` to whichever md-word-* elements
    /// need it - see `__applyWordMask`/`__clearWordMask` in the page's own
    /// script for what actually runs.
    private func wordMaskJSCall(for state: WordDisplayState) -> String {
        let mistakes = "__mistakeSet = {}; \(jsonLiteral(Array(mistakeIDs))).forEach(function (id) { __mistakeSet[id] = true; });"
        return mistakes + wordMaskJSCall(masking: state)
    }

    private func wordMaskJSCall(masking state: WordDisplayState) -> String {
        switch state {
        case .unmasked:
            return "__clearWordMask();"
        case .masked(let revealedIDs, let highlightedIDs, let errorIDs, let frontierIDs):
            let revealedJSON = jsonLiteral(Array(revealedIDs))
            let highlightedJSON = jsonLiteral(Array(highlightedIDs))
            let errorJSON = jsonLiteral(Array(errorIDs))
            let frontierJSON = jsonLiteral(Array(frontierIDs))
            return "__applyWordMask(\(revealedJSON), \(highlightedJSON), \(errorJSON), \(frontierJSON));"
        }
    }

    func makeNSView(context: Context) -> WKWebView {
        let webView = WKWebView()
        webView.setValue(false, forKey: "drawsBackground")
        webView.navigationDelegate = context.coordinator
        context.coordinator.webView = webView
        Self.liveWebViews.add(context.coordinator)
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        context.coordinator.onMistakeTap = onMistakeTap
        guard context.coordinator.loadedURL == svgURL, context.coordinator.loadedAlign == textAlign else {
            context.coordinator.loadedURL = svgURL
            context.coordinator.loadedAlign = textAlign
            loadFreshPage(into: webView, context: context)
            return
        }

        guard context.coordinator.appliedWordDisplayState != wordDisplayState
            || context.coordinator.appliedMistakeIDs != mistakeIDs else { return }
        context.coordinator.appliedWordDisplayState = wordDisplayState
        context.coordinator.appliedMistakeIDs = mistakeIDs
        webView.evaluateJavaScript(wordMaskJSCall(for: wordDisplayState))
    }

    /// Pages 1-2's SVGs ship without the running header and page number
    /// the other pages carry, so they're drawn as plain text instead.
    private var openerHeaderHTML: String {
        guard isOpenerPage else { return "" }
        let surah = svgURL.lastPathComponent.hasPrefix("001") ? "الفاتحة" : "البقرة"
        return #"<span class="opener-text">\#(surah)</span><span class="opener-text">الجزء ١</span>"#
    }

    private var openerFooterHTML: String {
        guard isOpenerPage else { return "" }
        let number = svgURL.lastPathComponent.hasPrefix("001") ? "١" : "٢"
        return #"<span class="opener-text">\#(number)</span>"#
    }

    private func loadFreshPage(into webView: WKWebView, context: Context) {
        guard let svgMarkup = try? String(contentsOf: svgURL, encoding: .utf8) else { return }
        let inlinedSVG = svgMarkup.replacingOccurrences(
            of: #"^\s*<\?xml[^>]*\?>"#,
            with: "",
            options: .regularExpression
        )
        let html = """
        <!doctype html>
        <html><head><meta charset="utf-8">
        <style>
        @keyframes __errPulse { 0%, 100% { opacity: 1; } 50% { opacity: 0.4; } }
        html, body { margin: 0; padding: 0; width: 100%; height: 100%; overflow: hidden; background: transparent; }
        .source { position: absolute; visibility: hidden; width: 0; height: 0; }
        .page { display: flex; flex-direction: column; width: 100%; height: 100%; box-sizing: border-box; gap: 2px; }
        .header-row { flex: 0 0 30px; display: flex; align-items: center; justify-content: center; gap: min(360px, 30%); padding: 6px 10px 0; box-sizing: border-box; }
        .header-row svg { width: min(160px, 40%); height: 30px; }
        .content-row { flex: 1 1 auto; min-height: 0; position: relative; }
        #crop-content { display: block; width: 100%; height: 100%; }
        #crop-hizbMarker { position: absolute; width: 70px; height: 70px; }
        .footer-row { flex: 0 0 14px; display: flex; align-items: center; justify-content: center; padding-bottom: 6px; box-sizing: border-box; }
        .footer-row svg { width: 22px; height: 14px; }
        .crop { fill: #FFFFFF; visibility: hidden; }
        .opener-text { font: 17px 'Geeza Pro', 'Al Nile', serif; color: #C7C2B8; white-space: nowrap; }
        .header-row:has(.opener-text) { justify-content: space-between; }
        .header-row:has(.opener-text) svg, .footer-row:has(.opener-text) svg { display: none; }
        .footer-row:has(.opener-text) { justify-content: \(svgURL.lastPathComponent.hasPrefix("001") ? "flex-end" : "flex-start"); }
        </style></head><body>
        <div class="source">\(inlinedSVG)</div>
        <div class="page">
            <div class="header-row">
                <svg class="crop" id="crop-surahNameHeader"><use href="#md-non-quranic-header-surah-name"/></svg>
                <svg class="crop" id="crop-juzNameHeader"><use href="#md-non-quranic-header-juz-name"/></svg>
                \(openerHeaderHTML)
            </div>
            <div class="content-row">
                <svg class="crop" id="crop-content" preserveAspectRatio="\(isOpenerPage ? textAlign.rawValue.replacingOccurrences(of: "YMid", with: "YMin") : textAlign.rawValue) meet"><use href="#md-page-inner"/></svg>
                <svg class="crop" id="crop-hizbMarker"><use href="#md-non-quranic-margin-juz-hisb"/></svg>
            </div>
            <div class="footer-row">
                <svg class="crop" id="crop-pageNumberFooter"><use href="#md-non-quranic-page-number"/></svg>
                \(openerFooterHTML)
            </div>
        </div>
        <script>
        // Live-recitation word masking. Operates on the original md-word-*
        // <g> elements (inside the hidden .source div, never displayed
        // directly) - inline styles set here render through the <use
        // href="#md-page-inner"> clone in #crop-content, since a <use>
        // instance carries inline style set on its referenced element.
        // Global (not wrapped in the IIFE below) so later calls from
        // evaluateJavaScript can reach them after the initial load.
        // Placeholder line - a stand-in "notebook rule" shown under a
        // stretch of not-yet-recited words, so masked text leaves a
        // visible slot rather than a gap. One line per masked *run*
        // spanning consecutive hidden words on a line (bridging the
        // inter-word gaps so it reads as one continuous rule, not a
        // dashed one) - a run breaks wherever a revealed/highlighted word
        // interrupts it. Lines are pooled per md-line-* group and appended
        // there, so they clone into the <use href="#md-page-inner"> the
        // same way word glyphs do.
        //
        // Geometry (per-word bbox, per-line baseline y) is expensive -
        // getBBox forces layout - so it's computed once via
        // __initWordGeometry, called eagerly right after page load
        // (below) rather than lazily on the first mask call. Doing it
        // lazily meant the *first* recite tap paid for that layout pass
        // synchronously, which is what made the very first word-hide feel
        // slow to catch up.
        // Each md-line-* group interleaves md-word-* glyphs with
        // md-aya-mark-* ornaments (the circular ayah-number markers) as
        // plain siblings, in reading order. `items` merges both, sorted
        // left-to-right, so a mark - whether it sits between two hidden
        // words or right at a line's outer edge - always breaks a run
        // instead of being invisible to it. That both keeps the rule from
        // being drawn under a marker's ornament and stops a run from
        // being clipped short of the marker's true edge (a run bounded by
        // word boxes alone would fall short of a line's real start/end
        // whenever the outermost item on that side is a marker, not a
        // word - that was the "line doesn't start at the true edge" bug).
        var __wordLines = null; // [{ lineEl, items: [{kind, id?, x, right}], y, strokeWidth, pool: [line] }]
        // The page's outer text-column margins - every fully-justified
        // line's outermost ink should reach both, but per-line/per-word
        // bboxes wobble by a pixel or two depending on which glyph or
        // ornament happens to sit at the edge (kashida stretching isn't
        // pixel-identical letter to letter). Snapping each line's
        // outermost run to this shared margin - only when it's already
        // close, see __edgeSnapTolerance below - is what makes a fully
        // masked line "start under the first word" instead of stopping a
        // hair short of it.
        var __columnLeft = null;
        var __columnRight = null;

        function __initWordGeometry() {
            if (__wordLines) return;
            __wordLines = [];
            var lineEls = document.querySelectorAll('.source [id^="md-line-"]');
            for (var i = 0; i < lineEls.length; i++) {
                var lineEl = lineEls[i];
                var items = [];
                var children = lineEl.children;
                for (var c = 0; c < children.length; c++) {
                    var child = children[c];
                    if (/^md-word-/.test(child.id)) {
                        var box = child.getBBox();
                        items.push({ kind: 'word', id: child.id, x: box.x, right: box.x + box.width });
                    } else if (/^md-aya-mark-/.test(child.id)) {
                        var mbox = child.getBBox();
                        var mpad = mbox.width * 0.15;
                        items.push({ kind: 'mark', x: mbox.x - mpad, right: mbox.x + mbox.width + mpad });
                    }
                }
                items.sort(function(a, b) { return a.x - b.x; });
                var lineBox = lineEl.getBBox();
                __wordLines.push({
                    lineEl: lineEl,
                    items: items,
                    y: lineBox.y + lineBox.height + lineBox.height * 0.06,
                    strokeWidth: Math.max(lineBox.height * 0.012, 0.4),
                    pool: []
                });
                if (items.length > 0) {
                    var first = items[0].x;
                    var last = items[items.length - 1].right;
                    __columnLeft = (__columnLeft === null) ? first : Math.min(__columnLeft, first);
                    __columnRight = (__columnRight === null) ? last : Math.max(__columnRight, last);
                }
            }
        }

        // mode: 0 neutral placeholder, 1 error (red pulse), 2 frontier tick.
        function __styleSegment(seg, mode) {
            seg.setAttribute('stroke', mode === 1 ? '#D9453B' : '#C7C2B8');
            seg.setAttribute('stroke-opacity', mode === 1 ? '0.85' : (mode === 2 ? '0.55' : '0.2'));
            seg.style.animation = mode === 1 ? '__errPulse 1s ease-in-out infinite' : '';
        }

        function __poolSegment(line, index) {
            if (line.pool[index]) return line.pool[index];
            var seg = document.createElementNS('http://www.w3.org/2000/svg', 'line');
            seg.setAttribute('y1', line.y);
            seg.setAttribute('y2', line.y);
            seg.setAttribute('stroke', '#C7C2B8');
            seg.setAttribute('stroke-opacity', '0.2');
            seg.setAttribute('stroke-width', line.strokeWidth);
            seg.setAttribute('stroke-linecap', 'round');
            seg.style.visibility = 'hidden';
            line.lineEl.appendChild(seg);
            line.pool[index] = seg;
            return seg;
        }

        var __mistakeSet = {};
        function __applyWordMask(revealedIds, highlightedIds, errorIds, frontierIds) {
            __initWordGeometry();
            var errorSet = {};
            for (var e = 0; e < (errorIds || []).length; e++) { errorSet[errorIds[e]] = true; }
            var frontierSet = {};
            for (var f = 0; f < (frontierIds || []).length; f++) { frontierSet[frontierIds[f]] = true; }
            var revealedSet = {};
            for (var i = 0; i < revealedIds.length; i++) { revealedSet[revealedIds[i]] = true; }
            var highlightedSet = {};
            for (var h = 0; h < highlightedIds.length; h++) { highlightedSet[highlightedIds[h]] = true; }
            function isHidden(id) { return !revealedSet[id] && !highlightedSet[id]; }
            // Only snap to the shared column edge when the line's own
            // outermost item is already within this tolerance of it -
            // otherwise this is a genuinely short line (e.g. the last
            // line of a surah, never fully justified) and should stay as
            // measured rather than being stretched to the full margin.
            var edgeSnapTolerance = __columnLeft !== null
                ? (__columnRight - __columnLeft) * 0.15
                : 0;

            for (var li = 0; li < __wordLines.length; li++) {
                var line = __wordLines[li];
                var n = line.items.length;
                var used = 0;
                var runStart = null, runEnd = null;
                // Hidden words get no placeholder rule - only a halted
                // word gets a (flashing red) line.
                function flushRun() { runStart = null; }
                for (var k = 0; k < n; k++) {
                    var item = line.items[k];
                    if (item.kind === 'word' && isHidden(item.id)) {
                        var x1 = (k === 0 && item.x - __columnLeft < edgeSnapTolerance)
                            ? __columnLeft : item.x;
                        var x2 = (k === n - 1 && __columnRight - item.right < edgeSnapTolerance)
                            ? __columnRight : item.right;
                        if (errorSet[item.id]) {
                            var eseg = __poolSegment(line, used++);
                            __styleSegment(eseg, 1);
                            eseg.setAttribute('x1', x1);
                            eseg.setAttribute('x2', x2);
                            eseg.style.visibility = 'visible';
                        } else {
                            if (runStart === null) runStart = x1;
                            runEnd = x2;
                        }
                    } else {
                        flushRun();
                    }
                }
                flushRun();
                for (var p = used; p < line.pool.length; p++) {
                    line.pool[p].style.visibility = 'hidden';
                }
            }

            var all = document.querySelectorAll('.source [id^="md-word-"]');
            for (var j = 0; j < all.length; j++) {
                var el = all[j];
                if (highlightedSet[el.id]) {
                    el.style.visibility = 'visible';
                    el.style.fill = __mistakeSet[el.id] ? '#D9453B' : '#FFC94A';
                } else if (revealedSet[el.id]) {
                    el.style.visibility = 'visible';
                    el.style.fill = __mistakeSet[el.id] ? '#D9453B' : '';
                } else {
                    el.style.visibility = 'hidden';
                }
            }
        }
        function __clearWordMask() {
            var all = document.querySelectorAll('.source [id^="md-word-"]');
            for (var i = 0; i < all.length; i++) {
                all[i].style.visibility = '';
                all[i].style.fill = __mistakeSet[all[i].id] ? '#D9453B' : '';
            }
            if (__wordLines) {
                for (var li = 0; li < __wordLines.length; li++) {
                    var pool = __wordLines[li].pool;
                    for (var p = 0; p < pool.length; p++) pool[p].style.visibility = 'hidden';
                }
            }
        }
        // Extra air between Quranic lines: each md-line-* group is nudged
        // down by (index * gap) before any bbox is measured, so every
        // later measurement (crop box, word geometry) already includes it.
        var __lineShifts = [];
        function __spaceLines() {
            var lines = document.querySelectorAll('.source [id^="md-line-"]');
            if (lines.length < 2) return;
            var gap = lines[0].getBBox().height * 0.03;
            for (var i = 0; i < lines.length; i++) {
                var b = lines[i].getBBox();
                __lineShifts.push({ center: b.y + b.height / 2, shift: i * gap });
                lines[i].setAttribute('transform', 'translate(0 ' + (i * gap) + ') ' + (lines[i].getAttribute('transform') || ''));
            }
        }

        // The hizb/quarter marker lives in the page's outer margin beside
        // whichever line it falls on. Sized and placed from the content's
        // rendered box so it shrinks into the available margin (and hides
        // when there is none) instead of overlapping the text.
        var __hizb = null, __page = null;
        function __layoutHizb() {
            if (!__page) return;
            var row = document.querySelector('.content-row');
            var W = row.clientWidth, H = row.clientHeight;
            var fullW = W, baseX = 0;
            if (\(isOpenerPage)) {
                // Pages 1-2 render at the same scale as a full page (the
                // aspect of a regular page's crop) instead of stretching
                // their short content to the whole width.
                var boxW = Math.min(W, H * 0.61);
                baseX = __page.align === 'xMinYMid' ? 0 : (__page.align === 'xMaxYMid' ? W - boxW : (W - boxW) / 2);
                var ch = document.getElementById('crop-content');
                // Frame top sits a quarter of the way down, so pages 1 and
                // 2 line up with each other (not centered on their ink).
                ch.style.marginTop = (H * 0.2) + 'px';
                ch.style.height = (H * 0.8) + 'px';
                ch.style.width = boxW + 'px';
                ch.style.marginLeft = baseX + 'px';
                W = boxW;
            }
            var cb = __page.contentBox;
            var scale = Math.min(W / cb.width, H / cb.height);
            var used = cb.width * scale;
            var offX = __page.align === 'xMinYMid' ? 0 : (__page.align === 'xMaxYMid' ? W - used : (W - used) / 2);
            var offY = (H - cb.height * scale) / 2;
            var textLeft = offX + (__page.textX - cb.x) * scale;
            var textRight = textLeft + __page.textWidth * scale;
                        var hrow = document.querySelector('.header-row'), frow = document.querySelector('.footer-row');
            hrow.style.paddingLeft = frow.style.paddingLeft = (baseX + textLeft) + 'px';
            hrow.style.paddingRight = frow.style.paddingRight = (fullW - baseX - textRight) + 'px';
            if (!__hizb) return;
            var margin = __hizb.onLeft ? textLeft : W - textRight;
            var size = Math.min(70, margin - 4);
            var host = __hizb.host;
            if (size < 16) { host.style.visibility = 'hidden'; return; }
            host.style.width = size + 'px';
            host.style.height = size + 'px';
            host.style.top = (offY + (__hizb.y - cb.y) * scale - size / 2) + 'px';
            host.style.left = __hizb.onLeft ? '2px' : '';
            host.style.right = __hizb.onLeft ? '' : '2px';
            host.style.visibility = 'visible';
        }
        window.addEventListener('resize', __layoutHizb);

        // Hit test for a click on a red (counted-mistake) word (called from native: the SwiftUI overlay above the
        // web views takes the click itself). The words live in the hidden .source copy and are drawn through <use>,
        // so it works by geometry: client point -> the crop's viewBox space -> each mistake word's own space,
        // against its bbox. Returns the word's id and client rect, or null.
        function __hitMistake(cx, cy) {
            var crop = document.getElementById('crop-content');
            var inner = document.getElementById('md-page-inner');
            if (!crop || !inner || !crop.getScreenCTM() || !inner.getCTM()) return null;
            var cropToClient = crop.getScreenCTM();
            var pt = new DOMPoint(cx, cy).matrixTransform(cropToClient.inverse());
            var innerToRoot = inner.getCTM();
            for (var id in __mistakeSet) {
                var el = document.querySelector('.source [id="' + id + '"]');
                if (!el || !el.getCTM()) continue;
                var wordToInner = innerToRoot.inverse().multiply(el.getCTM());
                var local = pt.matrixTransform(wordToInner.inverse());
                var b = el.getBBox();
                var pad = Math.max(b.width, b.height) * 0.15;
                if (local.x < b.x - pad || local.x > b.x + b.width + pad || local.y < b.y - pad || local.y > b.y + b.height + pad) continue;
                var toClient = cropToClient.multiply(wordToInner);
                var xs = [], ys = [];
                [[b.x, b.y], [b.x + b.width, b.y], [b.x, b.y + b.height], [b.x + b.width, b.y + b.height]].forEach(function(c) {
                    var q = new DOMPoint(c[0], c[1]).matrixTransform(toClient);
                    xs.push(q.x); ys.push(q.y);
                });
                var x0 = Math.min.apply(null, xs), y0 = Math.min.apply(null, ys);
                return { id: id, x: x0, y: y0, w: Math.max.apply(null, xs) - x0, h: Math.max.apply(null, ys) - y0 };
            }
            return null;
        }

        (function() {
            __spaceLines();
            if (\(isOpenerPage)) {
                // Open the gap between the surah-name frame and the first
                // line of text, matching the reference app's spacing.
                var nameLine = document.querySelector('.source [data-type="surah-name"]');
                var textLines = document.querySelectorAll('.source g[id^="md-line-"][data-type="text"]');
                if (nameLine && textLines.length > 1) {
                    // One on-screen line pitch for both opener pages (the two
                    // SVGs scale differently), as a fraction of the crop width.
                    var innerBox = document.getElementById('md-page-inner').getBBox();
                    var pitch = 0.1028 * innerBox.width * 1.03;
                    nameLine.setAttribute('transform', 'translate(0 ' + (-0.575 * pitch) + ') ' + (nameLine.getAttribute('transform') || ''));
                    // The opener SVGs' frames are narrower than a regular page's
                    // (200-219 vs 245 units) yet drawn at the same width, so
                    // the surah name comes out oversized. Scale the name back
                    // to a regular page's size, keeping the frame as is.
                    var frameEl = nameLine.querySelector('svg');
                    var nameG = nameLine.querySelector(':scope > g');
                    if (frameEl && nameG) {
                        var k = parseFloat(frameEl.getAttribute('width')) / 252;
                        var nb = nameG.getBBox();
                        var cx = nb.x + nb.width / 2, cy = nb.y + nb.height / 2;
                        nameG.setAttribute('transform', 'translate(' + cx + ' ' + cy + ') scale(' + k + ') translate(' + (-cx) + ' ' + (-cy) + ')');
                    }
                    // Page 2 has a bismillah row (not an ayah) above its first
                    // ayah, which the SVG spaces differently from page 1. Put
                    // every row on one even pitch so both pages line up.
                    var rows = document.querySelectorAll('.source g[id^="md-line-"][data-type="text"], .source g[id^="md-line-"][data-type="bismillah"]');
                    var c0 = null;
                    for (var k = 0; k < rows.length; k++) {
                        var rb = rows[k].getBBox();
                        var center = rb.y + rb.height / 2;
                        if (c0 === null) c0 = center;
                        var delta = (c0 + k * pitch) - center;
                        rows[k].setAttribute('transform', 'translate(0 ' + delta + ') ' + (rows[k].getAttribute('transform') || ''));
                    }
                }
            }
            var regions = [
                ['md-non-quranic-header-surah-name', 'crop-surahNameHeader'],
                ['md-non-quranic-header-juz-name', 'crop-juzNameHeader'],
                ['md-page-inner', 'crop-content'],
                ['md-non-quranic-page-number', 'crop-pageNumberFooter']
            ];
            var contentBox = null, textBox = null;
            regions.forEach(function(entry) {
                var target = document.getElementById(entry[0]);
                var host = document.getElementById(entry[1]);
                if (!target || !host) return;
                var box = target.getBBox();
                var padFraction = (\(isOpenerPage) && entry[1] === 'crop-content') ? \(OpenerLayout.contentPadFraction) : 0.015;
                var pad = Math.max(box.width, box.height) * padFraction;
                var viewBox = [box.x - pad, box.y - pad, box.width + pad * 2, box.height + pad * 2];
                host.setAttribute('viewBox', viewBox.join(' '));
                host.style.visibility = 'visible';
                if (entry[1] === 'crop-content') {
                    contentBox = { x: viewBox[0], y: viewBox[1], width: viewBox[2], height: viewBox[3] };
                    textBox = box;
                }
            });

            if (contentBox) {
                __page = { contentBox: contentBox, textWidth: textBox.width, textX: textBox.x, align: '\(textAlign.rawValue)' };
            }
            var hizbTarget = document.getElementById('md-non-quranic-margin-juz-hisb');
            var hizbHost = document.getElementById('crop-hizbMarker');
            if (hizbTarget && hizbHost && contentBox) {
                var hbox = hizbTarget.getBBox();
                var hpad = Math.max(hbox.width, hbox.height) * 0.1;
                hizbHost.setAttribute('viewBox', [
                    hbox.x - hpad, hbox.y - hpad,
                    hbox.width + hpad * 2, hbox.height + hpad * 2
                ].join(' '));
                var hy = hbox.y + hbox.height / 2;
                // Follow the shifted line the marker sits beside.
                var best = null;
                __lineShifts.forEach(function(l) {
                    if (!best || Math.abs(l.center - hy) < Math.abs(best.center - hy)) best = l;
                });
                if (best) hy += best.shift;
                var pageWidth = document.querySelector('.source svg').viewBox.baseVal.width;
                __hizb = {
                    host: hizbHost, y: hy,
                    onLeft: hbox.x + hbox.width / 2 < pageWidth / 2
                };
            }
            __layoutHizb();
        })();
        __initWordGeometry();
        \(wordMaskJSCall(for: wordDisplayState))
        </script>
        </body></html>
        """
        webView.loadHTMLString(html, baseURL: svgURL.deletingLastPathComponent())
        context.coordinator.appliedWordDisplayState = wordDisplayState
        context.coordinator.appliedMistakeIDs = mistakeIDs
    }

    private static let liveWebViews = NSHashTable<Coordinator>.weakObjects()

    /// Is the mouse (now) over a red word on any page? If so reports it to that page's `onMistakeTap` and
    /// calls `completion(true)`; otherwise `completion(false)`.
    static func hitTestMistake(atWindowPoint windowPoint: NSPoint? = nil, completion: @escaping (Bool) -> Void) {
        let candidates = liveWebViews.allObjects.compactMap { c -> (Coordinator, WKWebView, CGPoint)? in
            guard let view = c.webView, let window = view.window, !view.isHiddenOrHasHiddenAncestor else { return nil }
            let p = view.convert(windowPoint ?? window.mouseLocationOutsideOfEventStream, from: nil)
            return view.bounds.contains(p) ? (c, view, p) : nil
        }
        func next(_ rest: ArraySlice<(Coordinator, WKWebView, CGPoint)>) {
            guard let (coordinator, view, p) = rest.first else { return completion(false) }
            view.evaluateJavaScript("__hitMistake(\(p.x), \(p.y))") { result, _ in
                guard let hit = result as? [String: Any], let id = hit["id"] as? String,
                      let x = (hit["x"] as? NSNumber)?.doubleValue, let y = (hit["y"] as? NSNumber)?.doubleValue,
                      let w = (hit["w"] as? NSNumber)?.doubleValue, let h = (hit["h"] as? NSNumber)?.doubleValue
                else { return next(rest.dropFirst()) }
                coordinator.onMistakeTap(id, CGRect(x: x, y: y, width: w, height: h), view)
                completion(true)
            }
        }
        next(candidates[...])
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    /// `WKWebView.navigationDelegate` is a weak reference the web view
    /// itself doesn't retain, so this needs to live somewhere with a
    /// stronger lifetime than the delegate assignment - `Coordinator`
    /// just tracks which URL is currently loaded, to skip reloading a
    /// page whose SVG hasn't changed. The crop-positioning script now
    /// runs inline as part of the page's own HTML (see `updateNSView`)
    /// instead of being dispatched separately after `didFinish`, so it
    /// executes as part of the same initial load instead of a follow-up
    /// native-to-JS round trip - that extra round trip was the visible
    /// gap during which the page sat fully hidden.
    final class Coordinator: NSObject, WKNavigationDelegate {
        weak var webView: WKWebView?
        var onMistakeTap: (String, CGRect, NSView) -> Void = { _, _, _ in }

        var loadedURL: URL?
        var loadedAlign: TextAlign?
        var appliedWordDisplayState: WordDisplayState?
        var appliedMistakeIDs: Set<String> = []
    }
}

