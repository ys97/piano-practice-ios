import Foundation

enum ClefChoice: String, CaseIterable, Sendable {
    case treble = "TREBLE", bass = "BASS", grand = "GRAND"
    var zh: String {
        switch self {
        case .treble: "高音"
        case .bass: "低音"
        case .grand: "大谱表"
        }
    }
}

enum SightMode: String, CaseIterable, Sendable {
    case single = "SINGLE", interval = "INTERVAL", triad = "TRIAD"
    var zh: String {
        switch self {
        case .single: "单音"
        case .interval: "双音"
        case .triad: "三和弦"
        }
    }
}

struct SightReadingConfig: Hashable, Sendable {
    var clef: ClefChoice = .treble
    var lowMidi = 60 // C4
    var highMidi = 81 // A5
    var accidentals = false
    var keySignature: KeySignature = .c
    var mode: SightMode = .single

    static func defaultRange(_ clef: ClefChoice) -> ClosedRange<Int> {
        switch clef {
        case .treble: 60...81 // C4–A5
        case .bass: 40...60 // E2–C4
        case .grand: 43...79 // G2–G5
        }
    }

    /// The widest range offered for a clef.
    static func allowedRange(_ clef: ClefChoice) -> ClosedRange<Int> {
        switch clef {
        case .treble: 55...88 // G3–E6
        case .bass: 33...67 // A1–G4
        case .grand: 33...88
        }
    }
}

struct Target: Equatable, Sendable {
    let note: SpelledNote
    let clef: Clef
    let notes: [SpelledNote]

    init(_ note: SpelledNote, _ clef: Clef, _ notes: [SpelledNote]? = nil) {
        self.note = note
        self.clef = clef
        self.notes = notes ?? [note]
    }

    var midis: Set<Int> { Set(notes.map(\.midi)) }
}

enum Judgement: Equatable {
    case correct(target: Target, reactionMs: Int64)
    case partial(target: Target, played: Set<Int>, remaining: Set<Int>)
    case wrong(target: Target, played: Int)
}

/// The 识谱 drill: a queue of random targets; the first is the one to play.
/// Accuracy counts every judged key press.
final class SightReadingSession {
    static let queueSize = 4

    let config: SightReadingConfig
    let pool: [Target]
    private var random: AnyRandom
    private let clock: () -> Int64
    private(set) var queue: [Target] = []
    var current: Target { queue[0] }
    private(set) var playedInCurrent = Set<Int>()
    var remainingMidis: Set<Int> { current.midis.subtracting(playedInCurrent) }

    private(set) var correct = 0
    private(set) var wrong = 0
    private(set) var streak = 0
    private(set) var bestStreak = 0
    private var shownAt: Int64
    private var reactions: [Int64] = []

    var accuracy: Double? { correct + wrong == 0 ? nil : Double(correct) / Double(correct + wrong) }
    var averageReactionMs: Int64? { reactions.isEmpty ? nil : reactions.reduce(0, +) / Int64(reactions.count) }

    init(_ config: SightReadingConfig, random: any RandomNumberGenerator = SystemRandomNumberGenerator(), clock: @escaping () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) }) {
        self.config = config
        self.random = AnyRandom(random)
        self.clock = clock
        pool = Self.buildPool(config)
        precondition(!pool.isEmpty, "empty pool for \(config)")
        shownAt = clock()
        for _ in 0..<Self.queueSize { queue.append(pick(queue.last)) }
    }

    func onNote(_ midi: Int) -> Judgement {
        let target = current
        if !target.midis.contains(midi) {
            wrong += 1
            streak = 0
            return .wrong(target: target, played: midi)
        }
        playedInCurrent.insert(midi)
        let remaining = target.midis.subtracting(playedInCurrent)
        if !remaining.isEmpty { return .partial(target: target, played: playedInCurrent, remaining: remaining) }
        let reaction = clock() - shownAt
        correct += 1
        streak += 1
        bestStreak = max(bestStreak, streak)
        reactions.append(reaction)
        if reactions.count > 20 { reactions.removeFirst() }
        advance()
        return .correct(target: target, reactionMs: reaction)
    }

    func skip() {
        streak = 0
        advance()
    }

    private func advance() {
        playedInCurrent.removeAll()
        queue.removeFirst()
        queue.append(pick(queue.last))
        shownAt = clock()
    }

    private func pick(_ avoid: Target?) -> Target {
        if pool.count == 1 { return pool[0] }
        let avoidMidis = avoid?.midis
        var t: Target
        var tries = 0
        repeat {
            t = pool[Int.random(in: 0..<pool.count, using: &random)]
            tries += 1
        } while avoidMidis != nil && t.midis == avoidMidis && tries < 32
        return t
    }

    private static func clefFor(_ choice: ClefChoice, _ midi: Int) -> Clef {
        switch choice {
        case .treble: .treble
        case .bass: .bass
        case .grand: StaffLayout.autoClef(midi: midi)
        }
    }

    private static func singlePool(_ config: SightReadingConfig) -> [Target] {
        var out: [Target] = []
        if config.keySignature == .c {
            for midi in config.lowMidi...config.highMidi {
                let clef = clefFor(config.clef, midi)
                if isWhiteKey(midi) {
                    out.append(Target(.fromMidi(midi), clef))
                } else if config.accidentals {
                    out.append(Target(.fromMidi(midi, preferFlat: false), clef))
                    out.append(Target(.fromMidi(midi, preferFlat: true), clef))
                }
            }
            return out
        }
        let diatonic = config.keySignature.diatonicPitchClasses()
        for midi in config.lowMidi...config.highMidi where diatonic.contains(floorMod(midi, 12)) || config.accidentals {
            out.append(Target(config.keySignature.spell(midi), clefFor(config.clef, midi)))
        }
        return out
    }

    static func buildPool(_ config: SightReadingConfig) -> [Target] {
        if config.mode == .single { return singlePool(config) }
        let diatonic = config.keySignature.diatonicPitchClasses()
        var clefs: [Clef] = []
        var byClef: [Clef: [SpelledNote]] = [:]
        for midi in config.lowMidi...config.highMidi where diatonic.contains(floorMod(midi, 12)) {
            let clef = clefFor(config.clef, midi)
            if byClef[clef] == nil { clefs.append(clef) }
            byClef[clef, default: []].append(config.keySignature.spell(midi))
        }
        var out: [Target] = []
        for clef in clefs {
            let notes = byClef[clef]!
            switch config.mode {
            case .interval:
                for i in notes.indices {
                    for d in 1...5 where i + d < notes.count {
                        out.append(Target(notes[i], clef, [notes[i], notes[i + d]]))
                    }
                }
            case .triad:
                if notes.count >= 5 {
                    for i in 0...(notes.count - 5) { out.append(Target(notes[i], clef, [notes[i], notes[i + 2], notes[i + 4]])) }
                }
            case .single: break
            }
        }
        return out.isEmpty ? singlePool(config) : out
    }
}
