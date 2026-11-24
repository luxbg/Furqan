import os

/// The recognised text the tracker receives, in Console (subsystem com.luxbug.Quran, category transcript). Info level: kept in memory
/// by the system log, not written to disk unless the user turns that on. The text is public in the log so Console shows it: it is the
/// reciter's own words on their own Mac. Display only; never read back.
nonisolated enum TranscriptLog {
    private static let logger = Logger(subsystem: "com.luxbug.Quran", category: "transcript")

    static func log(_ update: ASRUpdate) {
        if !update.final.isEmpty { logger.info("final: \(text(update.final), privacy: .public)") }
        if !update.tentative.isEmpty { logger.info("partial: \(text(update.tentative), privacy: .public)") }
    }

    static func text(_ words: [ASRWord]) -> String { words.map(\.text).joined(separator: " ") }
}
