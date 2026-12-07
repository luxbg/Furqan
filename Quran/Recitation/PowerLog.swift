import Foundation
import os

/// Opt-in battery diagnostic (#61), no UI: every 30 s of a session one `os.Logger` line says how long the ASR took per
/// 300 ms chunk and what share of wall time it was busy, split by stage, plus the thermal state and Low Power Mode.
/// Turn on with the launch argument `-powerLog YES` (Xcode scheme) or `defaults write <bundle id> powerLog -bool YES`;
/// read with Console.app (device, subsystem = bundle id, category `power`) or `log stream --predicate 'category == "power"'`.
nonisolated struct PowerLog {
    static let enabled = UserDefaults.standard.bool(forKey: "powerLog")
    private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Quran", category: "power")
    static let interval: UInt64 = 30_000_000_000

    /// iPhone only: running hot or in Low Power Mode, the ASR eases off (`Tier0ASR.economy`).
    static var needsEconomy: Bool {
        #if os(iOS)
        ProcessInfo.processInfo.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue || ProcessInfo.processInfo.isLowPowerModeEnabled
        #else
        false
        #endif
    }

    private var since = DispatchTime.now().uptimeNanoseconds
    private var chunks = 0, quietChunks = 0
    private var backlog = 0  // most audio samples one chunk had waiting: ~300 ms or less keeps up, growing means behind
    private var busy: UInt64 = 0, slowest: UInt64 = 0
    private var last = (mel: UInt64(0), encode: UInt64(0), decode: UInt64(0), shadow: UInt64(0))

    /// One chunk went through the ASR in `ns` nanoseconds. `quiet`: the reciter was silent during it.
    mutating func record(ns: UInt64, samples: Int, quiet: Bool, stats: Tier0Stats, handovers: Int, coreML: Bool) {
        backlog = max(backlog, samples)
        chunks += 1
        if quiet { quietChunks += 1 }
        busy += ns
        slowest = max(slowest, ns)
        let now = DispatchTime.now().uptimeNanoseconds
        guard now - since >= Self.interval else { return }
        emit(wall: now - since, stats: stats, handovers: handovers, coreML: coreML)
        since = now
        chunks = 0; quietChunks = 0; busy = 0; slowest = 0; backlog = 0
    }

    private mutating func emit(wall: UInt64, stats: Tier0Stats, handovers: Int, coreML: Bool) {
        let n = Double(max(chunks, 1))
        func ms(_ v: UInt64, _ before: UInt64) -> String { String(format: "%.1f", Double(v - before) / 1e6 / n) }
        let line = "chunks \(chunks) quiet \(quietChunks) ms/chunk \(String(format: "%.1f", Double(busy) / 1e6 / n)) max \(String(format: "%.0f", Double(slowest) / 1e6)) "
            + "duty \(String(format: "%.1f", Double(busy) / Double(wall) * 100))% | mel \(ms(stats.mel, last.mel)) enc \(ms(stats.encode, last.encode)) "
            + "dec \(ms(stats.decode, last.decode)) shadow \(ms(stats.shadow, last.shadow)) | handovers \(handovers) "
            + "thermal \(Self.thermalName) lowPower \(ProcessInfo.processInfo.isLowPowerModeEnabled) | "
            + "encoder \(coreML ? "coreml" : "ggml") backlog max \(backlog / 16) ms | memory \(Self.memory)"
        Self.log.notice("\(line, privacy: .public)")
        Self.keep(line)
        last = (stats.mel, stats.encode, stats.decode, stats.shadow)
    }

    /// iPhone: also a file in Documents (`xcrun devicectl device copy from` fetches it without Console.app).
    static func keep(_ line: String) {
        #if os(iOS)
        guard enabled else { return }
        let url = URL.documentsDirectory.appending(path: "power-log.txt")
        let old = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        try? (old + "\(Date().formatted(.iso8601)) \(line)\n").write(to: url, atomically: true, encoding: .utf8)
        #endif
    }

    /// The process footprint now and its peak since launch.
    private static var memory: String {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let ok = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return ok == KERN_SUCCESS ? "\(info.phys_footprint >> 20) MB peak \(info.ledger_phys_footprint_peak >> 20) MB" : "unknown"
    }

    private static var thermalName: String {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: "nominal"
        case .fair: "fair"
        case .serious: "serious"
        case .critical: "critical"
        @unknown default: "unknown"
        }
    }
}
