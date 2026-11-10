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
    /// The red of a mistake word and its underline; the page script and the tests read it from here.
    static let mistakeRedHex = "#E5534B"

    let svgURL: URL
    /// Pages 1-2 only: give the Quranic text more crop padding than
    /// normal pages (0.03) so it reads a bit smaller/less zoomed.
    var isOpenerPage: Bool = false
    /// Where the Quranic text sits horizontally inside the page's frame.
    /// Facing pages pin their text to the inner edge so the gap between
    /// the two blocks of text stays fixed however wide the window is.
    var textAlign: TextAlign = .center
    /// Glyph id -> `WordRenderState` raw value, for the words to mask or colour; nil shows the page as it is.
    var wordStates: [String: Int]?
    /// What VoiceOver calls the page, e.g. "Quran page 415".
    var accessibilityLabel = ""
    /// A red word was tapped: its glyph id and its rect in this web view's coordinates. Returns whether it was handled (a popover opened).
    var onMistakeTap: (String, CGRect, NSView) -> Bool = { _, _, _ in false }
    /// Names a mistake word for VoiceOver (reason, word), asked only when VoiceOver reads it. nil = mistakes are not
    /// tappable on this page right now (no session, an overlay is open, or the page is not on screen): no elements then.
    var mistakeSpeech: ((String) -> (title: String, word: String)?)?

    enum TextAlign: String {
        case center = "xMidYMid", leading = "xMinYMid", trailing = "xMaxYMid"
    }

    /// The only tunable knob for pages 1-2 - not used by any other page.
    private enum OpenerLayout {
        static let contentPadFraction: Double = 0.015
    }

    func makeNSView(context: Context) -> PageContainer {
        let container = PageContainer()
        let webView = container.web
        webView.setValue(false, forKey: "drawsBackground")
        webView.navigationDelegate = context.coordinator
        context.coordinator.webView = webView
        context.coordinator.access = container.access
        container.coordinator = context.coordinator
        container.access.fallbackFocus = webView
        container.access.onLayout = { [weak c = context.coordinator] in c?.refreshAccessibility() }
        Self.liveWebViews.add(context.coordinator)
        return container
    }

    func updateNSView(_ container: PageContainer, context: Context) {
        let webView = container.web
        webView.setAccessibilityLabel(accessibilityLabel)
        context.coordinator.onMistakeTap = onMistakeTap
        context.coordinator.setMistakeSpeech(mistakeSpeech)
        guard context.coordinator.loadedURL != svgURL || context.coordinator.loadedAlign != textAlign else {
            context.coordinator.apply(wordStates, to: webView)
            return
        }
        context.coordinator.loadedURL = svgURL
        context.coordinator.loadedAlign = textAlign
        context.coordinator.isLoaded = false
        context.coordinator.generation += 1
        container.access.show([])
        context.coordinator.latest = wordStates
        context.coordinator.sent = wordStates
        loadFreshPage(into: webView, context: context)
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

    /// Frame and hizb-marker art shared by every page (scripts/page_frame/build.py writes it), read once.
    private static let frameArt: String = {
        let url = Bundle.main.url(forResource: "PageFrameArt", withExtension: "svg")
            ?? Bundle.main.url(forResource: "PageFrameArt", withExtension: "svg", subdirectory: "Resources")
        return url.flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
    }()

    /// The frame's outer rectangle in page units: odd pages sit left of even ones.
    private enum FrameLayout {
        static let y = 48.3
        static let xOdd = 21.5, xEven = 68.0
        static let bleed = 3.0   // the lotus crowns poke out past the nominal edge
    }

    private func loadFreshPage(into webView: WKWebView, context: Context) {
        guard let svgMarkup = try? String(contentsOf: svgURL, encoding: .utf8) else { return }
        let inlinedSVG = svgMarkup.replacingOccurrences(
            of: #"^\s*<\?xml[^>]*\?>"#,
            with: "",
            options: .regularExpression
        )
        let page = Int(svgURL.lastPathComponent.prefix(3)) ?? 0
        let hasFrame = !isOpenerPage && !Self.frameArt.isEmpty
        let frameX = page % 2 == 1 ? FrameLayout.xOdd : FrameLayout.xEven
        let frameArtMarkup = hasFrame ? Self.frameArt : ""
        let frameUse = hasFrame ? ##"<use id="pf-frame-use" href="#pf-frame"/>"## : ""
        let hizbUse = hasFrame ? ##"<use id="pf-hizb-use" href="#pf-hizb-art"/>"## : ""
        let html = """
        <!doctype html>
        <html><head><meta charset="utf-8">
        <style>
        html, body { margin: 0; padding: 0; width: 100%; height: 100%; overflow: hidden; background: transparent; }
        .source { position: absolute; visibility: hidden; width: 0; height: 0; }
        .page { display: flex; flex-direction: column; width: 100%; height: 100%; box-sizing: border-box; gap: 0; }
        .header-row { flex: 0 0 22px; min-height: 0; display: flex; align-items: flex-end; justify-content: center; gap: min(360px, 30%); padding: 2px 10px 0; box-sizing: border-box; }
        /* 1.3x: the row keeps its 22px (20 art + 2 padding), so the page does not move; the art grows up into the empty space above */
        .header-row svg { width: min(208px, 40%); height: 26px; }
        .content-row { flex: 1 1 auto; min-height: 0; position: relative; }
        #crop-content { display: block; width: 100%; height: 100%; }
        #crop-hizbMarker { position: absolute; width: 70px; height: 70px; }
        .footer-row { flex: 0 0 12px; display: flex; align-items: center; justify-content: center; padding-bottom: 2px; box-sizing: border-box; }
        .footer-row svg { width: 22px; height: 12px; }
        .crop { fill: #FFFFFF; visibility: hidden; }
        .opener-text { font: 17px 'Geeza Pro', 'Al Nile', serif; color: #C7C2B8; white-space: nowrap; }
        .header-row:has(.opener-text) { justify-content: space-between; min-height: auto; flex-basis: 20px; }
        /* 1.3x by transform: layout (and so the page) stays as it was */
        .header-row .opener-text { display: inline-block; transform: scale(1.3); }
        .header-row .opener-text:first-of-type { transform-origin: left bottom; }
        .header-row .opener-text:last-of-type { transform-origin: right bottom; }
        .header-row:has(.opener-text) svg, .footer-row:has(.opener-text) svg { display: none; }
        .footer-row:has(.opener-text) { justify-content: \(svgURL.lastPathComponent.hasPrefix("001") ? "flex-end" : "flex-start"); }
        </style></head><body>
        <div class="source">\(inlinedSVG)\(frameArtMarkup)</div>
        <div class="page">
            <div class="header-row">
                <svg class="crop" id="crop-surahNameHeader"><use href="#md-non-quranic-header-surah-name"/></svg>
                <svg class="crop" id="crop-juzNameHeader"><use href="#md-non-quranic-header-juz-name"/></svg>
                \(openerHeaderHTML)
            </div>
            <div class="content-row">
                <svg class="crop" id="crop-content" preserveAspectRatio="\(isOpenerPage ? textAlign.rawValue.replacingOccurrences(of: "YMid", with: "YMin") : textAlign.rawValue) meet">\(frameUse)<use href="#md-page-inner"/></svg>
                <svg class="crop" id="crop-hizbMarker">\(hizbUse)<use href="#md-non-quranic-margin-juz-hisb"/></svg>
            </div>
            <div class="footer-row">
                <svg class="crop" id="crop-pageNumberFooter"><use href="#md-non-quranic-page-number"/></svg>
                \(openerFooterHTML)
            </div>
        </div>
        <script>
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
        var __hizb = null, __page = null, __frame = null;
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
            // With the frame, the headers hug its outer edges and the marker sits in the margin outside it.
            var edgeL = textLeft, edgeR = textRight;
            if (__frame) { edgeL = offX + (__frame.x + __frame.inset - cb.x) * scale; edgeR = edgeL + (__frame.w - 2 * __frame.inset) * scale; }
            var hrow = document.querySelector('.header-row'), frow = document.querySelector('.footer-row');
            hrow.style.paddingLeft = (baseX + edgeL) + 'px';
            hrow.style.paddingRight = (fullW - baseX - edgeR) + 'px';
            if (__frame) hrow.style.justifyContent = 'space-between';
            frow.style.paddingLeft = (baseX + textLeft) + 'px';
            frow.style.paddingRight = (fullW - baseX - textRight) + 'px';
            if (!__hizb) return;
            var margin = __hizb.onLeft ? edgeL : W - edgeR;
            var host = __hizb.host, yPx = offY + (__hizb.y - cb.y) * scale, bx = __hizb.box;
            // bx: the marker art's box around the centre of its text, in page units; drawn at page scale if it fits
            var gap = 2 * scale;  // the marker sits just outside the frame
            var size = bx ? bx[2] * Math.min(scale, (margin - gap - 2) / bx[2]) : Math.min(70, margin - 4);
            if (size < 16) { host.style.visibility = 'hidden'; return; }
            if (bx) {
                var k = size / bx[2];
                host.style.width = size + 'px';
                host.style.height = (bx[3] * k) + 'px';
                host.style.top = (yPx + bx[1] * k) + 'px';
                host.style.left = (__hizb.onLeft ? edgeL - gap - size : edgeR + gap) + 'px';
                host.style.right = '';
                host.style.visibility = 'visible';
                return;
            } else {
                host.style.width = size + 'px';
                host.style.height = size + 'px';
                host.style.top = (yPx - size / 2) + 'px';
            }
            host.style.left = __hizb.onLeft ? '2px' : '';
            host.style.right = __hizb.onLeft ? '' : '2px';
            host.style.visibility = 'visible';
        }
        window.addEventListener('resize', __layoutHizb);

        (function() {
            __spaceLines();
            if (\(hasFrame)) {
                // The frame grows with the line spacing so it still wraps the last line.
                var art = document.getElementById('pf-frame');
                var sz = art.getAttribute('data-size').split(' ').map(Number);
                var shift = __lineShifts.length ? __lineShifts[__lineShifts.length - 1].shift : 0;
                var fh = sz[1] + shift;
                document.getElementById('pf-frame-use').setAttribute('transform',
                    'translate(\(frameX) \(FrameLayout.y)) scale(1 ' + (fh / sz[1]) + ')');
                // the art may sit inset in its box (data-inset): the headers and marker follow the visible edge
                __frame = { x: \(frameX), y: \(FrameLayout.y), w: sz[0], h: fh, inset: parseFloat(art.getAttribute('data-inset') || 0) };
            }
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
                if (entry[1] === 'crop-content' && __frame) {
                    // Crop to the frame (plus its crowns), not just the text.
                    var bl = \(FrameLayout.bleed);
                    var fx0 = Math.min(box.x, __frame.x - bl), fy0 = Math.min(box.y, __frame.y - bl);
                    var fx1 = Math.max(box.x + box.width, __frame.x + __frame.w + bl);
                    var fy1 = Math.max(box.y + box.height, __frame.y + __frame.h + bl);
                    viewBox = [fx0, fy0, fx1 - fx0, fy1 - fy0];
                }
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
                // Two-row text (juz, full hizb) gets the tall cartouche; quarter and sajda markers keep the arch.
                var hizbArt = document.getElementById(hbox.height < 19.5 ? 'pf-juz-art' : 'pf-hizb-art');
                var artBox = hizbArt ? hizbArt.getAttribute('data-box').split(' ').map(Number) : null;
                if (artBox) {
                    // Frame art for the marker, centred on its text.
                    var hcx = hbox.x + hbox.width / 2, hcy = hbox.y + hbox.height / 2;
                    var hu = document.getElementById('pf-hizb-use');
                    hu.setAttribute('href', '#' + hizbArt.id);
                    hu.setAttribute('transform', 'translate(' + hcx + ' ' + hcy + ')');
                    hizbHost.setAttribute('viewBox', [hcx + artBox[0], hcy + artBox[1], artBox[2], artBox[3]].join(' '));
                } else {
                    hizbHost.setAttribute('viewBox', [
                        hbox.x - hpad, hbox.y - hpad,
                        hbox.width + hpad * 2, hbox.height + hpad * 2
                    ].join(' '));
                }
                var hy = hbox.y + hbox.height / 2;
                // Follow the shifted line the marker sits beside.
                var best = null;
                __lineShifts.forEach(function(l) {
                    if (!best || Math.abs(l.center - hy) < Math.abs(best.center - hy)) best = l;
                });
                if (best) hy += best.shift;
                var pageWidth = document.querySelector('.source svg').viewBox.baseVal.width;
                __hizb = {
                    host: hizbHost, y: hy, box: artBox,
                    onLeft: hbox.x + hbox.width / 2 < pageWidth / 2
                };
            }
            __layoutHizb();
        })();

        // Word masking during recitation. Edits to the hidden source copy reach the rendered <use> copy. An underline is a rect
        // in the word's line group, so it survives the word being masked and moves with the line.
        var __wordStates = {};
        // The dimmed colour of words ahead (eye on).
        var __AHEAD = '#8A857B';
        var __FILL = { 2: '\(Self.mistakeRedHex)', 4: '#6FB3F2', 5: '#FFC94A', 6: __AHEAD };
        var __still = false;
        // The line's bottom edge from its words alone, so a rect we added earlier cannot move it.
        function __lineBottom(line) {
            var bottom = -Infinity;
            for (var c = line.firstElementChild; c; c = c.nextElementSibling) {
                if (/-underline$/.test(c.id)) continue;
                var b = c.getBBox();
                bottom = Math.max(bottom, b.y + b.height);
            }
            return bottom;
        }
        function __applyWord(id, state) {
            var el = document.getElementById(id);
            if (!el) return;
            el.style.opacity = (state === 1 || state === 3) ? '0' : '';
            el.style.fill = __FILL[state] || '';
            el.style.filter = '';  // none at rest: any filter rasterises the glyphs and softens them
            var old = document.getElementById(id + '-underline');
            if (old) old.remove();
            if (state !== 3) return;
            var b = el.getBBox();
            var line = el.parentNode;
            var r = document.createElementNS('http://www.w3.org/2000/svg', 'rect');
            r.setAttribute('id', id + '-underline');
            r.setAttribute('x', b.x);
            r.setAttribute('y', __lineBottom(line));
            r.setAttribute('width', b.width);
            r.setAttribute('height', 1.2);
            r.setAttribute('fill', '\(Self.mistakeRedHex)');
            line.appendChild(r);
        }
        // Words appearing (the eye on, or recited) resolve out of a soft blur one after another in reading order, and the eye
        // going back fades them all at once. A live mistake (state 3) is a hidden glyph plus a red underline: nothing of the
        // glyph to fade, so its underline simply appears; with the eye on it fades in as a red word. Driven from JS: a CSS
        // transition cannot do this, because the rendered <use> copies are rebuilt on every style change. Reduce Motion:
        // instant, and read live.
        var __REVEAL = { stagger: \(RevealTiming.stagger), duration: \(RevealTiming.duration), maxStep: \(RevealTiming.maxStep), blur: \(RevealTiming.blur), settle: \(RevealTiming.settle), out: \(RevealTiming.outDuration) };
        // WebKit takes a CSS filter on an SVG element only as url(#...): a few blur strengths, used only during the entrance.
        (function() {
            var svg = document.createElementNS('http://www.w3.org/2000/svg', 'svg');
            svg.setAttribute('width', 0); svg.setAttribute('height', 0); svg.style.position = 'absolute';
            var f = '';
            for (var k = 1; k <= 8; k++) f += '<filter id="rv-b' + k + '" x="-30%" y="-30%" width="160%" height="160%"><feGaussianBlur stdDeviation="' + (__REVEAL.blur * k / 8) + '"/></filter>';
            svg.innerHTML = '<defs>' + f + '</defs>';
            document.body.appendChild(svg);
        })();
        // __items: the words animating. __cur: where each stands right now (opacity, blur step), so a change of mind
        // continues from there instead of jumping.
        var __items = {}, __cur = {}, __raf = 0, __lineOrder = null;
        // Tests replace these two to step the clock by hand.
        var __clock = function() { return performance.now(); }, __autoRun = true;
        var __motion = matchMedia('(prefers-reduced-motion: reduce)');
        __still = __motion.matches;
        __motion.addEventListener('change', function(e) {
            __still = e.matches;
            if (__still) Object.keys(__items).forEach(function(id) { var to = __items[id].to; delete __items[id]; delete __cur[id]; __applyWord(id, to); });
        });
        function __revealDelay(i, n) { return n <= 1 ? 0 : i * Math.min(__REVEAL.stagger / (n - 1), __REVEAL.maxStep); }
        // Rows top to bottom, right to left within a row (the page is always right to left).
        function __readingOrder(list) {
            if (!__lineOrder) {
                __lineOrder = {};
                document.querySelectorAll('.source [id^="md-line-"]').forEach(function(l, i) { __lineOrder[l.id] = i; });
            }
            list.forEach(function(it) {
                var el = document.getElementById(it.id);
                if (!el) { it.row = 0; it.x = 0; return; }
                var b = el.getBBox();
                it.row = __lineOrder[el.parentNode.id] || 0;
                it.x = b.x + b.width;
            });
            list.sort(function(a, b) { return a.row - b.row || b.x - a.x; });
        }
        // Only the animating words are touched, and a style is written only when its quantised value changed.
        function __step() {
            var now = __clock(), live = false;
            Object.keys(__items).forEach(function(id) {
                var it = __items[id], el = document.getElementById(id);
                if (!el) { delete __items[id]; delete __cur[id]; return; }
                var t = now - it.start - it.delay;
                live = true;
                if (t < 0) return;
                var p = t / it.dur;
                if (p >= 1) { delete __items[id]; delete __cur[id]; __applyWord(id, it.to); return; }
                var e = p * p * (3 - 2 * p);
                if (it.settle) {
                    var fill = 'rgb(' + [0, 1, 2].map(function(k) { return Math.round([255, 201, 74][k] + (255 - [255, 201, 74][k]) * e); }).join(',') + ')';
                    if (fill !== it.wFill) { el.style.fill = fill; it.wFill = fill; }
                    return;
                }
                var o = it.o0 + (it.o1 - it.o0) * e, k = Math.round(it.k0 + (it.k1 - it.k0) * e), oq = Math.round(o * 100) / 100;
                __cur[id] = { o: o, k: k };
                if (oq !== it.wo) { el.style.opacity = oq; it.wo = oq; }
                if (k !== it.wk) { el.style.filter = k ? 'url(#rv-b' + k + ')' : ''; it.wk = k; }
            });
            cancelAnimationFrame(__raf);
            if (live && __autoRun) __raf = requestAnimationFrame(__step);
        }
        function setWordStates(next) {
            var fades = [], ids = {};
            Object.keys(__wordStates).forEach(function(id) { ids[id] = 1; });
            Object.keys(next).forEach(function(id) { ids[id] = 1; });
            Object.keys(ids).forEach(function(id) {
                var was = __wordStates[id] || 0, to = next[id] || 0;
                if (was === to || !document.getElementById(id)) return;
                var cur = __cur[id];
                delete __items[id]; delete __cur[id];
                var hidden = was === 1 || was === 3;
                if (!__still && was === 5 && to === 0) fades.push({ id: id, to: to, settle: true });
                else if (!__still && hidden && (to === 0 || to === 2 || to === 5 || to === 6)) fades.push({ id: id, to: to, o0: cur ? cur.o : 0, o1: 1, k0: cur ? cur.k : 8, k1: 0 });
                else if (!__still && was === 6 && to === 1) fades.push({ id: id, to: to, o0: cur ? cur.o : 1, o1: 0, k0: cur ? cur.k : 0, k1: 0, out: true });
                else __applyWord(id, to);
            });
            __wordStates = next;
            if (!fades.length) return;
            var start = __clock(), ins = fades.filter(function(f) { return !f.out && !f.settle; });
            __readingOrder(ins);
            ins.forEach(function(f, i) { f.delay = __revealDelay(i, ins.length) * 1000; f.dur = __REVEAL.duration * 1000; });
            fades.forEach(function(f) {
                f.start = start;
                if (f.out) { f.delay = 0; f.dur = __REVEAL.out * 1000; }
                if (f.settle) { f.delay = 0; f.dur = __REVEAL.settle * 1000; }
                var el = document.getElementById(f.id);
                if (!f.settle) {
                    el.style.fill = f.out ? __AHEAD : (__FILL[f.to] || '');
                    f.wo = Math.round(f.o0 * 100) / 100; f.wk = Math.round(f.k0);
                    el.style.opacity = f.wo;
                    el.style.filter = f.wk ? 'url(#rv-b' + f.wk + ')' : '';
                    __cur[f.id] = { o: f.o0, k: f.k0 };
                }
                var underline = document.getElementById(f.id + '-underline');
                if (underline) underline.remove();
                __items[f.id] = f;
            });
            __step();
        }
        // Hit test for a click on a red or underlined word, i.e. a mistake whether the eye is on or off (called from native: the SwiftUI layer above the web views takes the click
        // itself). The words live in the hidden .source copy and are drawn through <use>, so it works by geometry:
        // client point -> the crop's viewBox space -> each such word's own space, against its bbox. Returns the id
        // and client rect of the red word nearest the point, or null.
        function __clientRect(id, cropToClient, wordToInner, b) {
            var toClient = cropToClient.multiply(wordToInner), xs = [], ys = [];
            [[b.x, b.y], [b.x + b.width, b.y], [b.x, b.y + b.height], [b.x + b.width, b.y + b.height]].forEach(function(c) {
                var q = new DOMPoint(c[0], c[1]).matrixTransform(toClient);
                xs.push(q.x); ys.push(q.y);
            });
            var x0 = Math.min.apply(null, xs), y0 = Math.min.apply(null, ys);
            return { x: x0, y: y0, w: Math.max.apply(null, xs) - x0, h: Math.max.apply(null, ys) - y0 };
        }
        function __isMistake(id) { return __wordStates[id] === \(WordRenderState.red.rawValue) || __wordStates[id] === \(WordRenderState.underlined.rawValue); }
        // Every mistake word's id and client rect, for VoiceOver.
        function __redRects() {
            var crop = document.getElementById('crop-content'), inner = document.getElementById('md-page-inner'), out = [];
            if (!crop || !inner || !crop.getScreenCTM() || !inner.getCTM()) return out;
            Object.keys(__wordStates).forEach(function(id) {
                var el = document.getElementById(id);
                if (!__isMistake(id) || !el || !el.getCTM()) return;
                var r = __clientRect(id, crop.getScreenCTM(), inner.getCTM().inverse().multiply(el.getCTM()), el.getBBox());
                r.id = id;
                out.push(r);
            });
            return out;
        }
        function __hitMistake(cx, cy) {
            var crop = document.getElementById('crop-content');
            var inner = document.getElementById('md-page-inner');
            if (!crop || !inner || !crop.getScreenCTM() || !inner.getCTM()) return null;
            var cropToClient = crop.getScreenCTM();
            var pt = new DOMPoint(cx, cy).matrixTransform(cropToClient.inverse());
            var innerToRoot = inner.getCTM();
            var best = null;
            for (var id in __wordStates) {
                if (!__isMistake(id)) continue;
                var el = document.getElementById(id);
                if (!el || !el.getCTM()) continue;
                var wordToInner = innerToRoot.inverse().multiply(el.getCTM());
                var local = pt.matrixTransform(wordToInner.inverse());
                var b = el.getBBox();
                var pad = Math.max(b.width, b.height) * 0.15;
                if (local.x < b.x - pad || local.x > b.x + b.width + pad || local.y < b.y - pad || local.y > b.y + b.height + pad) continue;
                var d = Math.hypot(local.x - (b.x + b.width / 2), local.y - (b.y + b.height / 2));
                if (best && best.d <= d) continue;
                var r = __clientRect(id, cropToClient, wordToInner, b);
                best = { id: id, d: d, x: r.x, y: r.y, w: r.w, h: r.h };
            }
            return best;
        }
        setWordStates(\(Self.json(wordStates)));
        </script>
        </body></html>
        """
        webView.loadHTMLString(html, baseURL: svgURL.deletingLastPathComponent())
    }

    private static let liveWebViews = NSHashTable<Coordinator>.weakObjects()

    /// Is the point (default: the mouse now) over a red word on any page? If so reports it to that page's `onMistakeTap`
    /// and calls `completion(true)`; otherwise `completion(false)`.
    static func hitTestMistake(atWindowPoint windowPoint: NSPoint? = nil, completion: @escaping (Bool) -> Void) {
        let candidates = liveWebViews.allObjects.compactMap { c -> (Coordinator, WKWebView, CGPoint)? in
            guard let view = c.webView, let window = view.window, !view.isHiddenOrHasHiddenAncestor else { return nil }
            let p = view.convert(windowPoint ?? window.mouseLocationOutsideOfEventStream, from: nil)
            return view.bounds.contains(p) ? (c, view, p) : nil
        }
        func next(_ rest: ArraySlice<(Coordinator, WKWebView, CGPoint)>) {
            guard let (coordinator, view, p) = rest.first else { return completion(false) }
            view.callAsyncJavaScript("return __hitMistake(x, y)", arguments: ["x": p.x, "y": p.y], in: nil, in: .page) { result in
                guard case .success(let value) = result, let hit = value as? [String: Any], let id = hit["id"] as? String,
                      let x = (hit["x"] as? NSNumber)?.doubleValue, let y = (hit["y"] as? NSNumber)?.doubleValue,
                      let w = (hit["w"] as? NSNumber)?.doubleValue, let h = (hit["h"] as? NSNumber)?.doubleValue,
                      coordinator.onMistakeTap(id, CGRect(x: x, y: y, width: w, height: h), view)
                else { return next(rest.dropFirst()) }
                completion(true)
            }
        }
        next(candidates[...])
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    fileprivate static func json(_ states: [String: Int]?) -> String {
        guard let data = try? JSONEncoder().encode(states ?? [:]) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }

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
        weak var access: MistakeAccessLayer?
        private var mistakeSpeech: ((String) -> (title: String, word: String)?)?
        var onMistakeTap: (String, CGRect, NSView) -> Bool = { _, _, _ in false }
        var loadedURL: URL?
        var loadedAlign: TextAlign?
        var isLoaded = false
        var latest: [String: Int]?
        var sent: [String: Int]?

        func apply(_ states: [String: Int]?, to webView: WKWebView) {
            latest = states
            guard isLoaded, states != sent else { return }
            sent = states
            webView.evaluateJavaScript("setWordStates(\(MushafPageView.json(states)))") { [weak self] _, _ in self?.refreshAccessibility() }
        }

        func setMistakeSpeech(_ speech: ((String) -> (title: String, word: String)?)?) {
            let changed = (speech == nil) != (mistakeSpeech == nil)
            mistakeSpeech = speech
            if changed { refreshAccessibility() }
        }

        /// Bumped when the page changes: a lookup that started on the old page must not land on the new one.
        var generation = 0

        /// One real, focusable view per mistake word on screen, laid over the word (VoiceOver and keyboard reach it; Space
        /// or Return opens the popover). The layer ignores the mouse, so it never takes a click from the page. Views
        /// are reused and VoiceOver is told only when the set of words changes, so focus stays where it is.
        func refreshAccessibility() {
            guard let web = webView, let layer = access else { return }
            guard isLoaded, mistakeSpeech != nil else { layer.show([]); return }
            let token = generation
            web.callAsyncJavaScript("return __redRects()", arguments: [:], in: nil, in: .page) { [weak self, weak layer] result in
                guard let self, let layer, token == self.generation, self.mistakeSpeech != nil,
                      case .success(let value) = result, let list = value as? [[String: Any]] else { return }
                let words: [(id: String, rect: CGRect)] = list.compactMap { d in
                    guard let id = d["id"] as? String, let x = (d["x"] as? NSNumber)?.doubleValue, let y = (d["y"] as? NSNumber)?.doubleValue,
                          let w = (d["w"] as? NSNumber)?.doubleValue, let h = (d["h"] as? NSNumber)?.doubleValue else { return nil }
                    let rect = CGRect(x: x, y: y, width: w, height: h)
                    return layer.bounds.intersects(rect) ? (id, rect) : nil  // never one off screen
                }
                layer.show(words) { id, rect in
                    // Both read the current state when asked: the language, the rect after a reflow.
                    MistakeKey(id: id, speech: { [weak self] in self?.mistakeSpeech?(id) }, press: { [weak self] rect in
                        guard let self, let web = self.webView else { return false }
                        return self.onMistakeTap(id, rect, web)
                    })
                }
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            isLoaded = true
            apply(latest, to: webView)
            refreshAccessibility()
        }
    }
}


/// The page's web view plus a layer of VoiceOver elements for its mistake words.
final class PageContainer: NSView {
    let web = WKWebView()
    let access = MistakeAccessLayer()
    weak var coordinator: MushafPageView.Coordinator?
    init() {
        super.init(frame: .zero)
        for v in [web, access] { v.autoresizingMask = [.width, .height]; addSubview(v) }
    }
    required init?(coder: NSCoder) { nil }
    override func layout() {
        super.layout()
        web.frame = bounds
        access.frame = bounds
    }
}

/// Transparent and click-through (never takes a mouse event); holds one `MistakeKey` per mistake word on screen.
final class MistakeAccessLayer: NSView {
    var onLayout: (() -> Void)?
    /// Where keyboard focus goes when the key that had it goes away and no other key is left.
    weak var fallbackFocus: NSView?
    private var keys: [String: MistakeKey] = [:]
    override var isFlipped: Bool { true }  // the page's client coordinates
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }
    override func layout() { super.layout(); onLayout?() }

    /// In Tab order, which is reading order.
    var words: [MistakeKey] { subviews.compactMap { $0 as? MistakeKey } }

    /// Reading order: rows top to bottom, within a row right to left (the page is always right to left).
    static func readingOrder(_ a: [(id: String, rect: CGRect)]) -> [(id: String, rect: CGRect)] {
        var rows: [[(id: String, rect: CGRect)]] = []
        for w in a.sorted(by: { $0.rect.midY < $1.rect.midY }) {
            if let first = rows.last?.first, w.rect.midY - first.rect.midY < first.rect.height / 2 { rows[rows.count - 1].append(w) } else { rows.append([w]) }
        }
        return rows.flatMap { $0.sorted { $0.rect.midX > $1.rect.midX } }
    }

    private final class WeakView { weak var view: NSView?; init(_ v: NSView?) { view = v } }
    /// The page's own `nextKeyView` from before the chain was spliced in (nil is a value too), put back when it empties.
    private var original: WeakView?

    /// The first key-view candidate after this layer in view-hierarchy order (what AppKit's default loop would reach next).
    private func nextFocusableInHierarchy() -> NSView? {
        func first(in v: NSView) -> NSView? {
            if v.isHidden || v is MistakeKey { return nil }
            if v.canBecomeKeyView { return v }
            return v.subviews.lazy.compactMap(first).first
        }
        var node: NSView = self
        while let parent = node.superview {
            if let i = parent.subviews.firstIndex(of: node), let found = parent.subviews[(i + 1)...].lazy.compactMap(first).first { return found }
            node = parent
        }
        return nil
    }

    /// Tab follows the window's key-view loop, not subview order: chain the keys in reading order and splice the chain
    /// between the page (which Tab enters it from) and the view that followed the page, both ways. Run again on every
    /// refresh, so the tail follows whatever follows now.
    private func linkKeyLoop(_ ordered: [MistakeKey]) {
        guard let page = fallbackFocus else { return }
        // The page's own link, if it is not one of ours: first time, or set from elsewhere while the chain was up.
        func capture() { if original == nil || !(page.nextKeyView is MistakeKey) { original = WeakView(page.nextKeyView) } }
        // Where the page led before, if that view is still on screen, else the next focusable view after the layer.
        func following() -> NSView? { original?.view.flatMap { $0.window != nil && !$0.isHidden ? $0 : nil } ?? nextFocusableInHierarchy() }
        guard let first = ordered.first else {
            // Put the page's link back (a hidden or gone view becomes the next focusable one), unless something else has set
            // its own meanwhile: then that stays.
            if let original, page.nextKeyView == nil || page.nextKeyView is MistakeKey {
                page.nextKeyView = original.view == nil ? nil : following()
            }
            original = nil
            return
        }
        capture()
        let tail = following()
        page.nextKeyView = first
        for (i, key) in ordered.enumerated() { key.nextKeyView = i + 1 < ordered.count ? ordered[i + 1] : tail }
    }

    /// Brings the keys to `words`: existing ones keep their view (and focus), only gone or new words change the set.
    func show(_ words: [(id: String, rect: CGRect)], make: ((String, CGRect) -> MistakeKey)? = nil) {
        var changed = false
        let before = self.words
        let focused = before.firstIndex { $0 === window?.firstResponder }
        for id in keys.keys where !words.contains(where: { $0.id == id }) {
            keys[id]?.removeFromSuperview(); keys[id] = nil; changed = true
        }
        for (id, rect) in words {
            if let key = keys[id] {
                if key.frame != rect { key.frame = rect; key.noteFocusRingMaskChanged() }
            } else if let make {
                let key = make(id, rect)
                key.frame = rect
                addSubview(key)
                keys[id] = key
                changed = true
            }
        }
        let ordered = Self.readingOrder(words).compactMap { keys[$0.id] }
        if ordered.map(ObjectIdentifier.init) != self.words.map(ObjectIdentifier.init) { subviews = ordered }
        linkKeyLoop(ordered)
        if let focused, !ordered.contains(where: { $0 === window?.firstResponder }) {
            // Focus goes to the nearest key that is left in reading order: the next one, else the previous one, else the page.
            let alive = { (k: MistakeKey) in ordered.contains { $0 === k } }
            let heir = before[(focused + 1)...].first(where: alive) ?? before[..<focused].last(where: alive)
            window?.makeFirstResponder(heir ?? fallbackFocus)
        }
        if changed { NSAccessibility.post(element: self, notification: .layoutChanged) }
    }
}

/// A mistake word as a control: a keyboard stop with a focus ring, a VoiceOver button, Space or Return opens the popover.
final class MistakeKey: NSView {
    let wordID: String
    private let speech: () -> (title: String, word: String)?
    /// Gets the key's current frame, so the popover anchors where the word is now.
    private let press: (CGRect) -> Bool
    init(id: String, speech: @escaping () -> (title: String, word: String)?, press: @escaping (CGRect) -> Bool) {
        wordID = id
        self.speech = speech
        self.press = press
        super.init(frame: .zero)
        focusRingType = .exterior
    }
    required init?(coder: NSCoder) { nil }

    override var acceptsFirstResponder: Bool { true }
    override var canBecomeKeyView: Bool { true }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { NSBezierPath(roundedRect: bounds.insetBy(dx: -2, dy: -2), xRadius: 4, yRadius: 4).fill() }
    override func keyDown(with event: NSEvent) {
        let plain = event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty
        if plain, !event.isARepeat, [" ", "\r"].contains(event.charactersIgnoringModifiers) { _ = press(frame) } else { super.keyDown(with: event) }
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityLabel() -> String? { speech()?.title }
    override func accessibilityValue() -> Any? { speech()?.word }
    override func accessibilityPerformPress() -> Bool { press(frame) }
}
