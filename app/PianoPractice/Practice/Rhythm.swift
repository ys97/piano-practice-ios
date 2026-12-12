import Foundation

struct RhythmHit: Equatable, Sendable {
    let beat: Int64
    let deviationMs: Double

    var verdict: String {
        if abs(deviationMs) <= Rhythm.onTimeMs { return "准" }
        return deviationMs < 0 ? "快 \(Int(abs(deviationMs).rounded())) ms" : "慢 \(Int(deviationMs.rounded())) ms"
    }
}

enum Rhythm {
    static let onTimeMs = 25.0

    /// Deviation of a key press from the nearest grid point. `beatPosition` is the press time
    /// in beats since the metronome started (fractional); `subdivision` splits each beat
    /// (2 = eighths when the beat is a quarter). Negative means early (快), positive late (慢).
    static func deviation(_ beatPosition: Double, beatMs: Double, subdivision: Int = 1) -> RhythmHit {
        let grid = beatPosition * Double(subdivision)
        let nearest = (grid + 0.5).rounded(.down)
        return RhythmHit(beat: Int64(nearest), deviationMs: (grid - nearest) / Double(subdivision) * beatMs)
    }

    static func beatMs(_ bpm: Double) -> Double { 60_000 / bpm }
}

/// Tap tempo: the average of the last few intervals; a pause longer than `resetMs` starts over.
final class TapTempo {
    static let minBpm = 30
    static let maxBpm = 240

    private let resetMs: Int64
    private let window: Int
    private var taps: [Int64] = []

    init(resetMs: Int64 = 2000, window: Int = 4) {
        self.resetMs = resetMs
        self.window = window
    }

    /// The new BPM once there are two taps.
    func tap(_ nowMs: Int64) -> Int? {
        if let last = taps.last, nowMs - last > resetMs { taps.removeAll() }
        taps.append(nowMs)
        while taps.count > window + 1 { taps.removeFirst() }
        guard taps.count >= 2 else { return nil }
        let avg = Double(taps.last! - taps.first!) / Double(taps.count - 1)
        return min(Self.maxBpm, max(Self.minBpm, Int((60_000 / avg).rounded())))
    }
}
