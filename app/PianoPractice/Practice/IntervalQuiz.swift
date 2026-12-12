enum IntervalMode: String, CaseIterable, Sendable {
    case playSecond = "PLAY_SECOND", nameShown = "NAME_SHOWN", ear = "EAR"
    var zh: String {
        switch self {
        case .playSecond: "弹出第二个音"
        case .nameShown: "识别谱上音程"
        case .ear: "听辨音程"
        }
    }
}

struct IntervalConfig: Hashable, Sendable {
    var mode: IntervalMode = .playSecond
    var intervals: Set<Interval> = Interval.beginner
    var directions: Set<IntervalDirection> = [.up]
    var harmonic = false
    var lowMidi = 48 // C3
    var highMidi = 79 // G5
}

struct IntervalQuestion: Equatable, Sendable {
    let root: SpelledNote
    let second: SpelledNote
    let interval: Interval
    let direction: IntervalDirection
    let clef: Clef
}

enum IntervalResult: Equatable {
    case correct(IntervalQuestion)
    case wrong(IntervalQuestion, played: Int?, chosen: Interval?)
    /// A key that counts toward the answer but does not settle it yet.
    case partial
}

final class IntervalQuiz {
    let config: IntervalConfig
    private var random: AnyRandom
    private(set) var question: IntervalQuestion!
    private(set) var correct = 0
    private(set) var wrong = 0
    private(set) var streak = 0
    private var pressed = Set<Int>()
    /// Whether the current question has already been answered wrongly once.
    private(set) var missed = false

    var accuracy: Double? { correct + wrong == 0 ? nil : Double(correct) / Double(correct + wrong) }

    init(_ config: IntervalConfig, random: any RandomNumberGenerator = SystemRandomNumberGenerator()) {
        precondition(!config.intervals.isEmpty && !config.directions.isEmpty)
        self.config = config
        self.random = AnyRandom(random)
        question = next(nil)
    }

    /// A key press. Nil when the key is ignored (the root in 弹出第二个音, any key in 听辨).
    func onNote(_ midi: Int) -> IntervalResult? {
        let q = question!
        switch config.mode {
        case .ear:
            return nil
        case .playSecond:
            if midi == q.second.midi { return markCorrect() }
            if midi == q.root.midi { return nil }
            return markWrong(midi, nil)
        case .nameShown:
            if midi != q.root.midi && midi != q.second.midi { return markWrong(midi, nil) }
            pressed.insert(midi)
            return pressed.contains(q.root.midi) && pressed.contains(q.second.midi) ? markCorrect() : .partial
        }
    }

    func answer(_ interval: Interval) -> IntervalResult {
        interval == question.interval ? markCorrect() : markWrong(nil, interval)
    }

    func nextQuestion() {
        question = next(question)
        pressed.removeAll()
        missed = false
    }

    private func markCorrect() -> IntervalResult {
        let q = question!
        if !missed {
            correct += 1
            streak += 1
        }
        nextQuestion()
        return .correct(q)
    }

    private func markWrong(_ played: Int?, _ chosen: Interval?) -> IntervalResult {
        if !missed { wrong += 1 }
        missed = true
        streak = 0
        pressed.removeAll()
        return .wrong(question, played: played, chosen: chosen)
    }

    private func next(_ previous: IntervalQuestion?) -> IntervalQuestion {
        // Keep the enum's order so a seeded generator picks the same as Kotlin's toList().
        let intervals = Interval.allCases.filter(config.intervals.contains)
        let directions = IntervalDirection.allCases.filter(config.directions.contains)
        let roots = (config.lowMidi...config.highMidi).filter(isWhiteKey)
        for _ in 0..<500 {
            let interval = intervals[Int.random(in: 0..<intervals.count, using: &random)]
            let direction = directions[Int.random(in: 0..<directions.count, using: &random)]
            let root = SpelledNote.fromMidi(roots[Int.random(in: 0..<roots.count, using: &random)])
            guard let second = spellInterval(root, interval, direction),
                  (-1...1).contains(second.accidental),
                  (config.lowMidi...config.highMidi).contains(second.midi) else { continue }
            // A3 and up reads comfortably on the treble staff with ledger lines.
            let clef: Clef = min(root.midi, second.midi) >= 57 ? .treble : .bass
            guard fits(root, clef), fits(second, clef) else { continue }
            let q = IntervalQuestion(root: root, second: second, interval: interval, direction: direction, clef: clef)
            if let previous, q.root == previous.root, q.interval == previous.interval, intervals.count + roots.count > 2 { continue }
            return q
        }
        preconditionFailure("no interval question fits \(config)")
    }

    // Keep both notes within three ledger lines of the chosen staff.
    private func fits(_ note: SpelledNote, _ clef: Clef) -> Bool {
        let (bottom, top) = StaffLayout.staffRange(clef)
        return (bottom - 6...top + 6).contains(note.diatonicStep)
    }
}
