import Foundation

/// The result of one pass. Scores are 0–100. `rhythm` is nil in wait mode, where the
/// student sets the pace. `measureErrors` has one count (wrong + missed) per measure of the
/// whole score, for the heat map.
struct PassResult: Equatable, Sendable {
    var expected: Int
    var hits: Int
    var misses: Int
    var wrongs: Int
    var pitch: Int
    var rhythm: Int?
    var meanAbsDeviationMs: Int?
    var measureErrors: [Int]
    var holdAccuracy: Int? = nil

    /// What the speed ladder and the course compare with the pass mark.
    var overall: Int {
        guard let rhythm else { return pitch }
        return Int((Double(pitch + rhythm) / 2).rounded())
    }
}

/// Collects one pass of follow events into a `PassResult`.
///
/// 音准分 = hits / (expected + wrong): a missed note and a wrong key each cost one.
/// 节奏分 (tempo mode) averages each hit's credit: full within `fullCreditMs` of the beat,
/// falling linearly to zero at `toleranceMs`, the farthest a key still counts as a hit.
final class PassScorer {
    private let score: Score
    private let timed: Bool
    private let fullCreditMs: Double
    private let toleranceMs: Double
    private let expected: Int
    private var errors: [Int]
    private var deviations: [Double] = []
    private var hits = 0
    private var misses = 0
    private var wrongs = 0

    init(_ score: Score, _ hands: HandSelection, _ region: Measures?, timed: Bool, fullCreditMs: Double = 60, toleranceMs: Double = TempoFollower.defaultToleranceMs) {
        self.score = score
        self.timed = timed
        self.fullCreditMs = fullCreditMs
        self.toleranceMs = toleranceMs
        expected = score.stepsIn(region).reduce(0) { $0 + score.expected($1, hands).count }
        errors = Array(repeating: 0, count: score.measureCount)
    }

    var empty: Bool { hits + misses + wrongs == 0 }

    func hit(_ deviationMs: Double? = nil) {
        hits += 1
        if timed, let deviationMs { deviations.append(deviationMs) }
    }

    func wrong(_ step: Int) {
        wrongs += 1
        mark(step, 1)
    }

    func missed(_ step: Int, _ count: Int) {
        misses += count
        mark(step, count)
    }

    private func mark(_ step: Int, _ n: Int) {
        guard score.steps.indices.contains(step) else { return }
        let m = score.steps[step].measure
        if errors.indices.contains(m) { errors[m] += n }
    }

    func result(holdAccuracy: Int? = nil) -> PassResult {
        let pitch = expected + wrongs == 0 ? 100 : Int((100.0 * Double(hits) / Double(expected + wrongs)).rounded())
        let rhythm: Int? = !timed ? nil : deviations.isEmpty ? 0 :
            Int((100.0 * deviations.reduce(0) { $0 + credit(abs($1)) } / Double(deviations.count)).rounded())
        let meanDev: Int? = !timed || deviations.isEmpty ? nil : Int((deviations.reduce(0) { $0 + abs($1) } / Double(deviations.count)).rounded())
        return PassResult(expected: expected, hits: hits, misses: misses, wrongs: wrongs, pitch: min(100, max(0, pitch)), rhythm: rhythm,
                          meanAbsDeviationMs: meanDev, measureErrors: errors, holdAccuracy: holdAccuracy)
    }

    private func credit(_ d: Double) -> Double {
        if d <= fullCreditMs { return 1 }
        if d >= toleranceMs { return 0 }
        return 1 - (d - fullCreditMs) / (toleranceMs - fullCreditMs)
    }
}

/// Heat map buckets: 0 clean, 1 one error, 2 two or three, 3 four or more.
func heatLevel(_ errors: Int) -> Int {
    if errors <= 0 { return 0 }
    if errors == 1 { return 1 }
    return errors <= 3 ? 2 : 3
}

/// 练难点: the measure with the most errors summed over `passes` (most recent last; only the
/// last `recent` count). Ties go to the earlier measure. Nil when nothing went wrong.
func hardestMeasure(_ passes: [[Int]], recent: Int = 3) -> Int? {
    let use = passes.suffix(recent)
    guard let size = use.map(\.count).max(), size > 0 else { return nil }
    var sum = Array(repeating: 0, count: size)
    for p in use { for (m, e) in p.enumerated() { sum[m] += e } }
    let top = sum.max()!
    return top > 0 ? sum.firstIndex(of: top) : nil
}

/// 渐进提速: `startBpm` is the slow anchor a piece opens at; a pass at `passScore` or above moves up one metronome mark.
struct Ladder: Equatable, Sendable {
    var startBpm = 60
    var passScore = 90
}

/// The marks on a mechanical metronome.
let metronomeMarks = [
    40, 42, 44, 46, 48, 50, 52, 54, 56, 58, 60, 63, 66, 69, 72, 76, 80, 84, 88, 92, 96,
    100, 104, 108, 112, 116, 120, 126, 132, 138, 144, 152, 160, 168, 176, 184, 192, 200, 208,
]

/// The tempo stops of one piece marked `target` bpm: the metronome marks plus 慢速 `slow` and
/// 原速 `target`, up to 120% of `target`, so stepping always passes through both anchors.
struct TempoScale: Equatable {
    let target: Int
    /// 慢速: `startBpm`, or the marked tempo when that is slower; never faster than written.
    let slow: Int
    let max: Int
    let stops: [Int]

    init(target: Int, startBpm: Int) {
        self.target = target
        slow = Swift.min(startBpm, target)
        max = Int((Double(target) * 1.2).rounded())
        let m = max
        stops = Array(Set(metronomeMarks + [target, slow]).filter { $0 <= m }).sorted()
    }

    /// The next stop above `bpm`, nil at the top.
    func up(_ bpm: Int) -> Int? { stops.first { $0 > bpm } }

    /// The next stop below `bpm`, nil at the bottom.
    func down(_ bpm: Int) -> Int? { stops.last { $0 < bpm } }

    /// Rounded down, so it reads 100% only from 原速 on and an integer pass threshold compares like the bpm.
    func percent(_ bpm: Int) -> Int { bpm * 100 / target }

    /// The tempo after a pass: a complete pass at the pass mark goes up one stop until 原速. Anything else keeps it.
    func next(_ current: Int, _ result: PassResult, complete: Bool, passScore: Int) -> Int {
        complete && result.overall >= passScore && current < target ? Swift.min(target, up(current) ?? target) : current
    }
}
