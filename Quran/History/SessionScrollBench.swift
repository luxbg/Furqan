#if DEBUG && os(macOS)
import AppKit

/// QURAN_SESSION_SCROLL=bench: scrolls the session detail top to bottom and back, 20 pt per 16 ms tick, and logs the tick gaps
/// (main-thread hitches) to /tmp/session-scroll-bench.txt.
@MainActor enum SessionScrollBench {
    /// QURAN_SESSION_SCROLL=bottom: open scrolled to the end (review screenshots). Scrolls twice: the lazy stack grows as it builds.
    static func bottom() {
        for _ in 0..<10 {
            guard let scroll = findScroll(NSApp.keyWindow?.contentView ?? NSApp.windows.first?.contentView) else { return }
            scroll.contentView.scroll(to: NSPoint(x: 0, y: max((scroll.documentView?.frame.height ?? 0) - scroll.contentView.bounds.height, 0)))
            scroll.reflectScrolledClipView(scroll.contentView)
            RunLoop.current.run(until: Date().addingTimeInterval(0.4))
        }
    }

    static func run() {
        guard let scroll = findScroll(NSApp.keyWindow?.contentView ?? NSApp.windows.first?.contentView) else { return }
        let doc = scroll.documentView?.frame.height ?? 0
        let maxY = max(doc - scroll.contentView.bounds.height, 0)
        var y = 0.0, dir = 1.0, last = CACurrentMediaTime(), gaps: [Double] = [], passes = 0, passGaps: [[Double]] = [[]], slow: [(Double, Double, Int)] = []
        Timer.scheduledTimer(withTimeInterval: 0.016, repeats: true) { t in
            let now = CACurrentMediaTime(); gaps.append((now - last) * 1000); passGaps[passGaps.count - 1].append((now - last) * 1000); last = now
            if let g = gaps.last, g > 100 { slow.append((g, y, passes + 1)) }
            y += 20 * dir
            if y >= maxY { y = maxY; dir = -1; passes += 1; passGaps.append([]) } else if y <= 0 { y = 0; dir = 1; passes += 1; passGaps.append([]) }
            scroll.contentView.scroll(to: NSPoint(x: 0, y: y)); scroll.reflectScrolledClipView(scroll.contentView)
            guard passes >= 4 else { return }
            t.invalidate()
            func line(_ g: [Double], _ name: String) -> String {
                let s = g.sorted(), n = Double(s.count)
                return String(format: "%@ ticks %d  mean %.1f ms  p95 %.1f  p99 %.1f  max %.1f  >33ms: %d  >100ms: %d\n", name, s.count, s.reduce(0, +) / n, s[Int(n * 0.95)], s[Int(n * 0.99)], s.last ?? 0, s.filter { $0 > 33 }.count, s.filter { $0 > 100 }.count)
            }
            var out = "doc \(Int(doc))\n" + line(gaps, "all   ")
            for (k, g) in passGaps.enumerated() where g.count > 1 { out += line(g, "pass \(k + 1)") }
            out += "slow ticks (ms, y, pass): " + slow.map { String(format: "%.0f@%.0f/p%d", $0.0, $0.1, $0.2) }.joined(separator: " ") + "\n"
            try? out.write(toFile: "/tmp/session-scroll-bench.txt", atomically: true, encoding: .utf8)
        }
    }

    private static func findScroll(_ v: NSView?) -> NSScrollView? {
        guard let v else { return nil }
        if let s = v as? NSScrollView, (s.documentView?.frame.height ?? 0) > s.contentView.bounds.height { return s }
        for c in v.subviews { if let s = findScroll(c) { return s } }
        return nil
    }
}
#endif
