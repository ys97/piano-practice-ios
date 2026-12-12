import Foundation

enum KeySignature: String, CaseIterable, Sendable {
    case c = "C", g = "G", d = "D", a = "A", f = "F", bb = "BB", eb = "EB"

    var zh: String {
        switch self {
        case .c: "C 大调"
        case .g: "G 大调"
        case .d: "D 大调"
        case .a: "A 大调"
        case .f: "F 大调"
        case .bb: "B♭ 大调"
        case .eb: "E♭ 大调"
        }
    }

    var fifths: Int {
        switch self {
        case .c: 0
        case .g: 1
        case .d: 2
        case .a: 3
        case .f: -1
        case .bb: -2
        case .eb: -3
        }
    }

    var preferFlat: Bool { fifths < 0 }

    func diatonicPitchClasses() -> Set<Int> {
        let tonic = floorMod(fifths * 7, 12)
        return Set([0, 2, 4, 5, 7, 9, 11].map { (tonic + $0) % 12 })
    }

    func spell(_ midi: Int) -> SpelledNote { SpelledNote.fromMidi(midi, preferFlat: preferFlat) }

    private static let sharpLetters = [3, 0, 4, 1, 5, 2, 6] // F C G D A E B
    private static let flatLetters = [6, 2, 5, 1, 4, 0, 3] // B E A D G C F
    private static let trebleSharpSteps = [10, 7, 11, 8, 5, 9, 6]
    private static let trebleFlatSteps = [6, 9, 5, 8, 4, 7, 3]
    private static let bassSharpSteps = [-4, -7, -3, -6, -9, -5, -8]
    private static let bassFlatSteps = [-8, -5, -9, -6, -10, -7, -11]

    /// The accidental implied by this key signature for `letter` (C = 0 ... B = 6): +1, -1 or 0.
    func accidentalForLetter(_ letter: Int) -> Int {
        if fifths > 0, Self.sharpLetters.prefix(fifths).contains(letter) { return 1 }
        if fifths < 0, Self.flatLetters.prefix(-fifths).contains(letter) { return -1 }
        return 0
    }

    /// Diatonic steps where the key signature's sharps (F C G) or flats (B E A) are engraved on `clef`.
    func accidentalSteps(_ clef: Clef) -> [Int] {
        if fifths > 0 { return Array((clef == .treble ? Self.trebleSharpSteps : Self.bassSharpSteps).prefix(fifths)) }
        if fifths < 0 { return Array((clef == .treble ? Self.trebleFlatSteps : Self.bassFlatSteps).prefix(-fifths)) }
        return []
    }
}

/// Grand staff geometry in a 760 × 332 view box; the renderer scales it to fit.
enum StaffMetrics {
    static let width: Double = 760
    static let height: Double = 332
    static let leftX: Double = 78
    static let rightX: Double = 716
    static let lineSpacing: Double = 16
    static let halfStep: Double = 8
    static let trebleTopY: Double = 76 // F5, step 10
    static let trebleBottomY: Double = 140 // E4, step 2
    static let bassTopY: Double = 192 // A3, step -2
    static let bassBottomY: Double = 256 // G2, step -10
    /// First x where notes may go, right of the clefs.
    static let noteAreaStart: Double = 170
    static let noteAreaEnd: Double = 690
}

enum StaffLayout {
    static func stepToY(_ step: Int, _ clef: Clef) -> Double {
        switch clef {
        case .treble: StaffMetrics.trebleBottomY - Double(step - 2) * StaffMetrics.halfStep
        case .bass: StaffMetrics.bassTopY - Double(step + 2) * StaffMetrics.halfStep
        }
    }

    static func autoClef(midi: Int) -> Clef { midi >= 60 ? .treble : .bass }

    static func autoClef(_ note: SpelledNote) -> Clef { note.diatonicStep >= 0 ? .treble : .bass }

    /// The middle line's step: stems go up below it and down from it upwards.
    static func middleStep(_ clef: Clef) -> Int { clef == .treble ? 6 : -6 }

    /// Steps of the bottom and top lines.
    static func staffRange(_ clef: Clef) -> (bottom: Int, top: Int) { clef == .treble ? (2, 10) : (-10, -2) }

    /// Steps that need a ledger line for a note on `step`.
    static func ledgerSteps(_ step: Int, _ clef: Clef) -> [Int] {
        let (bottom, top) = staffRange(clef)
        if step <= bottom - 2 { return stride(from: bottom - 2, through: step, by: -1).filter { ($0 - bottom) % 2 == 0 } }
        if step >= top + 2 { return (top + 2...step).filter { ($0 - top) % 2 == 0 } }
        return []
    }

    /// Where a note sits, in words a beginner uses: "高音谱表 · 第 2 线", "低音谱表 · 上加 1 线（中央 C）".
    static func describe(_ step: Int, _ clef: Clef) -> String {
        let clefName = clef == .treble ? "高音谱表" : "低音谱表"
        let (bottom, top) = staffRange(clef)
        let position: String
        if (bottom...top).contains(step) {
            let offset = step - bottom
            position = "第 \(offset / 2 + 1) \(offset % 2 == 0 ? "线" : "间")"
        } else if step < bottom {
            let below = bottom - step
            position = "下加 \(Int(ceil(Double(below) / 2))) \(below % 2 == 0 ? "线" : "间")"
        } else {
            let above = step - top
            position = "上加 \(Int(ceil(Double(above) / 2))) \(above % 2 == 0 ? "线" : "间")"
        }
        return "\(clefName) · \(position)\(landmarkTag(step, clef))"
    }

    private static func landmarkTag(_ step: Int, _ clef: Clef) -> String {
        if step == 0 { return "（中央 C）" }
        switch (clef, step) {
        case (.treble, 4): return "（高音 G 锚点）"
        case (.treble, 7): return "（高音 C 锚点）"
        case (.bass, -4): return "（低音 F 锚点）"
        case (.bass, -7): return "（低音 C 锚点）"
        default: return ""
        }
    }

    /// Anchor notes drawn as faint guide lines.
    static let landmarks: [(SpelledNote, Clef)] = [
        (.parse("C5"), .treble), (.parse("G4"), .treble), (.parse("C4"), .treble), (.parse("F3"), .bass), (.parse("C3"), .bass),
    ]
}
