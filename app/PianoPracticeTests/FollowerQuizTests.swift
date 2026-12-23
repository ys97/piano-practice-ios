import Foundation
import Testing
@testable import PianoPractice

private func hitOf(_ e: TempoEvent?) -> (step: Int, dev: Double)? {
    if case let .hit(s, _, d)? = e { return (s, d) }
    return nil
}

private func hitOf(_ events: [TempoEvent]) -> (step: Int, dev: Double)? {
    for e in events { if case let .hit(s, _, d) = e { return (s, d) } }
    return nil
}

private func isWrong(_ e: TempoEvent?) -> Bool {
    if case .wrong? = e { return true }
    return false
}

private func isWrong(_ events: [TempoEvent]) -> Bool {
    events.contains { if case .wrong = $0 { true } else { false } }
}

struct TempoFollowerTests {
    let score = Score(steps: (0..<8).map { i in step(i, i / 4, Double(i) * 0.25, [ScoreNote(midi: 60 + i, hand: .right)]) }, endTime: 2.0)
    let msPerWhole = 2000.0
    func ms(_ t: Double) -> Double { t / msPerWhole }

    @Test func keyNearItsStepIsAHitWithSignedDeviation() {
        let f = TempoFollower(score, .both, msPerWhole: msPerWhole)
        _ = f.advanceTo(0)
        let early = hitOf(f.onNoteOn(61, ms(500 - 40)))
        #expect(early?.step == 1)
        #expect(abs((early?.dev ?? 0) + 40) < 1e-6)
        #expect(abs((hitOf(f.onNoteOn(62, ms(1000 + 25)))?.dev ?? 0) - 25) < 1e-6)
    }

    @Test func keyFarFromAnyStepIsWrong() {
        let f = TempoFollower(score, .both, msPerWhole: msPerWhole)
        #expect(isWrong(f.onNoteOn(61, ms(250))))
        #expect(isWrong(f.onNoteOn(70, ms(500))))
        #expect(f.wrongs == 2)
    }

    @Test func unplayedStepsAreMissedOnceTheClockPassesThem() {
        let f = TempoFollower(score, .both, msPerWhole: msPerWhole, toleranceMs: 100)
        _ = f.onNoteOn(60, 0)
        let events = f.advanceTo(ms(650))
        #expect(events.count == 2)
        #expect(events.contains(.moved(step: 1)))
        #expect(events.contains(.missed(step: 1, midis: [61])))
        #expect(f.misses == 1)
        #expect(f.hits == 1)
    }

    @Test func cursorFollowsTheClock() {
        let f = TempoFollower(score, .both, msPerWhole: msPerWhole)
        _ = f.advanceTo(0)
        #expect(f.cursor == 0)
        _ = f.advanceTo(ms(1100))
        #expect(f.cursor == 2)
        _ = f.advanceTo(ms(4000 + 500))
        #expect(f.finished)
    }

    @Test func regionIsOnePassStartingAtItsFirstMeasure() {
        let f = TempoFollower(score, .both, region: 1...1, msPerWhole: msPerWhole)
        #expect(f.advanceTo(0) == [.moved(step: 4)])
        let hit = hitOf(f.onNoteOn(64, ms(20)))
        #expect(hit?.step == 4)
        #expect(abs((hit?.dev ?? 0) - 20) < 1e-6)
        _ = f.advanceTo(ms(1600))
        #expect(f.cursor == 7)
        let end = f.advanceTo(ms(2000 + 200))
        #expect(f.finished)
        #expect(end.compactMap { if case let .missed(s, _) = $0 { s } else { nil } } == [7])
        #expect(f.misses == 3)
        #expect(f.onNoteOn(64, ms(2300)) == nil)
    }

    @Test func elasticFollowerStallsOnOverdueStepAndResumesSmoothly() {
        let f = ElasticFollower(score, .both, msPerWhole: msPerWhole, toleranceMs: 100)
        #expect(f.advanceBy(0) == [.moved(step: 0)])
        #expect(!f.stalled)
        let stall = f.advanceBy(ms(300))
        #expect(!stall.contains { if case .missed = $0 { true } else { false } })
        #expect(f.stalled)
        #expect(f.hesitations == 1)
        #expect(abs(f.virtualElapsed - ms(100)) < 1e-9)
        _ = f.advanceBy(ms(200))
        #expect(f.hesitations == 1)
        #expect(f.stalled)
        #expect(f.onNoteOn(70) == [.wrong(step: 0, midi: 70)])
        #expect(f.wrongs == 1)
        let hit = hitOf(f.onNoteOn(60))
        #expect(hit?.step == 0)
        #expect(abs((hit?.dev ?? 0) - 85) < 1e-6)
        #expect(!f.stalled)
        #expect(f.hits == 1)
        #expect(f.advanceBy(ms(420)) == [.moved(step: 1)])
        #expect(abs(f.virtualElapsed - ms(520)) < 1e-9)
        let hit1 = hitOf(f.onNoteOn(61))
        #expect(hit1?.step == 1)
        #expect(abs((hit1?.dev ?? 0) - 20) < 1e-6)
    }

    @Test func elasticFollowerStalledChordCountsOneHesitationAndFinishesAfterRegion() {
        let chord = Score(steps: [
            step(0, 0, 0.0, [ScoreNote(midi: 60, hand: .right), ScoreNote(midi: 64, hand: .right)]),
            step(1, 0, 0.5, [ScoreNote(midi: 67, hand: .right)]),
        ], endTime: 1.0)
        let f = ElasticFollower(chord, .right, msPerWhole: msPerWhole, toleranceMs: 100)
        _ = f.advanceBy(ms(200))
        #expect(f.stalled)
        #expect(f.hesitations == 1)
        #expect(abs((hitOf(f.onNoteOn(60))?.dev ?? 0) - 85) < 1e-6)
        #expect(f.stalled)
        _ = f.advanceBy(ms(100))
        #expect(f.hesitations == 1)
        #expect(abs((hitOf(f.onNoteOn(64))?.dev ?? 0) - 85) < 1e-6)
        #expect(!f.stalled)
        _ = f.advanceBy(ms(900))
        let h3 = hitOf(f.onNoteOn(67))
        #expect(h3 != nil && abs(h3!.dev) < 1e-6)
        #expect(!f.finished)
        _ = f.advanceBy(ms(1200))
        #expect(f.finished)
        #expect(f.onNoteOn(67).isEmpty)
    }

    @Test func holdCheckerEvaluatesLongNotesAndIgnoresShortNotes() {
        let mixed = Score(steps: [
            step(0, 0, 0.0, [ScoreNote(midi: 60, hand: .right, duration: 0.25)]),
            step(1, 0, 0.25, [ScoreNote(midi: 62, hand: .right, duration: 0.5)]),
            step(2, 1, 1.0, [ScoreNote(midi: 64, hand: .right, duration: 1.0)]),
            step(3, 2, 2.0, [ScoreNote(midi: 65, hand: .right, duration: 0.5)]),
        ], endTime: 2.5)
        let c = HoldChecker(mixed, .right, region: nil, msPerWhole: msPerWhole)
        c.onNoteOn(0, 60, 0)
        #expect(c.onNoteOff(60, 100) == nil)
        #expect(c.holdAccuracy == nil)
        c.onNoteOn(1, 62, 500)
        let early = c.onNoteOff(62, 800)
        #expect(early?.step == 1)
        #expect(early?.midi == 62)
        #expect(abs((early?.heldRatio ?? 0) - 0.30) < 1e-6)
        #expect(c.holdAccuracy == 0)
        c.onNoteOn(2, 64, 2000)
        #expect(c.onNoteOff(64, 3400) == nil)
        #expect(c.holdAccuracy == 50)
        c.onNoteOn(3, 65, 4000)
        c.finish(4400)
        #expect(c.holdAccuracy == 67)
        c.finish(5000)
        #expect(c.holdAccuracy == 67)
    }

    @Test func followModeAndTimingToleranceContracts() {
        #expect(FollowMode.allCases.map(\.zh) == ["等待", "弹性", "按速度"])
        #expect(TimingTolerance.relaxed.toleranceMs == 240)
        #expect(TimingTolerance.relaxed.fullCreditMs == 80)
        #expect(TimingTolerance.standard.toleranceMs == 180)
        #expect(TimingTolerance.standard.fullCreditMs == 60)
        #expect(TimingTolerance.strict.toleranceMs == 110)
        #expect(TimingTolerance.strict.fullCreditMs == 40)
    }

    var tieGrace: Score {
        Score(steps: [
            step(0, 0, 0.0, [ScoreNote(midi: 60, hand: .right, duration: 0.5)]),
            step(1, 0, 0.25, [ScoreNote(midi: 60, hand: .right, tieContinuation: true)]),
            step(2, 0, 0.5, [ScoreNote(midi: 62, hand: .right, duration: 0.125, grace: true), ScoreNote(midi: 64, hand: .right)]),
            step(3, 0, 0.75, [ScoreNote(midi: 65, hand: .right)]),
        ], endTime: 1.0)
    }

    @Test func tiedNoteIsNotMissedAndGraceNoteIsNotWrong() {
        let f = TempoFollower(tieGrace, .both, msPerWhole: msPerWhole, toleranceMs: 100)
        _ = f.advanceTo(0)
        #expect(hitOf(f.onNoteOn(60, 0)) != nil)
        #expect(f.onNoteOn(62, ms(1000 - 60)) == nil)
        #expect(hitOf(f.onNoteOn(64, ms(1000))) != nil)
        #expect(hitOf(f.onNoteOn(65, ms(1500))) != nil)
        let end = f.advanceTo(ms(2200))
        #expect(!end.contains { if case .missed = $0 { true } else { false } })
        #expect(f.misses == 0)
        #expect(f.wrongs == 0)
        #expect(f.hits == 3)
    }

    @Test func restrikingATiedNoteIsWrong() {
        let f = TempoFollower(tieGrace, .both, msPerWhole: msPerWhole, toleranceMs: 100)
        _ = f.onNoteOn(60, 0)
        #expect(isWrong(f.onNoteOn(60, ms(500))))
    }
}

struct QuizTests {
    @Test func sightReadingPoolRespectsClefAndRange() {
        let treble = SightReadingSession.buildPool(SightReadingConfig(clef: .treble, lowMidi: 60, highMidi: 81, accidentals: false))
        #expect(treble.count == 13)
        #expect(treble.allSatisfy { $0.clef == .treble && isWhiteKey($0.note.midi) })
        let withAcc = SightReadingSession.buildPool(SightReadingConfig(clef: .bass, lowMidi: 48, highMidi: 59, accidentals: true))
        #expect(withAcc.count == 17)
        #expect(withAcc.allSatisfy { $0.clef == .bass })
        let grand = SightReadingSession.buildPool(SightReadingConfig(clef: .grand, lowMidi: 55, highMidi: 64))
        #expect(grand.allSatisfy { $0.clef == StaffLayout.autoClef(midi: $0.note.midi) })
    }

    @Test func sightReadingJudgesAndCounts() {
        var now: Int64 = 0
        let s = SightReadingSession(SightReadingConfig(clef: .treble, lowMidi: 60, highMidi: 72), random: SeededRandom(seed: 1)) { now }
        let first = s.current
        let wrongKey = first.note.midi == 60 ? 62 : 60
        #expect(s.onNote(wrongKey) == .wrong(target: first, played: wrongKey))
        now = 1500
        #expect(s.onNote(first.note.midi) == .correct(target: first, reactionMs: 1500))
        #expect(s.correct == 1)
        #expect(s.wrong == 1)
        #expect(s.accuracy == 0.5)
        #expect(s.streak == 1)
        #expect(s.queue.count == SightReadingSession.queueSize)
        for (a, b) in zip(s.queue, s.queue.dropFirst()) { #expect(a.note.midi != b.note.midi) }
    }

    @Test func playSecondNote() {
        let q = IntervalQuiz(IntervalConfig(mode: .playSecond), random: SeededRandom(seed: 3))
        let question = q.question!
        #expect(q.onNote(question.root.midi) == nil)
        let wrong = (40...90).first { $0 != question.root.midi && $0 != question.second.midi }!
        if case .wrong? = q.onNote(wrong) {} else { Issue.record("expected wrong") }
        #expect(q.onNote(question.second.midi) == .correct(question))
        #expect(q.correct == 0)
        #expect(q.wrong == 1)
    }

    @Test func nameShownAcceptsBothKeysOrTheName() {
        let q = IntervalQuiz(IntervalConfig(mode: .nameShown), random: SeededRandom(seed: 5))
        let a = q.question!
        #expect(q.onNote(a.second.midi) == .partial)
        #expect(q.onNote(a.root.midi) == .correct(a))
        let b = q.question!
        #expect(q.answer(b.interval) == .correct(b))
        #expect(q.correct == 2)
        let c = q.question!
        if case .wrong = q.answer(Interval.allCases.first { $0 != c.interval }!) {} else { Issue.record("expected wrong") }
    }

    @Test func earModeIgnoresKeys() {
        let q = IntervalQuiz(IntervalConfig(mode: .ear), random: SeededRandom(seed: 7))
        #expect(q.onNote(60) == nil)
        let x = q.question!
        #expect(q.answer(x.interval) == .correct(x))
    }

    @Test func questionsStayInsideTheConfiguration() {
        let config = IntervalConfig(intervals: [.major3, .perfect5, .octave], directions: [.up, .down])
        let q = IntervalQuiz(config, random: SeededRandom(seed: 11))
        for _ in 0..<300 {
            let x = q.question!
            #expect(config.intervals.contains(x.interval))
            #expect(config.directions.contains(x.direction))
            let sign = x.direction == .up ? 1 : -1
            #expect(x.second.midi == x.root.midi + sign * x.interval.semitones)
            #expect((config.lowMidi...config.highMidi).contains(x.root.midi) && (config.lowMidi...config.highMidi).contains(x.second.midi))
            #expect((-1...1).contains(x.second.accidental))
            q.nextQuestion()
        }
    }

    @Test func keySignatureScalesSpellingAndEngravingSteps() {
        #expect(KeySignature.c.diatonicPitchClasses() == [0, 2, 4, 5, 7, 9, 11])
        #expect(KeySignature.g.diatonicPitchClasses() == [7, 9, 11, 0, 2, 4, 6])
        #expect(KeySignature.f.diatonicPitchClasses() == [5, 7, 9, 10, 0, 2, 4])
        #expect(KeySignature.eb.diatonicPitchClasses() == [3, 5, 7, 8, 10, 0, 2])
        #expect(!KeySignature.g.preferFlat)
        #expect(KeySignature.f.preferFlat)
        #expect(KeySignature.g.spell(66).label(.letter) == "F♯4")
        #expect(KeySignature.f.spell(70).label(.letter) == "B♭4")
        #expect(KeySignature.c.accidentalSteps(.treble) == [])
        #expect(KeySignature.a.accidentalSteps(.treble) == [10, 7, 11])
        #expect(KeySignature.a.accidentalSteps(.bass) == [-4, -7, -3])
        #expect(KeySignature.eb.accidentalSteps(.treble) == [6, 9, 5])
        #expect(KeySignature.eb.accidentalSteps(.bass) == [-8, -5, -9])
    }

    @Test func sightReadingWithKeySignaturesUsesDiatonicNotes() {
        let g = SightReadingSession.buildPool(SightReadingConfig(clef: .treble, lowMidi: 60, highMidi: 71, accidentals: false, keySignature: .g))
        #expect(g.count == 7)
        #expect(Set(g.map { $0.note.midi % 12 }) == KeySignature.g.diatonicPitchClasses())
        #expect(g.contains { $0.note.midi == 66 && $0.note.accidental == 1 })
        let f = SightReadingSession.buildPool(SightReadingConfig(clef: .treble, lowMidi: 60, highMidi: 71, accidentals: true, keySignature: .f))
        #expect(f.count == 12)
        #expect(f.contains { $0.note.midi == 70 && $0.note.accidental == -1 })
    }

    @Test func sightReadingIntervalAndTriadPartialAndSkipFlow() {
        var now: Int64 = 0
        let iPool = SightReadingSession.buildPool(SightReadingConfig(clef: .grand, lowMidi: 48, highMidi: 72, keySignature: .g, mode: .interval))
        #expect(!iPool.isEmpty)
        #expect(iPool.allSatisfy { $0.notes.count == 2 })
        #expect(iPool.allSatisfy { t in
            let diff = t.notes[1].diatonicStep - t.notes[0].diatonicStep
            return (1...5).contains(diff) && t.notes.allSatisfy { StaffLayout.autoClef(midi: $0.midi) == t.clef }
        })
        let s = SightReadingSession(SightReadingConfig(clef: .treble, lowMidi: 60, highMidi: 76, keySignature: .c, mode: .triad), random: SeededRandom(seed: 2)) { now }
        let target = s.current
        #expect(target.notes.count == 3)
        let m = target.notes.map(\.midi)
        guard case let .partial(_, played, remaining) = s.onNote(m[0]) else {
            Issue.record("expected partial")
            return
        }
        #expect(played == [m[0]])
        #expect(remaining == [m[1], m[2]])
        #expect(s.playedInCurrent == [m[0]])
        #expect(s.remainingMidis == [m[1], m[2]])
        if case .partial = s.onNote(m[0]) {} else { Issue.record("duplicate should stay partial") }
        #expect(s.wrong == 0)
        if case .wrong = s.onNote(40) {} else { Issue.record("expected wrong") }
        #expect(s.wrong == 1)
        if case .partial = s.onNote(m[2]) {} else { Issue.record("expected partial") }
        now = 900
        #expect(s.onNote(m[1]) == .correct(target: target, reactionMs: 900))
        #expect(s.correct == 1)
        #expect(s.playedInCurrent.isEmpty)
        let next = s.current.notes.map(\.midi)
        if case .partial = s.onNote(next[0]) {} else { Issue.record("expected partial") }
        s.skip()
        #expect(s.playedInCurrent.isEmpty)
    }

    @Test func narrowRangeFallsBackToSingleNotes() {
        let narrow = SightReadingSession.buildPool(SightReadingConfig(clef: .treble, lowMidi: 60, highMidi: 62, keySignature: .c, mode: .triad))
        #expect(narrow.count == 2)
        #expect(narrow.allSatisfy { $0.notes.count == 1 })
    }
}
