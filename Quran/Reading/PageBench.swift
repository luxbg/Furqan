#if DEBUG
import AppKit

/// QURAN_PAGE_BENCH=1: turns pages in the real reading view and logs how long each page took to be drawn after the action (0 = it was
/// already ready), plus main-thread tick gaps. Written to /tmp/page-bench.txt. Pages report in with `mark` when drawn.
nonisolated enum PageBench {
    /// Main-thread time `MushafPageView.loadFreshPage` took per page (read file, regex, build HTML, hand it to WebKit).
    nonisolated(unsafe) static var webSetupMs: [Double] = []
    nonisolated(unsafe) static var drawn: [Int: CFTimeInterval] = [:]
    static func mark(_ page: Int) { if drawn[page] == nil { drawn[page] = CACurrentMediaTime() } }
    static func clear(_ page: Int) { drawn[page] = nil }

    struct Result { var kind: String; var ms: Double }

    static func summary(_ results: [Result], gaps: [Double], title: String) -> String {
        var out = "== \(title)\n"
        for kind in Array(Set(results.map(\.kind))).sorted() {
            let v = results.filter { $0.kind == kind }.map(\.ms).sorted()
            func p(_ q: Double) -> Double { v[min(Int(Double(v.count) * q), v.count - 1)] }
            out += String(format: "%@  n %d  median %.0f ms  p95 %.0f  max %.0f  >50ms: %d  >100ms: %d\n", kind, v.count, p(0.5), p(0.95), v.last ?? 0, v.filter { $0 > 50 }.count, v.filter { $0 > 100 }.count)
        }
        if !webSetupMs.isEmpty { let w = webSetupMs.sorted(); out += String(format: "web page setup on main thread: n %d  median %.1f ms  max %.1f\n", w.count, w[w.count / 2], w.last ?? 0); webSetupMs = [] }
        let g = gaps.sorted()
        if !g.isEmpty { out += String(format: "main-thread ticks (8 ms timer): n %d  p99 %.1f ms  max %.1f  >33ms: %d  >100ms: %d\n", g.count, g[min(Int(Double(g.count) * 0.99), g.count - 1)], g.last ?? 0, g.filter { $0 > 33 }.count, g.filter { $0 > 100 }.count) }
        return out
    }

    /// Runs `body` while a timer measures how long the main thread leaves the run loop unserved.
    static func withTicks(_ body: () async -> Void) async -> [Double] {
        var last = CACurrentMediaTime(), gaps: [Double] = []
        let timer = Timer.scheduledTimer(withTimeInterval: 0.008, repeats: true) { _ in
            let now = CACurrentMediaTime(); gaps.append((now - last) * 1000); last = now
        }
        await body()
        timer.invalidate()
        return gaps
    }
}
#endif
