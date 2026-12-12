import Foundation

/// Who plays a note. `teacher` is any part after the first (Beyer's secondo); the student never plays it.
enum Hand: Sendable { case right, left, teacher }

enum HandSelection: String, CaseIterable, Sendable {
    case right = "RIGHT", left = "LEFT", both = "BOTH"

    var zh: String {
        switch self {
        case .right: "右手"
        case .left: "左手"
        case .both: "双手"
        }
    }

    func includes(_ hand: Hand) -> Bool {
        switch hand {
        case .teacher: false
        case .right: self != .left
        case .left: self != .right
        }
    }
}

/// One note of a cursor position. A tie continuation is held over, not played again.
/// `duration` is how long it sounds, in whole notes (the full tied length for a tie start).
/// `finger` is the printed fingering (1 = thumb), 0 when the score has none.
/// A `grace` note shares the step of its main note; the demo plays it, following neither requires nor penalises it.
struct ScoreNote: Equatable, Sendable {
    var midi: Int
    var hand: Hand
    var tieContinuation = false
    var duration = 0.25
    var finger = 0
    var slur = false
    var grace = false
}

enum FollowMode: Int, CaseIterable, Sendable {
    case wait, elastic, tempo
    var zh: String {
        switch self {
        case .wait: "等待"
        case .elastic: "弹性"
        case .tempo: "按速度"
        }
    }
}

enum TimingTolerance: String, CaseIterable, Sendable {
    case relaxed = "RELAXED", standard = "STANDARD", strict = "STRICT"

    var zh: String {
        switch self {
        case .relaxed: "宽松"
        case .standard: "标准"
        case .strict: "严格"
        }
    }

    var toleranceMs: Double {
        switch self {
        case .relaxed: 240
        case .standard: 180
        case .strict: 110
        }
    }

    var fullCreditMs: Double {
        switch self {
        case .relaxed: 80
        case .standard: 60
        case .strict: 40
        }
    }
}

/// One cursor position of the score: everything that starts at `time` (whole notes from the
/// start, repeats unrolled, so `measure` can go back). `measure` is the 0-based measure index.
struct ScoreStep: Equatable, Sendable {
    var index: Int
    var measure: Int
    var time: Double
    var notes: [ScoreNote]
}

struct TimeSignature: Equatable, Sendable {
    var beats: Int
    var beatType: Int
}

/// Inclusive range of measures; Kotlin's IntRange.
typealias Measures = ClosedRange<Int>

/// A score as the cursor walks it. `signatures` has one entry per measure index; the beat
/// unit of the first one is the metronome's unit for the whole piece.
final class Score: Sendable {
    let steps: [ScoreStep]
    let endTime: Double
    let signatures: [TimeSignature]

    init(steps: [ScoreStep], endTime: Double, signatures: [TimeSignature] = []) {
        self.steps = steps
        self.endTime = endTime
        self.signatures = signatures.isEmpty ? [TimeSignature(beats: 4, beatType: 4)] : signatures
    }

    var beatUnit: Int { signatures[0].beatType }
    var beatsPerBar: Int { signatures[0].beats }
    var measureCount: Int { max((steps.map(\.measure).max() ?? -1) + 1, signatures.count > 1 ? signatures.count : 0) }

    func signature(_ measure: Int) -> TimeSignature { signatures.indices.contains(measure) ? signatures[measure] : signatures.last! }

    /// Length of `measure` in metronome beats, for the count-in.
    func beatsIn(_ measure: Int) -> Int {
        let s = signature(measure)
        return max(1, s.beats * beatUnit / s.beatType)
    }

    func expected(_ step: ScoreStep, _ hands: HandSelection) -> Set<Int> {
        Set(step.notes.filter { hands.includes($0.hand) && !$0.tieContinuation && !$0.grace }.map(\.midi))
    }

    /// Grace-note keys of `step` for `hands`; playing one is neither a hit nor a mistake.
    func graces(_ step: ScoreStep, _ hands: HandSelection) -> Set<Int> {
        Set(step.notes.filter { hands.includes($0.hand) && $0.grace }.map(\.midi))
    }

    var hasTeacher: Bool { steps.contains { $0.notes.contains { $0.hand == .teacher } } }

    /// Every student note played by `hand`: for pieces printed for one hand on one staff (index.json "hand").
    func withStudentHand(_ hand: Hand) -> Score {
        Score(
            steps: steps.map { s in
                var s = s
                s.notes = s.notes.map { var n = $0; if n.hand != .teacher { n.hand = hand }; return n }
                return s
            },
            endTime: endTime,
            signatures: signatures,
        )
    }

    /// Step indices of `region` (inclusive measures; nil for all). With repeats a measure
    /// occurs more than once, so this is the unbroken run of steps inside the region that
    /// covers the most of its measures, the earliest on a tie. A repeat inside the region
    /// stays in the run; one that leaves it ends the run.
    func stepRange(_ region: Measures?) -> Range<Int> {
        guard let region else { return steps.indices }
        var best = 0..<0
        var bestCover = 0
        var i = 0
        while i < steps.count {
            if !region.contains(steps[i].measure) { i += 1; continue }
            let start = i
            while i + 1 < steps.count, region.contains(steps[i + 1].measure) { i += 1 }
            let cover = Set((start...i).map { steps[$0].measure }).count
            if cover > bestCover { best = start..<(i + 1); bestCover = cover }
            i += 1
        }
        return best
    }

    /// Whole-note span of `region`: from its first step to the step after it (or the end).
    func span(_ region: Measures?) -> (start: Double, end: Double) {
        guard region != nil else { return (0, endTime) }
        let r = stepRange(region)
        if r.isEmpty { return (0, 0) }
        return (steps[r.lowerBound].time, r.upperBound < steps.count ? steps[r.upperBound].time : endTime)
    }

    func stepsIn(_ region: Measures?) -> [ScoreStep] { stepRange(region).map { steps[$0] } }

    /// The measure the region's pass starts in; its signature sets the count-in.
    func firstMeasure(_ region: Measures?) -> Int {
        let r = stepRange(region)
        return r.isEmpty ? 0 : steps[r.lowerBound].measure
    }

    /// Beats (in the metronome's unit, from the region start) where a bar begins, so the
    /// metronome accents follow time signature changes and repeats.
    func downbeats(_ region: Measures?) -> Set<Int64> {
        let r = stepRange(region)
        if r.isEmpty { return [0] }
        let start = steps[r.lowerBound].time
        var out: Set<Int64> = [0]
        for i in r where i == r.lowerBound || steps[i].measure != steps[i - 1].measure {
            let beat = (steps[i].time - start) * Double(beatUnit)
            let whole = beat.rounded()
            if abs(beat - whole) < 1e-6 { out.insert(Int64(whole)) }
        }
        return out
    }
}

enum FollowEvent: Equatable {
    /// A correct key; the step still waits for `remaining`.
    case partial(step: Int, remaining: Set<Int>)
    /// All keys of `from` were played; the cursor moved to `to`. `wrapped` when a loop restarted.
    case advanced(from: Int, to: Int, wrapped: Bool)
    case wrong(step: Int, midi: Int)
    case finished(from: Int)
    /// A key that was already counted for this step, or a grace note.
    case ignored
}

/// 等待模式: the cursor waits on each step until every expected key of the chosen hands
/// has been pressed (a chord may be rolled), then moves on. Steps without notes for the
/// chosen hands are skipped. With `loop` (inclusive measures) it wraps around.
final class WaitFollower {
    private let score: Score
    private let hands: HandSelection
    private let loop: Measures?
    private let range: Range<Int>
    private(set) var position = -1
    private(set) var finished = false
    private var played = Set<Int>()
    private(set) var mistakes: [FollowEvent] = []
    private(set) var correctSteps = 0
    private var missedSteps = Set<Int>()

    init(_ score: Score, _ hands: HandSelection, loop: Measures? = nil) {
        self.score = score
        self.hands = hands
        self.loop = loop
        range = score.stepRange(loop)
        position = firstPlayable() ?? -1
        finished = position < 0
    }

    var remaining: Set<Int> { position < 0 ? [] : expected(position).subtracting(played) }

    func expected(_ index: Int) -> Set<Int> { score.expected(score.steps[index], hands) }

    func onNoteOn(_ midi: Int) -> FollowEvent {
        if finished { return .ignored }
        let want = expected(position)
        if !want.contains(midi), score.graces(score.steps[position], hands).contains(midi) { return .ignored }
        if !want.contains(midi) {
            let e = FollowEvent.wrong(step: position, midi: midi)
            mistakes.append(e)
            missedSteps.insert(position)
            return e
        }
        if !played.insert(midi).inserted { return .ignored }
        if !played.isSuperset(of: want) { return .partial(step: position, remaining: want.subtracting(played)) }
        if !missedSteps.contains(position) { correctSteps += 1 }
        return advance()
    }

    /// Moves to the next step as if it had been played; for a 跳过 button.
    func skip() -> FollowEvent { finished ? .ignored : advance() }

    private func advance() -> FollowEvent {
        let from = position
        played.removeAll()
        if let next = nextPlayable(from + 1) {
            position = next
            return .advanced(from: from, to: next, wrapped: false)
        }
        if loop != nil {
            guard let first = firstPlayable() else { finished = true; return .finished(from: from) }
            position = first
            missedSteps.removeAll()
            return .advanced(from: from, to: position, wrapped: true)
        }
        finished = true
        return .finished(from: from)
    }

    private func firstPlayable() -> Int? { nextPlayable(range.lowerBound) }

    private func nextPlayable(_ from: Int) -> Int? {
        let lo = max(from, range.lowerBound)
        guard lo < range.upperBound else { return nil }
        return (lo..<range.upperBound).first { !expected($0).isEmpty }
    }
}

enum TempoEvent: Equatable {
    case hit(step: Int, midi: Int, deviationMs: Double)
    case wrong(step: Int, midi: Int)
    case missed(step: Int, midis: Set<Int>)
    case moved(step: Int)
}

/// 按速度跟弹: one pass over `region` (inclusive measures, or the whole score) following the
/// metronome. A key counts for the nearest step within `toleranceMs` that still expects it;
/// a step's unplayed keys are reported missed once the clock has passed it by the tolerance.
///
/// Time arguments are whole notes since the region began.
final class TempoFollower {
    static let defaultToleranceMs = 180.0

    private let score: Score
    private let hands: HandSelection
    private let msPerWhole: Double
    let toleranceMs: Double
    private let regionStart: Double
    private let regionLength: Double
    private let steps: [ScoreStep]
    private let tolerance: Double
    private var pending: [Set<Int>]
    private var settledUpTo = -1
    private var lastElapsed = 0.0

    private(set) var cursor = -1
    private(set) var hits = 0
    private(set) var misses = 0
    private(set) var wrongs = 0
    var finished: Bool { lastElapsed >= regionLength + tolerance }

    init(_ score: Score, _ hands: HandSelection, region: Measures? = nil, msPerWhole: Double, toleranceMs: Double = TempoFollower.defaultToleranceMs) {
        self.score = score
        self.hands = hands
        self.msPerWhole = msPerWhole
        self.toleranceMs = toleranceMs
        let span = score.span(region)
        regionStart = span.start
        regionLength = span.end - span.start
        steps = score.stepsIn(region)
        tolerance = toleranceMs / msPerWhole
        pending = steps.map { score.expected($0, hands) }
    }

    /// Advances the clock; returns cursor moves and misses in order.
    func advanceTo(_ elapsed: Double) -> [TempoEvent] {
        var out: [TempoEvent] = []
        lastElapsed = elapsed
        settleUntil(finished ? .greatestFiniteMagnitude : elapsed - tolerance, &out)
        if let cur = steps.lastIndex(where: { $0.time - regionStart <= elapsed + 1e-9 }), steps[cur].index != cursor {
            cursor = steps[cur].index
            out.append(.moved(step: cursor))
        }
        return out
    }

    /// Nil when finished, or for a grace note's key near its step.
    func onNoteOn(_ midi: Int, _ elapsed: Double) -> TempoEvent? {
        if steps.isEmpty || finished { return nil }
        var best = -1
        var bestDist = Double.greatestFiniteMagnitude
        for (i, s) in steps.enumerated() {
            let d = abs(s.time - regionStart - elapsed)
            if d <= tolerance, pending[i].contains(midi), d < bestDist { best = i; bestDist = d }
        }
        if best >= 0 {
            pending[best].remove(midi)
            hits += 1
            return .hit(step: steps[best].index, midi: midi, deviationMs: (elapsed - (steps[best].time - regionStart)) * msPerWhole)
        }
        if steps.contains(where: { abs($0.time - regionStart - elapsed) <= tolerance && score.graces($0, hands).contains(midi) }) { return nil }
        let near = max(0, steps.lastIndex { $0.time - regionStart <= elapsed + tolerance } ?? -1)
        wrongs += 1
        return .wrong(step: steps[near].index, midi: midi)
    }

    private func settleUntil(_ t: Double, _ out: inout [TempoEvent]) {
        while settledUpTo + 1 < steps.count, steps[settledUpTo + 1].time - regionStart <= t {
            settledUpTo += 1
            let left = pending[settledUpTo]
            if !left.isEmpty {
                misses += left.count
                out.append(.missed(step: steps[settledUpTo].index, midis: left))
                pending[settledUpTo].removeAll()
            }
        }
    }
}

/// 弹性跟弹: runs a virtual clock at the target tempo, but pauses (stalls) at the end of a
/// step's tolerance window instead of dropping missed notes, resuming smoothly once the
/// student plays the overdue key(s).
final class ElasticFollower {
    private let score: Score
    private let hands: HandSelection
    private let msPerWhole: Double
    let toleranceMs: Double
    private let regionStart: Double
    private let regionLength: Double
    private let steps: [ScoreStep]
    private let tolerance: Double
    private var pending: [Set<Int>]
    private var stalledSteps = Set<Int>()
    private var stalledAt = -1

    private(set) var virtualElapsed = 0.0
    private(set) var cursor = -1
    private(set) var hits = 0
    private(set) var wrongs = 0
    private(set) var hesitations = 0

    init(_ score: Score, _ hands: HandSelection, region: Measures? = nil, msPerWhole: Double, toleranceMs: Double = TimingTolerance.standard.toleranceMs) {
        self.score = score
        self.hands = hands
        self.msPerWhole = msPerWhole
        self.toleranceMs = toleranceMs
        let span = score.span(region)
        regionStart = span.start
        regionLength = span.end - span.start
        steps = score.stepsIn(region)
        tolerance = toleranceMs / msPerWhole
        pending = steps.map { score.expected($0, hands) }
    }

    var stalled: Bool { stalledAt >= 0 && pending.indices.contains(stalledAt) && !pending[stalledAt].isEmpty }
    var finished: Bool { pending.allSatisfy(\.isEmpty) && virtualElapsed >= regionLength + tolerance }

    func advanceBy(_ dtWhole: Double) -> [TempoEvent] {
        var out: [TempoEvent] = []
        if finished { return out }
        var target = virtualElapsed + max(0, dtWhole)
        if let earliest = pending.firstIndex(where: { !$0.isEmpty }) {
            let limit = (steps[earliest].time - regionStart) + tolerance
            if target > limit {
                target = limit
                stalledAt = earliest
                if stalledSteps.insert(earliest).inserted { hesitations += 1 }
            } else if stalledAt != earliest || target < limit - 1e-12 {
                stalledAt = -1
            }
        } else {
            stalledAt = -1
        }
        virtualElapsed = target
        if let cur = steps.lastIndex(where: { $0.time - regionStart <= virtualElapsed + 1e-9 }), steps[cur].index != cursor {
            cursor = steps[cur].index
            out.append(.moved(step: cursor))
        }
        return out
    }

    func onNoteOn(_ midi: Int) -> TempoEvent? {
        if steps.isEmpty || finished { return nil }
        let activeStall = stalled ? stalledAt : -1
        if activeStall >= 0, pending[activeStall].contains(midi) {
            pending[activeStall].remove(midi)
            hits += 1
            if pending[activeStall].isEmpty { stalledAt = -1 }
            return .hit(step: steps[activeStall].index, midi: midi, deviationMs: toleranceMs * 0.85)
        }
        var best = -1
        var bestDist = Double.greatestFiniteMagnitude
        for (i, s) in steps.enumerated() {
            let d = abs(s.time - regionStart - virtualElapsed)
            if d <= tolerance + 1e-9, pending[i].contains(midi), d < bestDist { best = i; bestDist = d }
        }
        if best >= 0 {
            pending[best].remove(midi)
            hits += 1
            if best == stalledAt, pending[best].isEmpty { stalledAt = -1 }
            return .hit(step: steps[best].index, midi: midi, deviationMs: (virtualElapsed - (steps[best].time - regionStart)) * msPerWhole)
        }
        if steps.contains(where: { abs($0.time - regionStart - virtualElapsed) <= tolerance + 1e-9 && score.graces($0, hands).contains(midi) }) { return nil }
        let near = activeStall >= 0 ? activeStall : max(0, steps.lastIndex { $0.time - regionStart <= virtualElapsed + tolerance } ?? -1)
        wrongs += 1
        return .wrong(step: steps[near].index, midi: midi)
    }
}

struct EarlyRelease: Equatable {
    let step: Int
    let midi: Int
    let heldRatio: Double
}

/// Checks whether long notes (duration ≥ `minWhole`) are held for at least `minRatio` of
/// their written duration.
final class HoldChecker {
    private struct ActiveHold {
        let step: Int
        let expectedMs: Double
        let startMs: Double
    }

    private let score: Score
    private let hands: HandSelection
    private let msPerWhole: Double
    private let minWhole: Double
    private let minRatio: Double
    private let regionRange: Range<Int>
    private let regionEnd: Double
    private let hasRegion: Bool
    private var active: [Int: ActiveHold] = [:]
    private var evaluated = 0
    private var passed = 0

    init(_ score: Score, _ hands: HandSelection, region: Measures?, msPerWhole: Double, minWhole: Double = 0.5, minRatio: Double = 0.55) {
        self.score = score
        self.hands = hands
        self.msPerWhole = msPerWhole
        self.minWhole = minWhole
        self.minRatio = minRatio
        regionRange = score.stepRange(region)
        regionEnd = score.span(region).end
        hasRegion = region != nil
    }

    var holdAccuracy: Int? {
        evaluated == 0 ? nil : min(100, max(0, Int((100.0 * Double(passed) / Double(evaluated)).rounded())))
    }

    func onNoteOn(_ step: Int, _ midi: Int, _ nowMs: Double) {
        guard regionRange.contains(step), score.steps.indices.contains(step) else { return }
        let scoreStep = score.steps[step]
        guard let note = scoreStep.notes.first(where: { $0.midi == midi && hands.includes($0.hand) && !$0.tieContinuation && !$0.grace }) else { return }
        let effective = hasRegion ? min(note.duration, max(0, regionEnd - scoreStep.time)) : note.duration
        if effective < minWhole { return }
        if let prev = active.removeValue(forKey: midi) {
            evaluated += 1
            let ratio = prev.expectedMs <= 0 ? 1 : max(0, nowMs - prev.startMs) / prev.expectedMs
            if ratio >= minRatio { passed += 1 }
        }
        active[midi] = ActiveHold(step: step, expectedMs: effective * msPerWhole, startMs: nowMs)
    }

    func onNoteOff(_ midi: Int, _ nowMs: Double) -> EarlyRelease? {
        guard let held = active.removeValue(forKey: midi) else { return nil }
        let ratio = held.expectedMs <= 0 ? 1 : max(0, nowMs - held.startMs) / held.expectedMs
        evaluated += 1
        if ratio < minRatio { return EarlyRelease(step: held.step, midi: midi, heldRatio: ratio) }
        passed += 1
        return nil
    }

    func finish(_ nowMs: Double) {
        evaluated += active.count
        passed += active.count
        active.removeAll()
    }
}
