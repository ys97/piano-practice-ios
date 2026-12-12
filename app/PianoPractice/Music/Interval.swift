/// Simple intervals up to the octave, named the way Chinese beginner books do.
enum Interval: String, CaseIterable, Hashable, Sendable {
    case minor2, major2, minor3, major3, perfect4, tritone, perfect5, minor6, major6, minor7, major7, octave

    var number: Int {
        switch self {
        case .minor2, .major2: 2
        case .minor3, .major3: 3
        case .perfect4, .tritone: 4
        case .perfect5: 5
        case .minor6, .major6: 6
        case .minor7, .major7: 7
        case .octave: 8
        }
    }

    var semitones: Int { Interval.allCases.firstIndex(of: self)! + 1 }

    var zh: String {
        ["小二度", "大二度", "小三度", "大三度", "纯四度", "增四度", "纯五度", "小六度", "大六度", "小七度", "大七度", "纯八度"][semitones - 1]
    }

    var short: String { ["m2", "M2", "m3", "M3", "P4", "A4", "P5", "m6", "M6", "m7", "M7", "P8"][semitones - 1] }

    /// Second through octave: the beginner default.
    static let beginner = Set(allCases)

    static func ofSemitones(_ s: Int) -> Interval? { allCases.first { $0.semitones == s } }

    /// The interval between two keys regardless of order, or nil when not in 1...12 semitones.
    static func between(_ a: Int, _ b: Int) -> Interval? { ofSemitones(abs(a - b)) }
}

enum IntervalDirection: String, CaseIterable, Hashable, Sendable {
    case up, down
    var zh: String { self == .up ? "上行" : "下行" }
}

/// Spells the note `interval` above (or below) `root` with the letter the interval number
/// implies: C4 + 小三度 = E♭4, not D♯4. Nil when that needs more than a double accidental.
func spellInterval(_ root: SpelledNote, _ interval: Interval, _ direction: IntervalDirection = .up) -> SpelledNote? {
    let sign = direction == .up ? 1 : -1
    let natural = SpelledNote.fromStep(root.diatonicStep + sign * (interval.number - 1))
    let accidental = root.midi + sign * interval.semitones - natural.midi
    guard (-2...2).contains(accidental) else { return nil }
    return natural.with(accidental: accidental)
}
