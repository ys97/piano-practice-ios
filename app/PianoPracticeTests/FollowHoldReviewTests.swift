import Foundation
import Testing
@testable import PianoPractice

/// Collects `onNoteOn` / `onNoteOff` results whether they are one event or an array.
private func followEvents(_ value: Any) -> [FollowEvent] {
    if let many = value as? [FollowEvent] { return many }
    if let one = value as? FollowEvent { return [one] }
    return []
}

/// Review cases for wait-mode holds, the together rule, elastic stalls, and recording cuts.
struct FollowHoldReviewTests {
    let msPerWhole = 2000.0
    let tol = 180.0

    private func hold(_ score: Score, hands: HandSelection = .right, loop: Measures? = nil) -> WaitFollower {
        WaitFollower(score, hands, loop: loop, toleranceMs: tol, holdFullBeats: true, msPerWhole: msPerWhole)
    }

    /// Student dotted half, teacher quarters under it: walking must not move `position`.
    private var dottedHalfOverTeacher: Score {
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

    private var quarters: Score {
        Score(steps: [
            step(0, 0, 0.0, [ScoreNote(midi: 60, hand: .right, duration: 0.25)]),
            step(1, 0, 0.25, [ScoreNote(midi: 62, hand: .right, duration: 0.25)]),
            step(2, 0, 0.5, [ScoreNote(midi: 64, hand: .right, duration: 0.25)]),
        ], endTime: 0.75)
    }

    // MARK: 1–2. position stays on the struck step; a full hold advances from that step

    @Test func shortReleaseKeepsPositionOnTheStruckStepWhenTeacherQuartersWereWalked() {
        let f = hold(dottedHalfOverTeacher)
        #expect(followEvents(f.onNoteOn(60, at: 0)) == [.holding(step: 0)])
        // 1.2 beats: 600 ms. Tick so teacher-only steps would be walked.
        _ = f.tick(at: 600)
        #expect(f.position == 0, "walking is display-only; position stays on the struck step")
        #expect(followEvents(f.onNoteOff(60, at: 600)).contains(.short(step: 0, midi: 60)))
        #expect(f.position == 3)
        #expect(!f.holding)
        #expect(followEvents(f.onNoteOn(62, at: 700)).contains(.holding(step: 3)))
        #expect(f.mistakes.filter { if case .wrong = $0 { true } else { false } }.isEmpty)
    }

    @Test func earlyNextKeyWhileARestIsWalkedIsShortOnTheStruckStep() {
        let score = Score(steps: [
            step(0, 0, 0.0, [ScoreNote(midi: 60, hand: .right, duration: 0.25)]),
            step(1, 0, 0.25, []),
            step(2, 0, 0.75, [ScoreNote(midi: 62, hand: .right, duration: 0.25)]),
        ], endTime: 1.0)
        let f = hold(score)
        _ = f.onNoteOn(60, at: 0)
        _ = f.tick(at: 500)
        #expect(f.position == 0)
        let early = followEvents(f.onNoteOn(62, at: 500))
        #expect(early.contains(.short(step: 0, midi: 62)))
        #expect(early.contains(.advanced(from: 0, to: 2, wrapped: false)))
        #expect(f.position == 2)
    }

    @Test func fullHoldAdvancesFromTheStruckStepNotTheWalkedOne() {
        let f = hold(dottedHalfOverTeacher)
        _ = f.onNoteOn(60, at: 0)
        let walked = f.tick(at: 600)
        #expect(walked.contains(.walked(step: 1)))
        #expect(f.position == 0)
        let done = f.tick(at: 1500)
        #expect(done.contains(.advanced(from: 0, to: 3, wrapped: false)))
        #expect(!done.contains(.advanced(from: 2, to: 3, wrapped: false)))
        #expect(f.expected(0) == [60])
    }

    // MARK: 3. legato returns every event, including .advanced

    @Test func legatoEarlyWindowReportsAdvancedThenHolding() {
        let f = hold(quarters)
        _ = f.onNoteOn(60, at: 0)
        let events = followEvents(f.onNoteOn(62, at: 350))
        #expect(events == [.advanced(from: 0, to: 1, wrapped: false), .holding(step: 1)])
        #expect(f.position == 1)
    }

    @Test func legatoOverALoopEndReportsTheWrap() {
        let f = hold(quarters, loop: 0...0)
        _ = f.onNoteOn(60, at: 0)
        _ = f.tick(at: 500)
        _ = f.onNoteOn(62, at: 500)
        _ = f.tick(at: 1000)
        _ = f.onNoteOn(64, at: 1000)
        // Last step gate is 500 ms; early window with half rule opens at 250.
        let events = followEvents(f.onNoteOn(60, at: 1000 + 350))
        #expect(events.contains(.advanced(from: 2, to: 0, wrapped: true)))
        #expect(f.position == 0)
    }

    // MARK: 4. early window uses the half rule

    @Test func earlyWindowOpensAtHalfTheGateWhenToleranceWouldOpenSooner() {
        // Eighths at ♩=120: gate 250 ms, tolerance 180, half-gate 125. Window opens at 125, not 70.
        let score = Score(steps: [
            step(0, 0, 0.0, [ScoreNote(midi: 60, hand: .right, duration: 0.125)]),
            step(1, 0, 0.125, [ScoreNote(midi: 62, hand: .right, duration: 0.125)]),
        ], endTime: 0.25)
        let f = WaitFollower(score, .right, toleranceMs: 180, holdFullBeats: true, msPerWhole: 2000)
        _ = f.onNoteOn(60, at: 0)
        let early = followEvents(f.onNoteOn(62, at: 70))
        #expect(early.contains(.short(step: 0, midi: 62)))
        #expect(early.contains(.holding(step: 1)))
        #expect(f.position == 1)
        let clean = WaitFollower(score, .right, toleranceMs: 180, holdFullBeats: true, msPerWhole: 2000)
        _ = clean.onNoteOn(60, at: 0)
        let ok = followEvents(clean.onNoteOn(62, at: 125))
        #expect(ok.contains(.holding(step: 1)))
        #expect(clean.position == 1)
    }

    // MARK: 5. graces of the next step during a hold

    @Test func graceOfTheNextStepDuringAHoldIsIgnored() {
        let score = Score(steps: [
            step(0, 0, 0.0, [ScoreNote(midi: 60, hand: .right, duration: 0.5)]),
            step(1, 0, 0.5, [
                ScoreNote(midi: 62, hand: .right, duration: 0.125, grace: true),
                ScoreNote(midi: 64, hand: .right, duration: 0.25),
            ]),
        ], endTime: 0.75)
        let f = hold(score)
        _ = f.onNoteOn(60, at: 0)
        #expect(followEvents(f.onNoteOn(62, at: 200)) == [.ignored])
        #expect(f.mistakes.isEmpty)
        #expect(f.holding)
        #expect(f.position == 0)
    }

    // MARK: 6. spanning notes

    @Test func releasingASpanningNoteAfterThePassFinishesIsNotShort() {
        let score = Score(steps: [
            step(0, 0, 0.0, [
                ScoreNote(midi: 48, hand: .left, duration: 0.5),
                ScoreNote(midi: 60, hand: .right, duration: 0.25),
            ]),
            step(1, 0, 0.25, [ScoreNote(midi: 62, hand: .right, duration: 0.25)]),
        ], endTime: 0.5)
        let f = hold(score, hands: .both)
        _ = f.onNoteOn(48, at: 0)
        _ = f.onNoteOn(60, at: 0)
        _ = f.tick(at: 500)
        _ = f.onNoteOn(62, at: 500)
        _ = f.tick(at: 1000)
        #expect(f.finished)
        #expect(followEvents(f.onNoteOff(48, at: 1000)) == [.ignored])
        #expect(f.mistakes.isEmpty)
    }

    @Test func wrapAndSkipClearSpanningNotes() {
        let score = Score(steps: [
            step(0, 0, 0.0, [
                ScoreNote(midi: 48, hand: .left, duration: 0.5),
                ScoreNote(midi: 60, hand: .right, duration: 0.25),
            ]),
            step(1, 0, 0.25, [ScoreNote(midi: 62, hand: .right, duration: 0.25)]),
        ], endTime: 0.5)
        let looped = hold(score, hands: .both, loop: 0...0)
        _ = looped.onNoteOn(48, at: 0)
        _ = looped.onNoteOn(60, at: 0)
        _ = looped.tick(at: 500)
        _ = looped.onNoteOn(62, at: 500)
        #expect(looped.tick(at: 1000).contains(.advanced(from: 1, to: 0, wrapped: true)))
        #expect(followEvents(looped.onNoteOff(48, at: 1000)) == [.ignored])

        let skipped = hold(score, hands: .both)
        _ = skipped.onNoteOn(48, at: 0)
        _ = skipped.onNoteOn(60, at: 0)
        _ = skipped.skip()
        #expect(followEvents(skipped.onNoteOff(48, at: 100)) == [.ignored])
    }

    @Test func shortFailureDropsSpanningNotesOfThatStepSoTheOtherHandIsNotASecondShort() {
        let score = Score(steps: [
            step(0, 0, 0.0, [
                ScoreNote(midi: 48, hand: .left, duration: 1.0),
                ScoreNote(midi: 60, hand: .right, duration: 0.25),
            ]),
            step(1, 0, 0.25, [ScoreNote(midi: 62, hand: .right, duration: 0.25)]),
        ], endTime: 1.0)
        let f = hold(score, hands: .both)
        _ = f.onNoteOn(48, at: 0)
        _ = f.onNoteOn(60, at: 0)
        #expect(followEvents(f.onNoteOff(60, at: 50)).contains(.short(step: 0, midi: 60)))
        #expect(f.position == 1)
        #expect(followEvents(f.onNoteOff(48, at: 60)) == [.ignored])
        #expect(f.mistakes.count == 1)
    }

    @Test func twoNotesOnTheSameKeyHoldForTheLongerOne() {
        let score = Score(steps: [
            step(0, 0, 0.0, [
                ScoreNote(midi: 65, hand: .right, duration: 0.75),
                ScoreNote(midi: 65, hand: .right, duration: 0.375),
            ]),
            step(1, 0, 0.25, [ScoreNote(midi: 60, hand: .left, duration: 0.25)]),
            step(2, 0, 0.5, [ScoreNote(midi: 69, hand: .right, duration: 0.125)]),
            step(3, 0, 0.75, [ScoreNote(midi: 67, hand: .right, duration: 0.25)]),
        ], endTime: 1.0)
        let f = hold(score, hands: .both)
        _ = f.onNoteOn(65, at: 0)
        _ = f.tick(at: 500)
        _ = f.onNoteOn(60, at: 500)
        _ = f.tick(at: 1000)
        #expect(f.position == 2)
        _ = f.onNoteOn(69, at: 1000)
        #expect(followEvents(f.onNoteOff(65, at: 1100)).contains(.spanShort(step: 0, midi: 65)))
        let again = hold(score, hands: .both)
        _ = again.onNoteOn(65, at: 0)
        _ = again.tick(at: 500)
        _ = again.onNoteOn(60, at: 500)
        _ = again.tick(at: 1000)
        _ = again.onNoteOn(69, at: 1000)
        _ = again.tick(at: 1500)
        #expect(followEvents(again.onNoteOff(65, at: 1500)) == [.ignored])
        #expect(again.mistakes.isEmpty)
    }

    @Test func releasingASpanningKeyToStrikeItAgainIsNotShort() {
        let score = Score(steps: [
            step(0, 0, 0.0, [ScoreNote(midi: 65, hand: .right, duration: 0.75)]),
            step(1, 0, 0.25, [ScoreNote(midi: 67, hand: .right, duration: 0.25)]),
            step(2, 0, 0.5, [ScoreNote(midi: 65, hand: .right, duration: 0.25)]),
        ], endTime: 0.75)
        let f = hold(score)
        _ = f.onNoteOn(65, at: 0)
        _ = f.tick(at: 500)
        _ = f.onNoteOn(67, at: 500)
        _ = f.tick(at: 1000)
        #expect(f.position == 2)
        #expect(followEvents(f.onNoteOff(65, at: 1000)) == [.ignored])
        #expect(followEvents(f.onNoteOn(65, at: 1010)).contains(.holding(step: 2)))
        #expect(f.mistakes.isEmpty)
    }

    @Test func releasingASpanningKeyInTheEarlyWindowToStrikeItAgainIsNotShort() {
        let score = Score(steps: [
            step(0, 0, 0.0, [ScoreNote(midi: 65, hand: .right, duration: 0.75)]),
            step(1, 0, 0.25, [ScoreNote(midi: 67, hand: .right, duration: 0.25)]),
            step(2, 0, 0.5, [ScoreNote(midi: 65, hand: .right, duration: 0.25)]),
        ], endTime: 0.75)
        let f = hold(score)
        _ = f.onNoteOn(65, at: 0)
        _ = f.tick(at: 500)
        _ = f.onNoteOn(67, at: 500)
        // Gate of step 1 is 500 ms; early window opens at 320.
        #expect(followEvents(f.onNoteOff(65, at: 500 + 350)) == [.ignored])
        let events = followEvents(f.onNoteOn(65, at: 500 + 350))
        #expect(events.contains(.holding(step: 2)))
        #expect(f.mistakes.isEmpty)
    }

    @Test func earlyReleaseOfASpanningNoteDoesNotEndTheCurrentHold() {
        let score = Score(steps: [
            step(0, 0, 0.0, [
                ScoreNote(midi: 48, hand: .left, duration: 1.0),
                ScoreNote(midi: 60, hand: .right, duration: 0.25),
            ]),
            step(1, 0, 0.25, [ScoreNote(midi: 62, hand: .right, duration: 0.25)]),
            step(2, 0, 0.5, [ScoreNote(midi: 64, hand: .right, duration: 0.25)]),
        ], endTime: 1.0)
        let f = hold(score, hands: .both)
        _ = f.onNoteOn(48, at: 0)
        _ = f.onNoteOn(60, at: 0)
        _ = f.tick(at: 500)
        #expect(f.position == 1)
        _ = f.onNoteOn(62, at: 500)
        #expect(f.holding)
        let released = followEvents(f.onNoteOff(48, at: 600))
        #expect(!released.contains(.short(step: 1, midi: 48)))
        #expect(released.contains(.spanShort(step: 0, midi: 48)))
        #expect(f.holding, "the current hold continues")
        #expect(f.position == 1)
        #expect(f.tick(at: 1000).contains(.advanced(from: 1, to: 2, wrapped: false)))
    }

    // MARK: 7. together: keep the key that just landed

    @Test func releasedKeyStillCountsAndTheSecondKeyStaysApart() {
        let score = Score(steps: [
            step(0, 0, 0.0, [
                ScoreNote(midi: 60, hand: .right, duration: 0.25),
                ScoreNote(midi: 48, hand: .left, duration: 0.25),
            ]),
        ], endTime: 0.25)
        let f = WaitFollower(score, .both, toleranceMs: tol, holdFullBeats: true, msPerWhole: msPerWhole)
        _ = f.onNoteOn(60, at: 0)
        _ = f.onNoteOff(60, at: 10)
        let done = followEvents(f.onNoteOn(48, at: 100))
        #expect(done.contains(.apart(step: 0)))
        #expect(!done.contains(.finished(from: 0)))
        #expect(!f.finished)
        #expect(f.position == 0)
        #expect(f.mistakes.count == 1)
        #expect(!f.holding)
        _ = f.onNoteOff(48, at: 110)
        _ = f.onNoteOn(60, at: 120)
        #expect(followEvents(f.onNoteOn(48, at: 130)).contains(.holding(step: 0)))
        #expect(f.holding)
    }

    @Test func aStaleSecondKeyStaysApartWithoutASecondMistake() {
        let score = Score(steps: [
            step(0, 0, 0.0, [
                ScoreNote(midi: 67, hand: .right, duration: 0.25),
                ScoreNote(midi: 72, hand: .right, duration: 0.25),
            ]),
            step(1, 0, 0.25, [ScoreNote(midi: 64, hand: .right, duration: 0.25)]),
        ], endTime: 0.5)
        let f = WaitFollower(score, .right, toleranceMs: tol)
        _ = f.onNoteOn(72, at: 0)
        #expect(followEvents(f.onNoteOn(67, at: 200)).contains(.apart(step: 0)))
        #expect(f.position == 0)
        #expect(f.mistakes.count == 1)
        _ = f.onNoteOff(72, at: 210)
        _ = f.onNoteOff(67, at: 210)
        _ = f.onNoteOn(72, at: 220)
        // A second apart on this step counts no second mistake, so it emits no second .apart.
        #expect(followEvents(f.onNoteOn(67, at: 420)).isEmpty)
        #expect(f.mistakes.count == 1)
        #expect(f.position == 0)
        _ = f.onNoteOff(72, at: 430)
        _ = f.onNoteOff(67, at: 430)
        _ = f.onNoteOn(72, at: 440)
        #expect(followEvents(f.onNoteOn(67, at: 450)).contains(.advanced(from: 0, to: 1, wrapped: false)))
        #expect(f.position == 1)
        #expect(followEvents(f.onNoteOn(64, at: 460)).contains(.advanced(from: 1, to: 2, wrapped: false)) || f.finished)
    }

    // MARK: 8. cancel hold

    @Test func cancelHoldPutsTheFollowerBackToWaitingOnTheStruckStep() {
        let f = hold(quarters)
        _ = f.onNoteOn(60, at: 0)
        #expect(f.holding)
        f.cancelHold()
        #expect(!f.holding)
        #expect(f.position == 0)
        #expect(f.remaining == [60])
        #expect(followEvents(f.onNoteOn(60, at: 50)) == [.holding(step: 0)])
    }

    // MARK: 9–10. ElasticFollower

    @Test func elasticStallUsesStrikeTimesFromBeforeTheStall() {
        let chord = Score(steps: [
            step(0, 0, 0.0, [ScoreNote(midi: 60, hand: .right), ScoreNote(midi: 64, hand: .right)]),
            step(1, 0, 0.5, [ScoreNote(midi: 67, hand: .right)]),
        ], endTime: 1.0)
        let f = ElasticFollower(chord, .right, msPerWhole: 2000, toleranceMs: 100)
        _ = f.advanceBy(0)
        _ = f.onNoteOn(60, at: 0)
        #expect(f.hits == 1)
        _ = f.advanceBy(0.2)
        #expect(f.stalled)
        let second = f.onNoteOn(64, at: 1000)
        #expect(second.contains(.apart(step: 0)))
        #expect(second.contains(.hit(step: 0, midi: 64, deviationMs: 85)))
        #expect(!f.stalled)
        #expect(f.hits == 2)
        #expect(f.wrongs == 1)
    }

    @Test func elasticApartKeepsHitsAndARepressDuringTheStallIsNotANewHit() {
        let chord = Score(steps: [
            step(0, 0, 0.0, [ScoreNote(midi: 60, hand: .right), ScoreNote(midi: 64, hand: .right)]),
            step(1, 0, 0.5, [ScoreNote(midi: 67, hand: .right)]),
        ], endTime: 1.0)
        let f = ElasticFollower(chord, .right, msPerWhole: 2000, toleranceMs: 100)
        _ = f.advanceBy(0.2)
        #expect(f.stalled)
        _ = f.onNoteOn(60, at: 0)
        #expect(f.hits == 1)
        _ = f.onNoteOn(60, at: 10)
        #expect(f.hits == 1, "pressing an already counted key during a stall is not another hit")
        let second = f.onNoteOn(64, at: 150)
        #expect(second.contains(.hit(step: 0, midi: 64, deviationMs: 85)))
        #expect(second.contains(.apart(step: 0)))
        #expect(f.hits == 2, "the last key still counts as a hit")
        #expect(!f.stalled)
        #expect(f.wrongs == 1)
    }

    // MARK: 11. Recorder

    @Test func cutAppNotesRemovesLaterAppOnsAndEndsNotesSoundingAtTheCut() {
        let ms: Int64 = 1_000_000
        let r = Recorder(0)
        r.on(0, 48, 70, .teacher)
        r.off(2000 * ms, 48, .teacher)
        r.on(1500 * ms, 50, 70, .teacher)
        r.off(2000 * ms, 50, .teacher)
        r.cutAppNotes(600 * ms)
        let events = r.finish(800 * ms)
        #expect(events.contains(.off(timeMs: 600, midi: 48, channel: .teacher)))
        #expect(!events.contains(.on(timeMs: 1500, midi: 50, velocity: 70, channel: .teacher)))
        #expect(!events.contains(.off(timeMs: 2000, midi: 50, channel: .teacher)))
        #expect(!events.contains(.off(timeMs: 2000, midi: 48, channel: .teacher)))
    }
}

/// Elastic stall: sequential keys pass with one `.apart`; hits stay counted.
struct ElasticTogetherTests {
    let chord = Score(steps: [
        step(0, 0, 0.0, [
            ScoreNote(midi: 60, hand: .right, duration: 0.5),
            ScoreNote(midi: 48, hand: .left, duration: 0.5),
        ]),
        step(1, 0, 0.5, [ScoreNote(midi: 62, hand: .right, duration: 0.5)]),
    ], endTime: 1.0)
    let oneKey = Score(steps: [
        step(0, 0, 0.0, [ScoreNote(midi: 60, hand: .right, duration: 0.5)]),
        step(1, 0, 0.5, [ScoreNote(midi: 62, hand: .right, duration: 0.5)]),
    ], endTime: 1.0)

    private func stalled(_ score: Score, hands: HandSelection = .both) -> ElasticFollower {
        let f = ElasticFollower(score, hands, msPerWhole: 2000, toleranceMs: 100)
        _ = f.advanceBy(0.2)
        #expect(f.stalled)
        return f
    }

    @Test func sequentialKeysDuringAStallPassApartEitherOrder() {
        for order in [[60, 48], [48, 60]] {
            let f = stalled(chord)
            _ = f.onNoteOn(order[0], at: 0)
            #expect(f.hits == 1)
            #expect(f.stalled)
            let second = f.onNoteOn(order[1], at: 1000)
            #expect(second.contains(.apart(step: 0)), "order \(order)")
            #expect(second.contains(.hit(step: 0, midi: order[1], deviationMs: 85)), "order \(order)")
            #expect(!f.stalled, "once every key has been struck the stall ends")
            #expect(f.hits == 2, "both keys count as hits")
            #expect(f.wrongs == 1, "one mistake per step")
        }
    }

    @Test func releasedThenTheOtherKeyPassesApartEitherOrder() {
        for order in [[60, 48], [48, 60]] {
            let f = stalled(chord)
            _ = f.onNoteOn(order[0], at: 0)
            f.onNoteOff(order[0])
            let second = f.onNoteOn(order[1], at: 1000)
            #expect(second.contains(.apart(step: 0)), "order \(order)")
            #expect(second.contains(.hit(step: 0, midi: order[1], deviationMs: 85)), "order \(order)")
            #expect(!f.stalled)
            #expect(f.hits == 2)
            #expect(f.wrongs == 1)
        }
    }

    @Test func onTimeThenReleasedThenTheOtherKeyLatePassesApart() {
        for order in [[60, 48], [48, 60]] {
            let f = ElasticFollower(chord, .both, msPerWhole: 2000, toleranceMs: 100)
            _ = f.advanceBy(0)
            _ = f.onNoteOn(order[0], at: 0)
            #expect(f.hits == 1)
            f.onNoteOff(order[0])
            _ = f.advanceBy(0.2)
            #expect(f.stalled)
            let second = f.onNoteOn(order[1], at: 1000)
            #expect(second.contains(.apart(step: 0)), "order \(order)")
            #expect(second.contains(.hit(step: 0, midi: order[1], deviationMs: 85)), "order \(order)")
            #expect(!f.stalled)
            #expect(f.hits == 2)
            #expect(f.wrongs == 1)
        }
    }

    @Test func anApartStallCountsOneMistakeAndDoesNotNeedARetry() {
        let f = stalled(chord)
        _ = f.onNoteOn(60, at: 0)
        let second = f.onNoteOn(48, at: 1000)
        #expect(second.contains(.apart(step: 0)))
        #expect(second.contains(.hit(step: 0, midi: 48, deviationMs: 85)))
        #expect(f.wrongs == 1)
        #expect(!f.stalled)
        #expect(f.hits == 2)
    }

    @Test func aOneKeyStepAndPlayingOnTimeAreUnchanged() {
        let one = ElasticFollower(oneKey, .right, msPerWhole: 2000, toleranceMs: 100)
        _ = one.advanceBy(0.2)
        #expect(one.stalled)
        #expect(!one.onNoteOn(60, at: 0).isEmpty)
        #expect(!one.stalled)
        #expect(one.hits == 1)

        let timed = ElasticFollower(chord, .both, msPerWhole: 2000, toleranceMs: 100)
        _ = timed.advanceBy(0)
        _ = timed.onNoteOn(60, at: 0)
        _ = timed.onNoteOn(48, at: 10)
        #expect(!timed.stalled)
        #expect(timed.hits == 2)
        #expect(timed.wrongs == 0)
    }

    /// 250 ms between steps, tolerance 180: an early hit for the next step must not fail this stall.
    @Test func stallIgnoresAReleasedKeyThatBelongedToAnotherStep() {
        let score = Score(steps: [
            step(0, 0, 0.0, [ScoreNote(midi: 48, hand: .left, duration: 0.125)]),
            step(1, 0, 0.125, [
                ScoreNote(midi: 62, hand: .right, duration: 0.125),
                ScoreNote(midi: 64, hand: .right, duration: 0.125),
            ]),
        ], endTime: 0.5)
        let f = ElasticFollower(score, .both, msPerWhole: 2000, toleranceMs: 180)
        _ = f.advanceBy(0)
        _ = f.advanceBy(0.05)
        #expect(f.onNoteOn(62, at: 100) == [.hit(step: 1, midi: 62, deviationMs: (0.05 - 0.125) * 2000)])
        f.onNoteOff(62)
        _ = f.advanceBy(0.05)
        #expect(f.stalled)
        let stalledHit = f.onNoteOn(48, at: 200)
        #expect(!stalledHit.contains(.apart(step: 0)), "a key of another step must not fail this stall")
        #expect(f.wrongs == 0)
        #expect(!f.stalled)
        #expect(f.hits == 2)
        // Step 1 still owns 62: it was hit and let go, so 64 alone later passes apart.
        _ = f.advanceBy(0.2)
        #expect(f.stalled)
        let last = f.onNoteOn(64, at: 2000)
        #expect(last.contains(.apart(step: 1)))
        #expect(last.contains { if case .hit(step: 1, midi: 64, deviationMs: _) = $0 { true } else { false } })
        #expect(!f.stalled)
        #expect(f.hits == 3, "62 stays counted and 64 counts as a hit")
        #expect(f.wrongs == 1)
    }
}
