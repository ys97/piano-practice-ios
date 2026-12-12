import Foundation

enum Clef: String, Sendable { case treble, bass }

enum NoteNaming: Int, CaseIterable, Sendable { case letter, solfege }

private let letters: [Character] = ["C", "D", "E", "F", "G", "A", "B"]
private let solfegeNames = ["do", "re", "mi", "fa", "sol", "la", "si"]
private let letterSemitones = [0, 2, 4, 5, 7, 9, 11]

// Pitch classes spelled for each preference: letter index plus accidental.
private let sharpSpelling = [(0, 0), (0, 1), (1, 0), (1, 1), (2, 0), (3, 0), (3, 1), (4, 0), (4, 1), (5, 0), (5, 1), (6, 0)]
private let flatSpelling = [(0, 0), (1, -1), (1, 0), (2, -1), (2, 0), (3, 0), (4, -1), (4, 0), (5, -1), (5, 0), (6, -1), (6, 0)]

func floorMod(_ a: Int, _ n: Int) -> Int { ((a % n) + n) % n }
func floorDiv(_ a: Int, _ n: Int) -> Int { Int((Double(a) / Double(n)).rounded(.down)) }

/// A note spelled with a letter, so it has a definite line or space on the staff
/// (C♯4 and D♭4 share a key but not a staff position).
struct SpelledNote: Hashable, Sendable {
    let letter: Int
    let accidental: Int
    let octave: Int

    init(letter: Int, accidental: Int, octave: Int) {
        precondition((0...6).contains(letter), "letter \(letter)")
        precondition((-2...2).contains(accidental), "accidental \(accidental)")
        self.letter = letter
        self.accidental = accidental
        self.octave = octave
    }

    var midi: Int { (octave + 1) * 12 + letterSemitones[letter] + accidental }

    /// Diatonic steps from middle C: C4 = 0, D4 = 1, B3 = -1.
    var diatonicStep: Int { (octave - 4) * 7 + letter }

    var accidentalSymbol: String {
        switch accidental {
        case -2: "𝄫"
        case -1: "♭"
        case 1: "♯"
        case 2: "𝄪"
        default: ""
        }
    }

    func label(_ naming: NoteNaming, withOctave: Bool = true) -> String {
        let o = withOctave ? "\(octave)" : ""
        switch naming {
        case .letter: return "\(letters[letter])\(accidentalSymbol)\(o)"
        case .solfege: return "\(accidentalSymbol)\(solfegeNames[letter])\(o)"
        }
    }

    func with(accidental: Int) -> SpelledNote { SpelledNote(letter: letter, accidental: accidental, octave: octave) }

    static func fromMidi(_ midi: Int, preferFlat: Bool = false) -> SpelledNote {
        let (letter, acc) = (preferFlat ? flatSpelling : sharpSpelling)[floorMod(midi, 12)]
        return SpelledNote(letter: letter, accidental: acc, octave: floorDiv(midi, 12) - 1)
    }

    /// The note on `step` (C4 = 0) raised or lowered by `accidental`.
    static func fromStep(_ step: Int, accidental: Int = 0) -> SpelledNote {
        SpelledNote(letter: floorMod(step, 7), accidental: accidental, octave: 4 + floorDiv(step, 7))
    }

    static func parse(_ text: String) -> SpelledNote {
        let chars = Array(text)
        guard let letter = letters.firstIndex(of: Character(chars[0].uppercased())) else { preconditionFailure("bad note \(text)") }
        var i = 1
        var acc = 0
        while i < chars.count, "#b♯♭".contains(chars[i]) {
            acc += (chars[i] == "#" || chars[i] == "♯") ? 1 : -1
            i += 1
        }
        return SpelledNote(letter: letter, accidental: acc, octave: Int(String(chars[i...]))!)
    }
}

func isWhiteKey(_ midi: Int) -> Bool { [0, 2, 4, 5, 7, 9, 11].contains(floorMod(midi, 12)) }

func midiLabel(_ midi: Int, _ naming: NoteNaming, preferFlat: Bool = false, withOctave: Bool = true) -> String {
    SpelledNote.fromMidi(midi, preferFlat: preferFlat).label(naming, withOctave: withOctave)
}

/// Lets a stored existential generator be passed `inout` to `random(in:using:)`.
struct AnyRandom: RandomNumberGenerator {
    var base: any RandomNumberGenerator
    init(_ base: any RandomNumberGenerator) { self.base = base }
    mutating func next() -> UInt64 { base.next() }
}

/// SplitMix64: a small seeded generator for reproducible tests.
struct SeededRandom: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
