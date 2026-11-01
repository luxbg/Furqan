import Foundation

/// Absolute audio position: 16 kHz samples since record was pressed.
typealias Sample = Int

nonisolated struct ASRWord: Equatable {
    var text: String
    var start: Sample
    var end: Sample
    var confidence: Float
}

/// `windowID` changing = handover; there is no separate event type.
nonisolated struct ASRUpdate: Equatable {
    var windowID: Int
    var windowStart: Sample
    /// Only words newly final since the previous update, never re-sent.
    var final: [ASRWord]
    /// The whole current unstable tail.
    var tentative: [ASRWord]
}
