import Testing
@testable import PianoPractice

private func n(_ s: String) -> SpelledNote { SpelledNote.parse(s) }

struct IntervalTests {
    @Test func betweenCountsSemitonesEitherWay() {
        #expect(Interval.between(60, 64) == .major3)
        #expect(Interval.between(64, 60) == .major3)
        #expect(Interval.between(60, 67) == .perfect5)
        #expect(Interval.between(48, 60) == .octave)
        #expect(Interval.between(65, 71) == .tritone)
        #expect(Interval.between(60, 60) == nil)
        #expect(Interval.between(60, 73) == nil)
    }

    @Test func beginnerDefaultIsSecondToOctave() {
        #expect(Interval.beginner.count == 12)
        #expect(Interval.beginner.map(\.number).min() == 2)
        #expect(Interval.beginner.map(\.number).max() == 8)
    }

    @Test func spellsByIntervalNumber() {
        #expect(spellInterval(n("C4"), .minor3) == n("Eb4"))
        #expect(spellInterval(n("E4"), .major3) == n("G#4"))
        #expect(spellInterval(n("B3"), .perfect4) == n("E4"))
        #expect(spellInterval(n("F4"), .tritone) == n("B4"))
        #expect(spellInterval(n("C4"), .octave) == n("C5"))
        #expect(spellInterval(n("B4"), .perfect5) == n("F#5"))
        #expect(spellInterval(n("C4"), .minor7) == n("Bb4"))
        #expect(spellInterval(n("D4"), .major2, .down) == n("C4"))
        #expect(spellInterval(n("C4"), .minor3, .down) == n("A3"))
        #expect(spellInterval(n("C4"), .minor2) == n("Db4"))
    }

    @Test func everySpelledIntervalHasTheRightSize() {
        for root in 48...72 {
            for iv in Interval.allCases {
                for dir in IntervalDirection.allCases {
                    let r = SpelledNote.fromMidi(root)
                    guard let s = spellInterval(r, iv, dir) else { continue }
                    let sign = dir == .up ? 1 : -1
                    #expect(s.midi == r.midi + sign * iv.semitones)
                    #expect(s.diatonicStep - r.diatonicStep == sign * (iv.number - 1))
                }
            }
        }
    }

    @Test func namesChords() {
        #expect(nameChord([60, 64, 67]) == "C 大三和弦")
        #expect(nameChord([57, 60, 64]) == "Am 小三和弦")
        #expect(nameChord([64, 67, 72]) == "C 大三和弦（第一转位）")
        #expect(nameChord([55, 59, 62, 65]) == "G7 属七和弦")
        #expect(nameChord([60, 64, 67], naming: .solfege) == "do 大三和弦")
        #expect(nameChord([60, 64]) == nil)
        #expect(nameChord([60, 61, 62]) == nil)
    }
}

struct StaffLayoutTests {
    @Test func diatonicStepsCountFromMiddleC() {
        #expect(n("C4").diatonicStep == 0)
        #expect(n("D4").diatonicStep == 1)
        #expect(n("B3").diatonicStep == -1)
        #expect(n("C5").diatonicStep == 7)
        #expect(n("C3").diatonicStep == -7)
        #expect(n("C#4").diatonicStep == n("C4").diatonicStep)
        #expect(n("Db4").diatonicStep == n("D4").diatonicStep)
        #expect(n("B#3").midi == 60)
        #expect(n("B#3").diatonicStep == -1)
    }

    @Test func midiSpelling() {
        #expect(SpelledNote.fromMidi(61) == n("C#4"))
        #expect(SpelledNote.fromMidi(61, preferFlat: true) == n("Db4"))
        #expect(SpelledNote.fromMidi(21) == n("A0"))
        #expect(SpelledNote.fromMidi(108) == n("C8"))
        for m in 21...108 {
            #expect(SpelledNote.fromMidi(m).midi == m)
            #expect(SpelledNote.fromMidi(m, preferFlat: true).midi == m)
        }
    }

    @Test func staffLinesLandWhereTheWebPageDrewThem() {
        #expect(StaffLayout.stepToY(n("E4").diatonicStep, .treble) == StaffMetrics.trebleBottomY)
        #expect(StaffLayout.stepToY(n("G4").diatonicStep, .treble) == 124)
        #expect(StaffLayout.stepToY(n("F5").diatonicStep, .treble) == StaffMetrics.trebleTopY)
        #expect(StaffLayout.stepToY(n("A3").diatonicStep, .bass) == StaffMetrics.bassTopY)
        #expect(StaffLayout.stepToY(n("F3").diatonicStep, .bass) == 208)
        #expect(StaffLayout.stepToY(n("G2").diatonicStep, .bass) == StaffMetrics.bassBottomY)
        #expect(StaffLayout.stepToY(0, .treble) == 156)
        #expect(StaffLayout.stepToY(0, .bass) == 176)
    }

    @Test func ledgerLines() {
        #expect(StaffLayout.ledgerSteps(n("C4").diatonicStep, .treble) == [0])
        #expect(StaffLayout.ledgerSteps(n("D4").diatonicStep, .treble) == [])
        #expect(StaffLayout.ledgerSteps(n("B3").diatonicStep, .treble) == [0])
        #expect(StaffLayout.ledgerSteps(n("A3").diatonicStep, .treble) == [0, -2])
        #expect(StaffLayout.ledgerSteps(n("A5").diatonicStep, .treble) == [12])
        #expect(StaffLayout.ledgerSteps(n("G5").diatonicStep, .treble) == [])
        #expect(StaffLayout.ledgerSteps(n("C6").diatonicStep, .treble) == [12, 14])
        #expect(StaffLayout.ledgerSteps(n("C4").diatonicStep, .bass) == [0])
        #expect(StaffLayout.ledgerSteps(n("B3").diatonicStep, .bass) == [])
        #expect(StaffLayout.ledgerSteps(n("E2").diatonicStep, .bass) == [-12])
        #expect(StaffLayout.ledgerSteps(n("C2").diatonicStep, .bass) == [-12, -14])
    }

    @Test func autoClefSplitsAtMiddleC() {
        #expect(StaffLayout.autoClef(midi: 60) == .treble)
        #expect(StaffLayout.autoClef(midi: 59) == .bass)
    }

    @Test func describesPositionsInWords() {
        #expect(StaffLayout.describe(n("E4").diatonicStep, .treble) == "高音谱表 · 第 1 线")
        #expect(StaffLayout.describe(n("G4").diatonicStep, .treble) == "高音谱表 · 第 2 线（高音 G 锚点）")
        #expect(StaffLayout.describe(n("F4").diatonicStep, .treble) == "高音谱表 · 第 1 间")
        #expect(StaffLayout.describe(0, .treble) == "高音谱表 · 下加 1 线（中央 C）")
        #expect(StaffLayout.describe(n("D4").diatonicStep, .treble) == "高音谱表 · 下加 1 间")
        #expect(StaffLayout.describe(n("A5").diatonicStep, .treble) == "高音谱表 · 上加 1 线")
        #expect(StaffLayout.describe(n("F3").diatonicStep, .bass) == "低音谱表 · 第 4 线（低音 F 锚点）")
        #expect(StaffLayout.describe(0, .bass) == "低音谱表 · 上加 1 线（中央 C）")
        #expect(StaffLayout.describe(n("E2").diatonicStep, .bass) == "低音谱表 · 下加 1 线")
    }

    @Test func labels() {
        #expect(n("C#4").label(.letter) == "C♯4")
        #expect(n("Eb4").label(.solfege) == "♭mi4")
        #expect(n("G3").label(.solfege, withOctave: false) == "sol")
    }
}
