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
    var staccato = false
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
    /// The step's keys landed together; wait mode is holding them for their beats.
    case holding(step: Int)
    /// Chord keys were not together, or one was already up. The step still passes.
    case apart(step: Int)
    /// A key was released too soon, or the next step was struck too early. The step still passes.
    case short(step: Int, midi: Int)
    /// A spanning note from an earlier step was released too soon. The current hold continues.
    case spanShort(step: Int, midi: Int)
    /// The cursor walked a rest (or other skipped) step at tempo.
    case walked(step: Int)
    /// A hold ended early, by release or by a next-step key. Accompaniment of `step` stops.
    case cut(step: Int)
}

/// Chord keys that landed within `toleranceMs` of each other and are still down.
struct TogetherGate {
    var toleranceMs: Double
    private(set) var struckAt: [Int: Double] = [:]
    private(set) var down: Set<Int> = []

    mutating func press(_ midi: Int, at: Double) {
        struckAt[midi] = at
        down.insert(midi)
    }

    mutating func release(_ midi: Int) { down.remove(midi) }

    mutating func reset() {
        struckAt.removeAll()
        down.removeAll()
    }

    var played: Set<Int> { Set(struckAt.keys) }
    /// Keys of this attempt that are still down.
    var held: Set<Int> { played.intersection(down) }

    func allStruck(_ expected: Set<Int>) -> Bool { expected.isSubset(of: played) }

    /// Every expected key has been struck, all are still down, and the strikes span at most the tolerance.
    func together(_ expected: Set<Int>) -> Bool {
        guard !expected.isEmpty, expected.isSubset(of: played), expected.isSubset(of: down) else { return false }
        let times = expected.compactMap { struckAt[$0] }
        guard let lo = times.min(), let hi = times.max() else { return false }
        return hi - lo <= toleranceMs + 1e-9
    }
}

/// 等待模式: the cursor waits on each step until every expected key of the chosen hands
/// is struck simultaneously and still held; otherwise it stays on this step. When
/// `holdFullBeats` is on, the step is then held for its beats.
/// Steps without notes for the chosen hands are skipped, or walked at tempo during a hold.
/// With `loop` (inclusive measures) it wraps around. Times are milliseconds, passed in.
final class WaitFollower {
    private let score: Score
    private let hands: HandSelection
    private let loop: Measures?
    private let range: Range<Int>
    private(set) var toleranceMs: Double
    private(set) var holdFullBeats: Bool
    private var pendingToleranceMs: Double?
    private var pendingHoldFullBeats: Bool?
    private(set) var msPerWhole: Double
    private(set) var position = -1
    /// Display cursor: walks rest steps during a hold; otherwise `position`.
    private(set) var walkPosition = -1
    private(set) var finished = false
    private(set) var holding = false
    private var together: TogetherGate
    private var down: Set<Int> = []
    private(set) var mistakes: [FollowEvent] = []
    private(set) var correctSteps = 0
    private var missedSteps = Set<Int>()
    /// Steps that already counted an `.apart` or `.short` this pass.
    private var timingMistakes = Set<Int>()
    /// Keys that were up when an apart step passed; a re-strike within the tolerance is ignored.
    private var lateIgnore: Set<Int> = []
    private var lateIgnoreUntil = -1.0
    private var holdStartedAt = 0.0
    private var holdMsPerWhole = 2000.0
    private var gateMs = 0.0
    private var keyNeedMs: [Int: Double] = [:]
    private var holdOriginTime = 0.0
    private var walkTarget = -1
    /// Notes that outlast this step: midi → (origin step, score time they end).
    private var spanning: [Int: (step: Int, end: Double)] = [:]
    /// A key whose written duration covers later student notes must stay down until its end.
    private struct HoldGate {
        let step: Int
        let end: Double
        var startedAt: Double
        var originTime: Double
        var broken = false
    }
    private var gates: [Int: HoldGate] = [:]
    /// True while a broken gate is waiting for its key to be pressed again.
    private(set) var gateLocked = false

    init(_ score: Score, _ hands: HandSelection, loop: Measures? = nil, toleranceMs: Double = TimingTolerance.standard.toleranceMs, holdFullBeats: Bool = false, msPerWhole: Double = 2000) {
        self.score = score
        self.hands = hands
        self.loop = loop
        self.toleranceMs = toleranceMs
        self.holdFullBeats = holdFullBeats
        self.msPerWhole = msPerWhole
        together = TogetherGate(toleranceMs: toleranceMs)
        range = score.stepRange(loop)
        position = firstPlayable() ?? -1
        walkPosition = position
        finished = position < 0
    }

    /// Tempo may change mid-pass; the next hold reads this.
    func setMsPerWhole(_ v: Double) { msPerWhole = v }

    /// Applied from the next step when a hold is running.
    func setHoldFullBeats(_ v: Bool) {
        if holding { pendingHoldFullBeats = v } else { holdFullBeats = v }
    }

    func setToleranceMs(_ v: Double) {
        if holding { pendingToleranceMs = v } else {
            toleranceMs = v
            together.toleranceMs = v
        }
    }

    var cursor: Int { holding && walkPosition >= 0 ? walkPosition : position }

    var remaining: Set<Int> { position < 0 || holding ? [] : expected(position).subtracting(together.played) }

    func expected(_ index: Int) -> Set<Int> {
        guard score.steps.indices.contains(index) else { return [] }
        return score.expected(score.steps[index], hands)
    }

    /// Next student step after `position`, nil at the region end or a wrap.
    func nextStudentStep() -> Int? { nextPlayable(position + 1) }

    func onNoteOn(_ midi: Int, at: Double = 0) -> [FollowEvent] {
        down.insert(midi)
        if finished { return [.ignored] }
        checkGates(at: at)
        if gateLocked {
            // Re-pressing a broken gate key is how the student resumes; it is never a wrong note.
            if var gate = gates[midi], gate.broken {
                gate.broken = false
                gate.startedAt = at
                gate.originTime = scoreTime(at: at)
                gates[midi] = gate
                gateLocked = gates.values.contains { $0.broken }
                return [.ignored]
            }
            return [.ignored]
        }
        if at > lateIgnoreUntil + 1e-9 { lateIgnore.removeAll() }
        if lateIgnore.contains(midi), at <= lateIgnoreUntil + 1e-9 { return [.ignored] }
        if holding { return onHoldNoteOn(midi, at: at) }
        return acceptKey(midi, at: at)
    }

    func onNoteOff(_ midi: Int, at: Double = 0) -> [FollowEvent] {
        down.remove(midi)
        together.release(midi)
        if finished { return [checkSpanning(midi, at: at)] }
        checkGates(at: at)
        if var gate = gates[midi] {
            let need = gate.end - toleranceMs / max(msPerWhole, 1)
            if gateScoreTime(gate, at: at) + 1e-9 < need {
                gate.broken = true
                gates[midi] = gate
                gateLocked = true
                holding = false
                walkPosition = position
                walkTarget = -1
                together.reset()
                keyNeedMs.removeAll()
                missedSteps.insert(gate.step)
                applyPendingSettings()
                var out: [FollowEvent] = [.cut(step: position)]
                if timingMistakes.insert(gate.step).inserted {
                    let e = FollowEvent.short(step: gate.step, midi: midi)
                    mistakes.append(e)
                    out.append(e)
                }
                // The step's own keys were played; move the cursor to the blocked next step
                // so re-pressing the gate key lets the student continue without replaying them.
                if gate.step == position, let next = nextPlayable(position + 1) {
                    position = next
                    walkPosition = next
                }
                return out
            }
            gates.removeValue(forKey: midi)
            countCorrect(gate.step)
            return [checkSpanning(midi, at: at)]
        }
        if holding {
            if let need = keyNeedMs[midi], at + 1e-9 < holdStartedAt + need, !isStaccato(position, midi) {
                return failShort(midi, at: at, feedNext: false)
            }
            return [checkSpanning(midi, at: at)]
        }
        return [checkSpanning(midi, at: at)]
    }

    /// Advances a hold and walks rest steps at tempo. Empty when nothing changed.
    func tick(at: Double) -> [FollowEvent] {
        if finished || !holding { return [] }
        var out: [FollowEvent] = []
        let nowTime = holdOriginTime + max(0, at - holdStartedAt) / holdMsPerWhole
        let target = walkTarget
        var walk = walkPosition
        while target >= 0, walk + 1 < target, score.steps.indices.contains(walk + 1),
              score.steps[walk + 1].time <= nowTime + 1e-9 {
            walk += 1
            walkPosition = walk
            out.append(.walked(step: walk))
        }
        checkGates(at: at)
        if at + 1e-9 >= holdStartedAt + gateMs {
            out.append(contentsOf: finishHold(at: at))
        }
        return out
    }

    /// A hold cut off from outside: wait again on the struck step.
    func cancelHold() {
        guard holding else { return }
        holding = false
        walkPosition = position
        walkTarget = -1
        keyNeedMs.removeAll()
        together.reset()
        gates.removeAll()
        gateLocked = false
        applyPendingSettings()
    }

    /// Moves to the next step as if it had been played; for a 跳过 button.
    func skip() -> FollowEvent {
        holding = false
        walkPosition = position
        together.reset()
        keyNeedMs.removeAll()
        lateIgnore.removeAll()
        spanning.removeAll()
        gates.removeAll()
        gateLocked = false
        applyPendingSettings()
        if !finished { missedSteps.insert(position) }
        return finished ? .ignored : advance()
    }

    private func applyPendingSettings() {
        if let v = pendingHoldFullBeats { holdFullBeats = v; pendingHoldFullBeats = nil }
        if let v = pendingToleranceMs {
            toleranceMs = v
            together.toleranceMs = v
            pendingToleranceMs = nil
        }
    }

    private func acceptKey(_ midi: Int, at: Double) -> [FollowEvent] {
        let want = expected(position)
        if !want.contains(midi), score.graces(score.steps[position], hands).contains(midi) { return [.ignored] }
        if !want.contains(midi) {
            let e = FollowEvent.wrong(step: position, midi: midi)
            mistakes.append(e)
            missedSteps.insert(position)
            return [e]
        }
        together.press(midi, at: at)
        if !together.allStruck(want) {
            return [.partial(step: position, remaining: remaining)]
        }
        return decide(want, at: at)
    }

    /// Every expected key has been struck: they must land together and still be held,
    /// otherwise the cursor stays here until a fresh simultaneous press.
    private func decide(_ want: Set<Int>, at: Double) -> [FollowEvent] {
        var out: [FollowEvent] = []
        let ok = together.together(want)
        let allDown = want.isSubset(of: together.held)
        guard ok && allDown else {
            together.reset()
            missedSteps.insert(position)
            if timingMistakes.insert(position).inserted {
                let e = FollowEvent.apart(step: position)
                mistakes.append(e)
                out.append(e)
            }
            return out
        }
        if holdFullBeats {
            out.append(beginHold(at: at))
            return out
        }
        out.append(advance())
        return out
    }

    private func failShort(_ midi: Int, at: Double, feedNext: Bool) -> [FollowEvent] {
        holding = false
        walkPosition = position
        walkTarget = -1
        together.reset()
        keyNeedMs.removeAll()
        spanning = spanning.filter { $0.value.step != position }
        missedSteps.insert(position)
        applyPendingSettings()
        var out: [FollowEvent] = [.cut(step: position)]
        if timingMistakes.insert(position).inserted {
            let e = FollowEvent.short(step: position, midi: midi)
            mistakes.append(e)
            out.append(e)
        }
        out.append(advance())
        if feedNext { out.append(contentsOf: onNoteOn(midi, at: at)) }
        return out
    }

    private func beginHold(at: Double) -> FollowEvent {
        holding = true
        holdStartedAt = at
        holdMsPerWhole = msPerWhole
        holdOriginTime = score.steps[position].time
        walkPosition = position
        walkTarget = nextPlayable(position + 1) ?? -1
        let gate = gateWhole()
        gateMs = gate * holdMsPerWhole
        keyNeedMs.removeAll()
        // Two voices can share a key: hold it for the longer note.
        var dur: [Int: Double] = [:]
        var stac: [Int: Bool] = [:]
        for n in score.steps[position].notes where hands.includes(n.hand) && !n.tieContinuation && !n.grace {
            dur[n.midi] = max(dur[n.midi] ?? 0, n.duration)
            stac[n.midi] = (stac[n.midi] ?? true) && n.staccato
        }
        let nextKeys = nextExpected()
        for (midi, duration) in dur {
            let span = min(duration, gate)
            let spanMs = span * holdMsPerWhole
            keyNeedMs[midi] = stac[midi] == true ? 0 : max(spanMs / 2, spanMs - toleranceMs)
            if duration > gate + 1e-9 {
                let end = score.steps[position].time + duration
                spanning[midi] = (position, end)
                // Only a genuine long note that covers other keys becomes a gate. A same-key
                // restrike inside the note is handled by spanning/restrikeAllowed instead.
                if !nextKeys.contains(midi) {
                    gates[midi] = HoldGate(step: position, end: end, startedAt: at, originTime: score.steps[position].time)
                }
            }
        }
        together.reset()
        lateIgnore.removeAll()
        lateIgnoreUntil = -1
        return .holding(step: position)
    }

    private func onHoldNoteOn(_ midi: Int, at: Double) -> [FollowEvent] {
        let nextKeys = nextExpected()
        if nextKeys.contains(midi) {
            // While the gate key is still down, the next step's key is accepted at any time.
            var events = finishHold(at: at)
            events.append(contentsOf: onNoteOn(midi, at: at))
            return events
        }
        if expected(position).contains(midi) { return [.ignored] }
        if score.graces(score.steps[position], hands).contains(midi) { return [.ignored] }
        if let next = nextPlayable(position + 1) ?? (loop != nil ? firstPlayable() : nil),
           score.graces(score.steps[next], hands).contains(midi) { return [.ignored] }
        let e = FollowEvent.wrong(step: position, midi: midi)
        mistakes.append(e)
        missedSteps.insert(position)
        return [e]
    }

    private func finishHold(at: Double) -> [FollowEvent] {
        holding = false
        lateIgnore.removeAll()
        lateIgnoreUntil = -1
        keyNeedMs.removeAll()
        walkTarget = -1
        applyPendingSettings()
        let from = position
        // A step whose gate key is still held is only credited once the gate is satisfied.
        if !gates.values.contains(where: { $0.step == from && !$0.broken }) {
            countCorrect(from)
        }
        if let next = nextPlayable(from + 1) {
            position = next
            walkPosition = next
            return [.advanced(from: from, to: next, wrapped: false)]
        }
        if loop != nil {
            guard let first = firstPlayable() else {
                finished = true
                spanning.removeAll()
                gates.removeAll()
                gateLocked = false
                walkPosition = from
                return [.finished(from: from)]
            }
            position = first
            walkPosition = first
            missedSteps.removeAll()
            timingMistakes.removeAll()
            lateIgnore.removeAll()
            spanning.removeAll()
            gates.removeAll()
            gateLocked = false
            return [.advanced(from: from, to: position, wrapped: true)]
        }
        finished = true
        spanning.removeAll()
        gates.removeAll()
        gateLocked = false
        walkPosition = from
        return [.finished(from: from)]
    }

    private func countCorrect(_ from: Int) {
        if !missedSteps.contains(from) { correctSteps += 1 }
    }

    /// Satisfies gates whose written duration has elapsed, and drops their "short" mark.
    private func checkGates(at: Double) {
        guard !gates.isEmpty else { return }
        for (midi, gate) in Array(gates) where !gate.broken {
            let need = gate.end - toleranceMs / max(msPerWhole, 1)
            if gateScoreTime(gate, at: at) + 1e-9 >= need {
                gates.removeValue(forKey: midi)
                countCorrect(gate.step)
            }
        }
    }

    private func gateScoreTime(_ gate: HoldGate, at: Double) -> Double {
        gate.originTime + max(0, at - gate.startedAt) / max(msPerWhole, 1)
    }

    private func checkSpanning(_ midi: Int, at: Double) -> FollowEvent {
        guard let span = spanning[midi] else { return .ignored }
        if down.contains(midi) { return .ignored }
        // The same key may have to be struck again while the earlier note is still written.
        if restrikeAllowed(midi, at: at) {
            spanning.removeValue(forKey: midi)
            return .ignored
        }
        let need = span.end - toleranceMs / max(msPerWhole, 1)
        if scoreTime(at: at) + 1e-9 < need {
            spanning.removeValue(forKey: midi)
            missedSteps.insert(span.step)
            let e: FollowEvent = holding ? .spanShort(step: span.step, midi: midi) : .short(step: span.step, midi: midi)
            mistakes.append(e)
            return e
        }
        spanning.removeValue(forKey: midi)
        return .ignored
    }

    private func restrikeAllowed(_ midi: Int, at: Double) -> Bool {
        if !holding { return expected(position).contains(midi) }
        guard nextExpected().contains(midi) else { return false }
        let open = max(gateMs / 2, gateMs - toleranceMs)
        return at + 1e-9 >= holdStartedAt + open
    }

    private func scoreTime(at: Double) -> Double {
        if holding { return holdOriginTime + max(0, at - holdStartedAt) / holdMsPerWhole }
        guard position >= 0, score.steps.indices.contains(position) else { return 0 }
        return score.steps[position].time
    }

    private func isStaccato(_ step: Int, _ midi: Int) -> Bool {
        score.steps[step].notes.contains { $0.midi == midi && $0.staccato && hands.includes($0.hand) }
    }

    private func nextExpected() -> Set<Int> {
        guard let n = nextPlayable(position + 1) else {
            if loop != nil, let first = firstPlayable() { return expected(first) }
            return []
        }
        return expected(n)
    }

    /// Whole notes from this step until the next student step, the region end, or this step's own notes.
    private func gateWhole() -> Double {
        let t0 = score.steps[position].time
        if let next = nextPlayable(position + 1) { return max(0, score.steps[next].time - t0) }
        if loop != nil { return max(0, score.span(loop).end - t0) }
        let durs = score.steps[position].notes.filter { hands.includes($0.hand) && !$0.tieContinuation && !$0.grace }.map(\.duration)
        return durs.max() ?? 0
    }

    private func advance() -> FollowEvent {
        let from = position
        together.reset()
        lateIgnore.removeAll()
        lateIgnoreUntil = -1
        applyPendingSettings()
        countCorrect(from)
        if let next = nextPlayable(from + 1) {
            position = next
            walkPosition = next
            return .advanced(from: from, to: next, wrapped: false)
        }
        if loop != nil {
            guard let first = firstPlayable() else {
                finished = true
                spanning.removeAll()
                gates.removeAll()
                gateLocked = false
                return .finished(from: from)
            }
            position = first
            walkPosition = first
            missedSteps.removeAll()
            timingMistakes.removeAll()
            spanning.removeAll()
            gates.removeAll()
            gateLocked = false
            return .advanced(from: from, to: position, wrapped: true)
        }
        finished = true
        spanning.removeAll()
        gates.removeAll()
        gateLocked = false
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
    case apart(step: Int)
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
    /// Strike times stay with the step they were played for.
    private var stepTogether: [TogetherGate]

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
        stepTogether = steps.map { _ in TogetherGate(toleranceMs: toleranceMs) }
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

    func onNoteOff(_ midi: Int) {
        for i in stepTogether.indices { stepTogether[i].release(midi) }
    }

    func onNoteOn(_ midi: Int, at: Double = 0) -> [TempoEvent] {
        if steps.isEmpty || finished { return [] }
        let activeStall = stalled ? stalledAt : -1
        if activeStall >= 0, score.expected(steps[activeStall], hands).contains(midi) {
            return strikeStalled(midi, at: at, step: activeStall, deviationMs: toleranceMs * 0.85)
        }
        var best = -1
        var bestDist = Double.greatestFiniteMagnitude
        for (i, s) in steps.enumerated() {
            let d = abs(s.time - regionStart - virtualElapsed)
            if d <= tolerance + 1e-9, pending[i].contains(midi), d < bestDist { best = i; bestDist = d }
        }
        if best >= 0 {
            stepTogether[best].press(midi, at: at)
            pending[best].remove(midi)
            hits += 1
            if pending[best].isEmpty {
                stepTogether[best].reset()
                if best == stalledAt { stalledAt = -1 }
            }
            return [.hit(step: steps[best].index, midi: midi, deviationMs: (virtualElapsed - (steps[best].time - regionStart)) * msPerWhole)]
        }
        // Already counted for the open step: renew the strike, do not count again.
        if let earliest = pending.firstIndex(where: { !$0.isEmpty }),
           score.expected(steps[earliest], hands).contains(midi),
           !pending[earliest].contains(midi) {
            stepTogether[earliest].press(midi, at: at)
            return []
        }
        if steps.contains(where: { abs($0.time - regionStart - virtualElapsed) <= tolerance + 1e-9 && score.graces($0, hands).contains(midi) }) { return [] }
        let near = activeStall >= 0 ? activeStall : max(0, steps.lastIndex { $0.time - regionStart <= virtualElapsed + tolerance } ?? -1)
        wrongs += 1
        return [.wrong(step: steps[near].index, midi: midi)]
    }

    private func strikeStalled(_ midi: Int, at: Double, step: Int, deviationMs: Double) -> [TempoEvent] {
        let want = score.expected(steps[step], hands)
        stepTogether[step].press(midi, at: at)
        var out: [TempoEvent] = []
        if pending[step].contains(midi) {
            pending[step].remove(midi)
            hits += 1
            out.append(.hit(step: steps[step].index, midi: midi, deviationMs: deviationMs))
        }
        if !pending[step].isEmpty { return out }
        if !stepTogether[step].together(want) {
            wrongs += 1
            out.append(.apart(step: steps[step].index))
        }
        stalledAt = -1
        stepTogether[step].reset()
        return out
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
