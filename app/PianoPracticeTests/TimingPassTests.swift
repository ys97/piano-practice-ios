import Foundation
import Testing
@testable import PianoPractice

/// Collects `onNoteOn` / `onNoteOff` results whether they are one event or an array.
private func followEvents(_ value: Any) -> [FollowEvent] {
    if let many = value as? [FollowEvent] { return many }
    if let one = value as? FollowEvent { return [one] }
    return []
}

private func elasticEvents(_ value: Any) -> [TempoEvent] {
    if let many = value as? [TempoEvent] { return many }
    if let one = value as? TempoEvent { return [one] }
    return []
}

private func isApart(_ events: [FollowEvent]) -> Bool {
    events.contains { if case .apart = $0 { true } else { false } }
}

private func isShort(_ events: [FollowEvent]) -> Bool {
    events.contains { if case .short = $0 { true } else { false } }
}

/// In 等待, an apart chord counts one mistake and the cursor stays until a fresh simultaneous press.
/// A hold released early (短了) still counts a mistake and moves on.
struct TimingPassWaitTests {
    let msPerWhole = 2000.0
    let tol = 180.0

    private func chord() -> Score {
        Score(steps: [
            step(0, 0, 0.0, [
                ScoreNote(midi: 60, hand: .right, duration: 0.25),
                ScoreNote(midi: 64, hand: .right, duration: 0.25),
            ]),
            step(1, 0, 0.25, [ScoreNote(midi: 67, hand: .right, duration: 0.25)]),
        ], endTime: 0.5)
    }

    private func dotted() -> Score {
        Score(steps: [
            step(0, 0, 0.0, [ScoreNote(midi: 60, hand: .right, duration: 0.75)]),
            step(1, 0, 0.75, [ScoreNote(midi: 62, hand: .right, duration: 0.25)]),
        ], endTime: 1.0)
    }

    private func dottedOverTeacher() -> Score {
        Score(steps: [
            step(0, 0, 0.0, [
                ScoreNote(midi: 60, hand: .right, duration: 0.75),
                ScoreNote(midi: 48, hand: .teacher, duration: 0.25),
            ]),
            step(1, 0, 0.25, [ScoreNote(midi: 50, hand: .teacher, duration: 0.25)]),
            step(2, 0, 0.5, [ScoreNote(midi: 52, hand: .teacher, duration: 0.25)]),
            step(3, 0, 0.75, [ScoreNote(midi: 62, hand: .right, duration: 0.25)]),
        ], endTime: 1.0)
    }

    private func hold(_ score: Score, hands: HandSelection = .right, loop: Measures? = nil) -> WaitFollower {
        WaitFollower(score, hands, loop: loop, toleranceMs: tol, holdFullBeats: true, msPerWhole: msPerWhole)
    }

    @Test func chordThreeHundredMsApartAllDownCountsApartAndStays() {
        let f = hold(chord())
        _ = f.onNoteOn(60, at: 0)
        let done = followEvents(f.onNoteOn(64, at: 300))
        #expect(isApart(done))
        #expect(!done.contains(.holding(step: 0)))
        #expect(!f.holding)
        #expect(f.position == 0)
        #expect(f.mistakes.filter { if case .apart = $0 { true } else { false } }.count == 1)
        #expect(f.tick(at: 800).isEmpty)
        #expect(f.position == 0)
        #expect(f.correctSteps == 0)
    }

    @Test func chordThreeHundredMsApartWithTheFirstKeyAlreadyUpStays() {
        let f = hold(chord())
        _ = f.onNoteOn(60, at: 0)
        _ = f.onNoteOff(60, at: 20)
        let done = followEvents(f.onNoteOn(64, at: 300))
        #expect(isApart(done))
        #expect(!done.contains(.advanced(from: 0, to: 1, wrapped: false)))
        #expect(!done.contains(.holding(step: 0)))
        #expect(!f.holding)
        #expect(f.position == 0)
        #expect(f.mistakes.filter { if case .apart = $0 { true } else { false } }.count == 1)
    }

    @Test func threeBeatNoteReleasedAfterOneBeatIsShortAndTheNextKeyCounts() {
        let f = hold(dotted())
        #expect(followEvents(f.onNoteOn(60, at: 0)) == [.holding(step: 0)])
        // One beat of three: 500 ms. Need is max(span/2, span - tolerance) = 1320 ms.
        let released = followEvents(f.onNoteOff(60, at: 500))
        #expect(isShort(released))
        #expect(released.contains(.advanced(from: 0, to: 1, wrapped: false)))
        #expect(f.position == 1)
        #expect(!f.holding)
        #expect(followEvents(f.onNoteOn(62, at: 520)).contains(.holding(step: 1)))
        #expect(f.position == 1)
        #expect(f.mistakes.filter { if case .short = $0 { true } else { false } }.count == 1)
    }

    @Test func shortReleaseInAPieceWithTeacherOnlyStepsGoesToTheNextStudentStep() {
        let f = hold(dottedOverTeacher())
        _ = f.onNoteOn(60, at: 0)
        _ = f.tick(at: 500)
        let released = followEvents(f.onNoteOff(60, at: 500))
        #expect(isShort(released))
        #expect(released.contains(.advanced(from: 0, to: 3, wrapped: false)))
        #expect(f.position == 3)
        #expect(followEvents(f.onNoteOn(62, at: 520)).contains(.holding(step: 3)))
    }

    @Test func nextKeyAtOneBeatOfThreeIsShortAndStartsTheNextHold() {
        let f = hold(dotted())
        _ = f.onNoteOn(60, at: 0)
        let events = followEvents(f.onNoteOn(62, at: 500))
        #expect(isShort(events))
        #expect(events.contains(.advanced(from: 0, to: 1, wrapped: false)))
        #expect(events.contains(.holding(step: 1)))
        #expect(f.position == 1)
        #expect(f.holding)
        #expect(f.mistakes.filter { if case .wrong = $0 { true } else { false } }.isEmpty)
        #expect(f.tick(at: 500 + 499).isEmpty)
        #expect(f.tick(at: 500 + 500).contains(.finished(from: 1)))
        #expect(f.finished)
    }

    @Test func apartThenReleasedEarlyCountsOneMistakeAndStays() {
        let f = hold(chord())
        _ = f.onNoteOn(60, at: 0)
        let done = followEvents(f.onNoteOn(64, at: 300))
        #expect(isApart(done))
        #expect(!f.holding)
        let released = followEvents(f.onNoteOff(60, at: 320))
        #expect(isShort(released) == false, "releasing after an apart press is not a hold short")
        #expect(!released.contains(.advanced(from: 0, to: 1, wrapped: false)))
        #expect(f.position == 0)
        #expect(!f.holding)
        #expect(f.mistakes.count == 1)
        #expect(f.mistakes.contains { if case .apart = $0 { true } else { false } })
    }

    @Test func twoKeyChordBothReleasedEarlyAtDifferentTimesCountsOneMistake() {
        let f = hold(chord())
        _ = f.onNoteOn(60, at: 0)
        _ = f.onNoteOn(64, at: 20)
        #expect(f.holding)
        let first = followEvents(f.onNoteOff(60, at: 40))
        #expect(isShort(first))
        #expect(f.position == 1)
        let second = followEvents(f.onNoteOff(64, at: 80))
        #expect(!isShort(second))
        #expect(f.mistakes.filter { if case .short = $0 { true } else { false } }.count == 1)
        #expect(f.mistakes.count == 1)
    }

    @Test func missedChordKeyStruckRightAwayIsNotSwallowed() {
        // do alone, let go, then mi: apart. Pressing do again must count on this step.
        let score = Score(steps: [
            step(0, 0, 0.0, [
                ScoreNote(midi: 60, hand: .right, duration: 0.25),
                ScoreNote(midi: 64, hand: .right, duration: 0.25),
            ]),
            step(1, 0, 0.25, [ScoreNote(midi: 67, hand: .right, duration: 0.25)]),
        ], endTime: 0.5)
        let f = hold(score)
        _ = f.onNoteOn(60, at: 0)
        _ = f.onNoteOff(60, at: 10)
        #expect(isApart(followEvents(f.onNoteOn(64, at: 100))))
        #expect(f.position == 0)
        let again = followEvents(f.onNoteOn(60, at: 120))
        #expect(again != [.ignored])
        #expect(again.contains(.holding(step: 0)) || again.contains(.partial(step: 0, remaining: [64])))
        #expect(f.mistakes.filter { if case .wrong = $0 { true } else { false } }.isEmpty)
        if !f.holding {
            #expect(followEvents(f.onNoteOn(64, at: 130)).contains(.holding(step: 0)))
        }
        #expect(f.holding)
        #expect(f.position == 0)
    }

    @Test func missedChordKeyStruckRightAwayCountsEvenWhenTheNextStepHasTheSameKeys() {
        let score = Score(steps: [
            step(0, 0, 0.0, [
                ScoreNote(midi: 60, hand: .right, duration: 0.25),
                ScoreNote(midi: 64, hand: .right, duration: 0.25),
            ]),
            step(1, 0, 0.25, [
                ScoreNote(midi: 60, hand: .right, duration: 0.25),
                ScoreNote(midi: 64, hand: .right, duration: 0.25),
            ]),
        ], endTime: 0.5)
        let f = hold(score)
        _ = f.onNoteOn(60, at: 0)
        _ = f.onNoteOff(60, at: 10)
        #expect(isApart(followEvents(f.onNoteOn(64, at: 100))))
        #expect(f.position == 0)
        let again = followEvents(f.onNoteOn(60, at: 120))
        #expect(again != [.ignored])
        #expect(f.position == 0)
        #expect(!f.holding || f.remaining.isEmpty)
    }

    @Test func shortLastStepOfAPieceFinishesByReleaseAndByEarlyKey() {
        let score = Score(steps: [
            step(0, 0, 0.0, [ScoreNote(midi: 60, hand: .right, duration: 0.75)]),
        ], endTime: 0.75)
        let byRelease = hold(score)
        _ = byRelease.onNoteOn(60, at: 0)
        let released = followEvents(byRelease.onNoteOff(60, at: 200))
        #expect(isShort(released))
        #expect(released.contains(.finished(from: 0)))
        #expect(byRelease.finished)

        let two = Score(steps: [
            step(0, 0, 0.0, [ScoreNote(midi: 60, hand: .right, duration: 0.25)]),
            step(1, 0, 0.25, [ScoreNote(midi: 62, hand: .right, duration: 0.75)]),
        ], endTime: 1.0)
        let byKey = hold(two)
        _ = byKey.onNoteOn(60, at: 0)
        _ = byKey.tick(at: 500)
        _ = byKey.onNoteOn(62, at: 500)
        // Last step gate is its own 0.75; early window opens at 750. 200 ms is early.
        // There is no next student key; releasing early finishes.
        let early = followEvents(byKey.onNoteOff(62, at: 700))
        #expect(isShort(early))
        #expect(early.contains(.finished(from: 1)))
        #expect(byKey.finished)
    }

    @Test func apartLastStepOfAPieceStaysUntilAFreshPress() {
        let score = Score(steps: [
            step(0, 0, 0.0, [
                ScoreNote(midi: 60, hand: .right, duration: 0.25),
                ScoreNote(midi: 64, hand: .right, duration: 0.25),
            ]),
        ], endTime: 0.25)
        let down = hold(score)
        _ = down.onNoteOn(60, at: 0)
        let held = followEvents(down.onNoteOn(64, at: 300))
        #expect(isApart(held))
        #expect(!held.contains(.holding(step: 0)))
        #expect(!down.finished)
        #expect(down.tick(at: 800).isEmpty)
        _ = down.onNoteOff(60, at: 810)
        _ = down.onNoteOff(64, at: 810)
        _ = down.onNoteOn(60, at: 820)
        #expect(followEvents(down.onNoteOn(64, at: 830)).contains(.holding(step: 0)))
        #expect(down.tick(at: 830 + 500).contains(.finished(from: 0)))

        let up = hold(score)
        _ = up.onNoteOn(60, at: 0)
        _ = up.onNoteOff(60, at: 10)
        let gone = followEvents(up.onNoteOn(64, at: 300))
        #expect(isApart(gone))
        #expect(!gone.contains(.finished(from: 0)))
        #expect(!up.finished)
        #expect(up.position == 0)
    }

    @Test func shortAndApartLastStepOfALoopWrapByReleaseAndByEarlyKey() {
        let score = Score(steps: [
            step(0, 0, 0.0, [ScoreNote(midi: 60, hand: .right, duration: 0.25)]),
            step(1, 0, 0.25, [
                ScoreNote(midi: 62, hand: .right, duration: 0.25),
                ScoreNote(midi: 65, hand: .right, duration: 0.25),
            ]),
        ], endTime: 0.5)
        let looped = hold(score, loop: 0...0)
        _ = looped.onNoteOn(60, at: 0)
        _ = looped.tick(at: 500)
        _ = looped.onNoteOn(62, at: 500)
        _ = looped.onNoteOn(65, at: 520)
        #expect(looped.holding)
        let released = followEvents(looped.onNoteOff(62, at: 540))
        #expect(isShort(released))
        #expect(released.contains(.advanced(from: 1, to: 0, wrapped: true)))
        #expect(looped.position == 0)

        let early = hold(score, loop: 0...0)
        _ = early.onNoteOn(60, at: 0)
        _ = early.tick(at: 500)
        _ = early.onNoteOn(62, at: 500)
        _ = early.onNoteOn(65, at: 520)
        // Last step gate runs to 0.5; 80 ms later is before the early window.
        let wrap = followEvents(early.onNoteOn(60, at: 600))
        #expect(isShort(wrap))
        #expect(wrap.contains(.advanced(from: 1, to: 0, wrapped: true)))
        #expect(early.position == 0)
        #expect(wrap.contains(.holding(step: 0)), "the wrap key starts the new pass")

        let apart = hold(score, loop: 0...0)
        _ = apart.onNoteOn(60, at: 0)
        _ = apart.tick(at: 500)
        _ = apart.onNoteOn(62, at: 500)
        _ = apart.onNoteOff(62, at: 510)
        let stayed = followEvents(apart.onNoteOn(65, at: 800))
        #expect(isApart(stayed))
        #expect(!stayed.contains(.advanced(from: 1, to: 0, wrapped: true)))
        #expect(apart.position == 1)
        _ = apart.onNoteOff(65, at: 810)
        _ = apart.onNoteOn(62, at: 820)
        let retry = followEvents(apart.onNoteOn(65, at: 830))
        #expect(retry.contains(.holding(step: 1)))
        #expect(apart.tick(at: 830 + 500).contains(.advanced(from: 1, to: 0, wrapped: true)))
        #expect(apart.position == 0)
    }

    @Test func holdOffApartStaysAndAFreshPressAdvances() {
        let f = WaitFollower(chord(), .right, toleranceMs: tol, holdFullBeats: false, msPerWhole: msPerWhole)
        _ = f.onNoteOn(60, at: 0)
        let done = followEvents(f.onNoteOn(64, at: 300))
        #expect(isApart(done))
        #expect(!done.contains(.advanced(from: 0, to: 1, wrapped: false)))
        #expect(!f.holding)
        #expect(f.position == 0)
        _ = f.onNoteOff(60, at: 310)
        _ = f.onNoteOff(64, at: 310)
        _ = f.onNoteOn(60, at: 320)
        #expect(followEvents(f.onNoteOn(64, at: 330)).contains(.advanced(from: 0, to: 1, wrapped: false)))
        #expect(f.position == 1)
        #expect(!f.holding)
    }

    @Test func skipDoesNotCountAsACorrectStep() {
        let f = hold(Score(steps: [
            step(0, 0, 0.0, [ScoreNote(midi: 60, hand: .right, duration: 0.25)]),
            step(1, 0, 0.25, [ScoreNote(midi: 62, hand: .right, duration: 0.25)]),
            step(2, 0, 0.5, [ScoreNote(midi: 64, hand: .right, duration: 0.25)]),
        ], endTime: 0.75))
        _ = f.onNoteOn(60, at: 0)
        _ = f.tick(at: 500)
        #expect(f.position == 1)
        _ = f.skip()
        #expect(f.position == 2)
        _ = f.onNoteOn(64, at: 600)
        _ = f.tick(at: 1100)
        #expect(f.finished)
        #expect(f.correctSteps == 2)
    }

    @Test func missedChordKeyAfterAnApartLoopStepIsNotSwallowed() {
        let score = Score(steps: [
            step(0, 0, 0.0, [ScoreNote(midi: 60, hand: .right, duration: 0.25)]),
            step(1, 0, 0.25, [
                ScoreNote(midi: 62, hand: .right, duration: 0.25),
                ScoreNote(midi: 65, hand: .right, duration: 0.25),
            ]),
        ], endTime: 0.5)
        let f = hold(score, loop: 0...0)
        _ = f.onNoteOn(60, at: 0)
        _ = f.tick(at: 500)
        _ = f.onNoteOn(62, at: 500)
        _ = f.onNoteOff(62, at: 510)
        #expect(isApart(followEvents(f.onNoteOn(65, at: 800))))
        #expect(f.position == 1)
        let again = followEvents(f.onNoteOn(62, at: 820))
        #expect(again != [.ignored])
        #expect(f.position == 1)
        #expect(f.remaining == [65] || f.holding)
    }

    @Test func skipAfterAnApartPressMovesOnAndDoesNotIgnoreTheOldKey() {
        let score = Score(steps: [
            step(0, 0, 0.0, [
                ScoreNote(midi: 60, hand: .right, duration: 0.25),
                ScoreNote(midi: 64, hand: .right, duration: 0.25),
            ]),
            step(1, 0, 0.25, [ScoreNote(midi: 67, hand: .right, duration: 0.25)]),
            step(2, 0, 0.5, [ScoreNote(midi: 69, hand: .right, duration: 0.25)]),
        ], endTime: 0.75)
        let f = hold(score)
        _ = f.onNoteOn(60, at: 0)
        _ = f.onNoteOff(60, at: 10)
        #expect(isApart(followEvents(f.onNoteOn(64, at: 100))))
        #expect(f.position == 0)
        _ = f.skip()
        #expect(f.position == 1)
        _ = f.skip()
        #expect(f.position == 2)
        #expect(followEvents(f.onNoteOn(60, at: 120)) == [.wrong(step: 2, midi: 60)])
    }

    @Test func wrongPitchStillWaits() {
        let f = hold(chord())
        #expect(followEvents(f.onNoteOn(61, at: 0)) == [.wrong(step: 0, midi: 61)])
        #expect(f.position == 0)
        #expect(!f.holding)
        _ = f.onNoteOn(60, at: 10)
        #expect(f.position == 0)
        #expect(followEvents(f.onNoteOn(64, at: 20)).contains(.holding(step: 0)))
    }

    @Test func randomPlayContainingEveryStepsRightKeysAlwaysReachesTheEnd() {
        let score = Score(steps: [
            step(0, 0, 0.0, [
                ScoreNote(midi: 60, hand: .right, duration: 0.25),
                ScoreNote(midi: 64, hand: .right, duration: 0.25),
            ]),
            step(1, 0, 0.25, [ScoreNote(midi: 62, hand: .right, duration: 0.5)]),
            step(2, 0, 0.75, [
                ScoreNote(midi: 65, hand: .right, duration: 0.25),
                ScoreNote(midi: 69, hand: .right, duration: 0.25),
            ]),
            step(3, 1, 1.0, [ScoreNote(midi: 67, hand: .right, duration: 0.25)]),
        ], endTime: 1.25)
        var rng = SeededRNG(seed: 22)
        for trial in 0..<40 {
            let f = hold(score)
            var t = 0.0
            var guardCount = 0
            while !f.finished {
                guardCount += 1
                #expect(guardCount < 200, "trial \(trial) stuck at \(f.position)")
                if guardCount >= 200 { break }
                if f.holding {
                    let roll = rng.next() % 3
                    if roll == 0 {
                        t += 20
                        let key = score.expected(score.steps[f.position], .right).sorted().first!
                        let before = f.position
                        let events = followEvents(f.onNoteOff(key, at: t))
                        if isShort(events) {
                            #expect(f.finished || f.position != before, "短了 still moves the cursor on")
                        }
                    } else if roll == 1, let next = f.nextStudentStep() {
                        t += 30
                        let key = score.expected(score.steps[next], .right).sorted().first!
                        let before = f.position
                        let events = followEvents(f.onNoteOn(key, at: t))
                        if isShort(events) {
                            #expect(f.position != before)
                        }
                    } else {
                        t += 2000
                        _ = f.tick(at: t)
                    }
                    continue
                }
                let want = Array(f.remaining.isEmpty ? score.expected(score.steps[f.position], .right) : f.remaining)
                guard let midi = want.shuffled(using: &rng).first else { break }
                t += Double((rng.next() % 400) + 1)
                let before = f.position
                let events = followEvents(f.onNoteOn(midi, at: t))
                if isApart(events) {
                    #expect(f.position == before && !f.holding,
                            "trial \(trial) apart must leave the cursor on \(before)")
                    t += 5
                    for key in score.expected(score.steps[f.position], .right) {
                        _ = f.onNoteOff(key, at: t)
                    }
                    t += 10
                    let keys = score.expected(score.steps[f.position], .right).sorted()
                    for (i, key) in keys.enumerated() {
                        _ = f.onNoteOn(key, at: t + Double(i) * 10)
                    }
                } else if isShort(events) {
                    #expect(f.finished || f.position != before || f.holding,
                            "trial \(trial) 短了 left the cursor on \(before)")
                }
                if rng.next() % 2 == 0 {
                    t += 5
                    _ = f.onNoteOff(midi, at: t)
                }
            }
            #expect(f.finished, "trial \(trial)")
        }
    }
}

struct TimingPassElasticTests {
    let chord = Score(steps: [
        step(0, 0, 0.0, [
            ScoreNote(midi: 60, hand: .right, duration: 0.5),
            ScoreNote(midi: 64, hand: .right, duration: 0.5),
        ]),
        step(1, 0, 0.5, [ScoreNote(midi: 67, hand: .right, duration: 0.5)]),
    ], endTime: 1.0)

    @Test func elasticStallPressReleasePressTheOtherCountsOneApartPassesAndCountsBothHits() {
        let f = ElasticFollower(chord, .right, msPerWhole: 2000, toleranceMs: 100)
        _ = f.advanceBy(0.2)
        #expect(f.stalled)
        _ = f.onNoteOn(60, at: 0)
        #expect(f.hits == 1)
        f.onNoteOff(60)
        let second = elasticEvents(f.onNoteOn(64, at: 400))
        #expect(second.contains(.apart(step: 0)) || second.contains { if case .apart = $0 { true } else { false } })
        #expect(!f.stalled, "once every key has been struck the stall ends")
        #expect(f.hits == 2, "both keys count as hits")
        #expect(f.wrongs == 1)
        let stalledAt = f.virtualElapsed
        let moved = f.advanceBy(0.1)
        #expect(!moved.isEmpty || f.virtualElapsed > stalledAt, "the clock runs again")
        #expect(!f.stalled)
    }

    @Test func elasticOnTimeChordIsNotJudgedForTogetherness() {
        let f = ElasticFollower(chord, .right, msPerWhole: 2000, toleranceMs: 100)
        _ = f.advanceBy(0)
        _ = f.onNoteOn(60, at: 0)
        f.onNoteOff(60)
        _ = f.onNoteOn(64, at: 20)
        #expect(!f.stalled)
        #expect(f.hits == 2)
        #expect(f.wrongs == 0)
    }
}

/// Tiny deterministic RNG so the random-play test is repeatable.
private struct SeededRNG: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed == 0 ? 0x9E3779B97F4A7C15 : seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}
