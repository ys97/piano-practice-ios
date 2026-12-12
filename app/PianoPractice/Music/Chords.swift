private struct ChordShape {
    let intervals: Set<Int>
    let suffix: String
    let zh: String
}

private let shapes = [
    ChordShape(intervals: [0, 4, 7], suffix: "", zh: "大三和弦"),
    ChordShape(intervals: [0, 3, 7], suffix: "m", zh: "小三和弦"),
    ChordShape(intervals: [0, 3, 6], suffix: "dim", zh: "减三和弦"),
    ChordShape(intervals: [0, 4, 8], suffix: "aug", zh: "增三和弦"),
    ChordShape(intervals: [0, 4, 7, 10], suffix: "7", zh: "属七和弦"),
    ChordShape(intervals: [0, 4, 7, 11], suffix: "maj7", zh: "大七和弦"),
    ChordShape(intervals: [0, 3, 7, 10], suffix: "m7", zh: "小七和弦"),
    ChordShape(intervals: [0, 3, 6, 10], suffix: "m7♭5", zh: "半减七和弦"),
    ChordShape(intervals: [0, 3, 6, 9], suffix: "dim7", zh: "减七和弦"),
    ChordShape(intervals: [0, 2, 7], suffix: "sus2", zh: "挂二和弦"),
    ChordShape(intervals: [0, 5, 7], suffix: "sus4", zh: "挂四和弦"),
]

/// Names a chord from the sounding keys, e.g. "C 大三和弦" or "G7 属七和弦（第一转位）".
/// Nil for fewer than three pitch classes or an unknown shape.
func nameChord(_ midis: some Collection<Int>, naming: NoteNaming = .letter, preferFlat: Bool = false) -> String? {
    let classes = Set(midis.map { floorMod($0, 12) })
    guard classes.count >= 3, let low = midis.min() else { return nil }
    let bass = floorMod(low, 12)
    for root in classes.sorted(by: { floorMod($0 - bass, 12) < floorMod($1 - bass, 12) }) {
        let rel = Set(classes.map { floorMod($0 - root, 12) })
        guard let shape = shapes.first(where: { $0.intervals == rel }) else { continue }
        let rootName = SpelledNote.fromMidi(60 + root, preferFlat: preferFlat).label(naming, withOctave: false)
        let inversion = switch floorMod(bass - root, 12) {
        case 0: ""
        case 3, 4: "（第一转位）"
        case 6, 7, 8: "（第二转位）"
        default: "（第三转位）"
        }
        let symbol = naming == .letter ? "\(rootName)\(shape.suffix) " : "\(rootName) "
        return "\(symbol)\(shape.zh)\(inversion)"
    }
    return nil
}
