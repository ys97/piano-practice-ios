import Foundation
import Testing
@testable import PianoPractice

func step(_ i: Int, _ m: Int, _ t: Double, _ notes: [ScoreNote]) -> ScoreStep { ScoreStep(index: i, measure: m, time: t, notes: notes) }

struct RhythmTests {
    let beatMs = Rhythm.beatMs(120)

    @Test func earlyAndLateAgainstTheNearestBeat() {
        let late = Rhythm.deviation(4.06, beatMs: beatMs)
        #expect(late.beat == 4)
        #expect(abs(late.deviationMs - 30) < 1e-6)
        #expect(late.verdict == "慢 30 ms")
        let early = Rhythm.deviation(4.9, beatMs: beatMs)
        #expect(early.beat == 5)
        #expect(abs(early.deviationMs + 50) < 1e-6)
        #expect(early.verdict == "快 50 ms")
        #expect(Rhythm.deviation(2.02, beatMs: beatMs).verdict == "准")
    }

    @Test func subdivisionUsesTheFinerGrid() {
        #expect(abs(abs(Rhythm.deviation(1.5, beatMs: beatMs).deviationMs) - 250) < 1e-6)
        #expect(abs(Rhythm.deviation(1.5, beatMs: beatMs, subdivision: 2).deviationMs) < 1e-6)
        #expect(abs(Rhythm.deviation(1.45, beatMs: beatMs, subdivision: 2).deviationMs + 25) < 1e-6)
    }

    @Test func tapTempoAveragesRecentTaps() {
        let t = TapTempo()
        #expect(t.tap(0) == nil)
        #expect(t.tap(500) == 120)
        #expect(t.tap(1000) == 120)
        #expect(t.tap(1900) == 95)
    }

    @Test func tapTempoResetsAfterAPauseAndClamps() {
        let t = TapTempo()
        _ = t.tap(0)
        _ = t.tap(1000)
        #expect(t.tap(10_000) == nil)
        #expect(t.tap(10_100) == TapTempo.maxBpm)
    }
}

struct RecordingTests {
    let ms: Int64 = 1_000_000

    @Test func recorderStampsRelativeToTheStartAndClosesHeldNotes() {
        let r = Recorder(1_000 * ms)
        r.cursor(1_000 * ms, 0)
        r.on(1_100 * ms, 60, 90)
        r.on(1_150 * ms, 48, 70, .otherHand)
        r.off(1_400 * ms, 60)
        r.off(1_500 * ms, 61)
        r.on(900 * ms, 62, 50)
        let events = r.finish(2_000 * ms)
        let expected: [RecEvent] = [
            .cursor(timeMs: 0, step: 0), .on(timeMs: 0, midi: 62, velocity: 50, channel: .student), .on(timeMs: 100, midi: 60, velocity: 90, channel: .student),
            .on(timeMs: 150, midi: 48, velocity: 70, channel: .otherHand), .off(timeMs: 400, midi: 60, channel: .student),
            .off(timeMs: 1000, midi: 48, channel: .otherHand), .off(timeMs: 1000, midi: 62, channel: .student),
        ]
        #expect(events.count == expected.count)
        for e in expected { #expect(events.contains(e)) }
        #expect(events.map(\.timeMs) == events.map(\.timeMs).sorted())
    }

    @Test func replayHandsOutEventsAsTimePasses() {
        let p = Replay([.on(timeMs: 0, midi: 60, velocity: 90, channel: .student), .off(timeMs: 500, midi: 60, channel: .student), .cursor(timeMs: 250, step: 1)])
        #expect(p.durationMs == 500)
        #expect(p.due(100).count == 1)
        #expect(p.due(300) == [.cursor(timeMs: 250, step: 1)])
        #expect(p.due(1000).count == 1)
        #expect(p.done)
    }

    @Test func smfHasHeaderTempoAndTimedNotes() {
        let bytes = [UInt8](SmfWriter.write([
            .on(timeMs: 0, midi: 60, velocity: 100, channel: .student), .cursor(timeMs: 10, step: 3), .off(timeMs: 500, midi: 60, channel: .student),
            .on(timeMs: 500, midi: 48, velocity: 64, channel: .teacher), .off(timeMs: 1000, midi: 48, channel: .teacher),
        ]))
        #expect(String(decoding: bytes[0..<4], as: UTF8.self) == "MThd")
        #expect(Array(bytes[4..<14]) == [0, 0, 0, 6, 0, 0, 0, 1, 0x01, 0xE0])
        #expect(String(decoding: bytes[14..<18], as: UTF8.self) == "MTrk")
        let body = Array(bytes[22...])
        let len = bytes[18..<22].reduce(0) { $0 << 8 | Int($1) }
        #expect(body.count == len)
        #expect(body == [
            0, 0xFF, 0x51, 3, 0x07, 0xA1, 0x20,
            0, 0x90, 60, 100,
            0x83, 0x60, 0x80, 60, 0,
            0, 0x92, 48, 64,
            0x83, 0x60, 0x82, 48, 0,
            0, 0xFF, 0x2F, 0,
        ])
    }

    @Test func cutAppNotesEndsAccompanimentAtTheCut() {
        let r = Recorder(0)
        r.on(0, 60, 90)
        r.on(0, 48, 70, .teacher)
        r.off(800 * ms, 48, .teacher)
        r.cutAppNotes(200 * ms)
        r.off(300 * ms, 60)
        let events = r.finish(400 * ms)
        #expect(events.contains(.off(timeMs: 200, midi: 48, channel: .teacher)))
        #expect(!events.contains(.off(timeMs: 800, midi: 48, channel: .teacher)))
        #expect(events.contains(.off(timeMs: 300, midi: 60, channel: .student)))
    }

    @Test func varLenEncoding() {
        #expect(SmfWriter.varLen(0) == [0])
        #expect(SmfWriter.varLen(127) == [0x7F])
        #expect(SmfWriter.varLen(128) == [0x81, 0])
        #expect(SmfWriter.varLen(16383) == [0xFF, 0x7F])
        #expect(SmfWriter.ticks(1000) == 960)
    }
}

struct AccompanimentTests {
    private func r(_ m: Int...) -> [ScoreNote] { m.map { ScoreNote(midi: $0, hand: .right, duration: 0.25) } }
    private func l(_ m: Int...) -> [ScoreNote] { m.map { ScoreNote(midi: $0, hand: .left, duration: 0.5) } }
    private func t(_ m: Int...) -> [ScoreNote] { m.map { ScoreNote(midi: $0, hand: .teacher, duration: 1.0) } }

    // 4/4, two measures. Step 3 has only a left-hand note and step 5 a tie continuation.
    private var score: Score {
        Score(steps: [
            step(0, 0, 0.0, r(72) + l(48) + t(36, 43)),
            step(1, 0, 0.25, r(74)),
            step(2, 0, 0.5, r(76) + l(55)),
            step(3, 0, 0.625, l(52)),
            step(4, 1, 1.0, r(77) + t(41)),
            step(5, 1, 1.5, [ScoreNote(midi: 77, hand: .right, tieContinuation: true)] + l(53)),
        ], endTime: 2.0)
    }

    @Test func channelsFollowTheHandSelection() {
        #expect(channelOf(.left, .both) == .student)
        #expect(channelOf(.left, .right) == .otherHand)
        #expect(channelOf(.right, .right) == .student)
        #expect(channelOf(.teacher, .both) == .teacher)
    }

    @Test func teacherNotesAreNeverExpectedFromTheStudent() {
        let s = score
        #expect(s.expected(s.steps[0], .both) == [72, 48])
        #expect(s.hasTeacher)
    }

    @Test func practisingRightHandTheAppPlaysLeftHandAndTeacherInTime() {
        #expect(playNotes(score, .right, nil, autoChannels) == [
            PlayNote(time: 0.0, midi: 48, duration: 0.5, channel: .otherHand, step: 0),
            PlayNote(time: 0.0, midi: 36, duration: 1.0, channel: .teacher, step: 0),
            PlayNote(time: 0.0, midi: 43, duration: 1.0, channel: .teacher, step: 0),
            PlayNote(time: 0.5, midi: 55, duration: 0.5, channel: .otherHand, step: 2),
            PlayNote(time: 0.625, midi: 52, duration: 0.5, channel: .otherHand, step: 3),
            PlayNote(time: 1.0, midi: 41, duration: 1.0, channel: .teacher, step: 4),
            PlayNote(time: 1.5, midi: 53, duration: 0.5, channel: .otherHand, step: 5),
        ])
    }

    @Test func bothHandsLeavesOnlyTheTeacherAndRegionTimesStartAtZero() {
        #expect(playNotes(score, .both, 1...1, autoChannels) == [PlayNote(time: 0.0, midi: 41, duration: 1.0, channel: .teacher, step: 4)])
    }

    @Test func demoPlaysEverythingButTieContinuations() {
        let all = playNotes(score, .both, nil, Set(Channel.allCases))
        #expect(all.count { $0.midi == 77 } == 1)
        #expect(all.count == 11)
    }

    @Test func noteQueueHandsOutEachNoteOnceInTimeOrder() {
        let q = NoteQueue(playNotes(score, .right, nil, autoChannels))
        #expect(q.due(0.1).count == 3)
        #expect(q.due(0.1).isEmpty)
        #expect(q.due(0.7).map(\.midi) == [55, 52])
        #expect(q.due(5.0).map(\.midi) == [41, 53])
        #expect(q.done)
    }

    @Test func waitModePlaysTheSameStepAtOnceAndSkippedStepsAtTempo() {
        #expect(waitAccompaniment(score, .right, nil, from: 2, to: 4, msPerWhole: 2000) == [
            TimedNote(delayMs: 0, midi: 55, durationMs: 1000, channel: .otherHand),
            TimedNote(delayMs: 250, midi: 52, durationMs: 1000, channel: .otherHand),
        ])
    }

    @Test func waitModeAtTheEndRunsToTheRegionEnd() {
        #expect(waitAccompaniment(score, .right, 0...0, from: 2, to: nil, msPerWhole: 2000).map(\.midi) == [55, 52])
        #expect(waitAccompaniment(score, .right, nil, from: 4, to: nil, msPerWhole: 2000) == [
            TimedNote(delayMs: 0, midi: 41, durationMs: 2000, channel: .teacher), TimedNote(delayMs: 1000, midi: 53, durationMs: 1000, channel: .otherHand),
        ])
    }

    @Test func mixScalesVelocityAndMutesAtZero() {
        let mix = Mix(student: 1, otherHand: 0.5, teacher: 0)
        #expect(mix.velocity(.student) == 80)
        #expect(mix.velocity(.otherHand) == 40)
        #expect(mix.velocity(.teacher) == nil)
    }

    @Test func demoPlaysGraceNotesJustBeforeTheirMainNoteButWaitModeLeavesThemOut() {
        let s = Score(steps: [
            step(0, 0, 0.0, r(72)),
            step(1, 0, 0.5, [ScoreNote(midi: 47, hand: .left, duration: 0.125, grace: true)] + l(48)),
        ], endTime: 1.0)
        let demo = playNotes(s, .both, nil, Set(Channel.allCases))
        let grace = demo.first { $0.midi == 47 }!
        #expect(abs(grace.time - (0.5 - graceLength)) < 1e-9)
        #expect(abs(grace.duration - graceLength) < 1e-9)
        #expect(abs(demo.first { $0.midi == 48 }!.time - 0.5) < 1e-9)
        #expect(waitAccompaniment(s, .right, nil, from: 0, to: nil, msPerWhole: 2000).map(\.midi) == [48])
    }
}

struct WaitFollowerTests {
    private func r(_ m: Int...) -> [ScoreNote] { m.map { ScoreNote(midi: $0, hand: .right) } }
    private func l(_ m: Int...) -> [ScoreNote] { m.map { ScoreNote(midi: $0, hand: .left) } }

    private var score: Score {
        Score(steps: [
            step(0, 0, 0.0, r(60) + l(48)),
            step(1, 0, 0.25, r(64)),
            step(2, 0, 0.5, r(67, 72)),
            step(3, 0, 0.75, []),
            step(4, 1, 1.0, r(62)),
            step(5, 1, 1.25, [ScoreNote(midi: 62, hand: .right, tieContinuation: true)]),
            step(6, 1, 1.5, l(43)),
        ], endTime: 2.0)
    }

    @Test func advancesOnlyWhenEveryKeyOfTheStepIsPlayed() {
        let f = WaitFollower(score, .both)
        #expect(f.position == 0)
        #expect(f.onNoteOn(60) == [.partial(step: 0, remaining: [48])])
        #expect(f.position == 0)
        #expect(f.onNoteOn(48) == [.advanced(from: 0, to: 1, wrapped: false)])
        #expect(f.onNoteOn(64) == [.advanced(from: 1, to: 2, wrapped: false)])
    }

    @Test func chordsMustLandTogetherAndStayDown() {
        let f = WaitFollower(score, .right, toleranceMs: 180)
        _ = f.onNoteOn(60)
        _ = f.onNoteOn(64)
        #expect(f.onNoteOn(72, at: 0) == [.partial(step: 2, remaining: [67])])
        #expect(f.onNoteOn(72, at: 10) == [.partial(step: 2, remaining: [67])])
        #expect(f.onNoteOn(67, at: 50) == [.advanced(from: 2, to: 4, wrapped: false)])
    }

    @Test func chordOutsideToleranceIsApartAndStays() {
        let f = WaitFollower(score, .right, toleranceMs: 180)
        _ = f.onNoteOn(60)
        _ = f.onNoteOn(64)
        #expect(f.onNoteOn(72, at: 0) == [.partial(step: 2, remaining: [67])])
        #expect(f.onNoteOn(67, at: 200) == [.apart(step: 2)])
        #expect(f.position == 2)
        #expect(f.mistakes.count == 1)
        #expect(f.onNoteOn(72, at: 220) == [.partial(step: 2, remaining: [67])])
        #expect(f.onNoteOn(67, at: 230) == [.advanced(from: 2, to: 4, wrapped: false)])
        #expect(f.position == 4)
    }

    @Test func firstChordKeyReleasedBeforeTheSecondIsApartAndStays() {
        let f = WaitFollower(score, .right, toleranceMs: 180)
        _ = f.onNoteOn(60)
        _ = f.onNoteOn(64)
        _ = f.onNoteOn(72, at: 0)
        _ = f.onNoteOff(72, at: 20)
        #expect(f.onNoteOn(67, at: 40) == [.apart(step: 2)])
        #expect(f.position == 2)
        #expect(f.mistakes.count == 1)
        #expect(f.onNoteOn(72, at: 50) == [.partial(step: 2, remaining: [67])])
        #expect(f.onNoteOn(67, at: 60) == [.advanced(from: 2, to: 4, wrapped: false)])
        #expect(f.position == 4)
    }

    @Test func wrongKeysAreRecordedAndDoNotAdvance() {
        let f = WaitFollower(score, .right)
        #expect(f.onNoteOn(62) == [.wrong(step: 0, midi: 62)])
        #expect(f.position == 0)
        #expect(f.mistakes.count == 1)
        _ = f.onNoteOn(60)
        #expect(f.position == 1)
        _ = f.onNoteOn(64)
        #expect(f.correctSteps == 1)
    }

    @Test func handSelectionSkipsTheOtherHand() {
        let f = WaitFollower(score, .left)
        #expect(f.position == 0)
        #expect(f.remaining == [48])
        if f.onNoteOn(60).contains(.wrong(step: 0, midi: 60)) {} else { Issue.record("expected wrong") }
        #expect(f.onNoteOn(48) == [.advanced(from: 0, to: 6, wrapped: false)])
        #expect(f.onNoteOn(43) == [.finished(from: 6)])
        #expect(f.finished)
    }

    @Test func tieContinuationsAreNotReplayed() {
        let f = WaitFollower(score, .right)
        for m in [60, 64, 67, 72] { _ = f.onNoteOn(m) }
        #expect(f.position == 4)
        #expect(f.onNoteOn(62) == [.finished(from: 4)])
    }

    @Test func loopWrapsToTheFirstMeasureOfTheRange() {
        let f = WaitFollower(score, .right, loop: 0...0)
        for m in [60, 64, 67] { _ = f.onNoteOn(m) }
        #expect(f.onNoteOn(72) == [.advanced(from: 2, to: 0, wrapped: true)])
        #expect(f.position == 0)
    }

    @Test func loopStartingMidScore() {
        let f = WaitFollower(score, .both, loop: 1...1)
        #expect(f.position == 4)
        #expect(f.onNoteOn(62) == [.advanced(from: 4, to: 6, wrapped: false)])
        #expect(f.onNoteOn(43) == [.advanced(from: 6, to: 4, wrapped: true)])
    }

    @Test func skipMovesOn() {
        #expect(WaitFollower(score, .right).skip() == .advanced(from: 0, to: 1, wrapped: false))
    }

    @Test func slurMetadataDefaultsFalseAndPreservesThroughWithStudentHand() {
        let slurred = Score(steps: [
            step(0, 0, 0.0, [ScoreNote(midi: 60, hand: .right, slur: true)]),
            step(1, 0, 0.25, [ScoreNote(midi: 62, hand: .right)]),
        ], endTime: 0.5)
        #expect(slurred.steps[0].notes[0].slur)
        #expect(!slurred.steps[1].notes[0].slur)
        let left = slurred.withStudentHand(.left)
        #expect(left.steps[0].notes[0].slur)
        #expect(left.steps[0].notes[0].hand == .left)
        let f = WaitFollower(left, .left)
        #expect(f.onNoteOn(60) == [.advanced(from: 0, to: 1, wrapped: false)])
        #expect(f.onNoteOn(62) == [.finished(from: 1)])
    }

    private var tieGrace: Score {
        Score(steps: [
            step(0, 0, 0.0, [ScoreNote(midi: 60, hand: .right, duration: 0.5)]),
            step(1, 0, 0.25, [ScoreNote(midi: 60, hand: .right, tieContinuation: true)]),
            step(2, 0, 0.5, [ScoreNote(midi: 62, hand: .right, duration: 0.125, grace: true), ScoreNote(midi: 64, hand: .right)]),
            step(3, 0, 0.75, [ScoreNote(midi: 65, hand: .right)]),
        ], endTime: 1.0)
    }

    @Test func tiedNoteIsHeldAndGraceNoteIsNeitherRequiredNorAMistake() {
        let f = WaitFollower(tieGrace, .both)
        #expect(f.onNoteOn(60) == [.advanced(from: 0, to: 2, wrapped: false)])
        #expect(f.remaining == [64])
        #expect(f.onNoteOn(62) == [.ignored])
        #expect(f.onNoteOn(64) == [.advanced(from: 2, to: 3, wrapped: false)])
        #expect(f.mistakes.isEmpty)
        #expect(f.correctSteps == 2)
    }

    @Test func graceNoteMayBeLeftOut() {
        let f = WaitFollower(tieGrace, .both)
        _ = f.onNoteOn(60)
        #expect(f.onNoteOn(64) == [.advanced(from: 2, to: 3, wrapped: false)])
        #expect(f.mistakes.isEmpty)
    }
}

struct WaitHoldTests {
    let msPerWhole = 2000.0
    let tol = 180.0

    private func quarters() -> Score {
        Score(steps: [
            step(0, 0, 0.0, [ScoreNote(midi: 60, hand: .right, duration: 0.25)]),
            step(1, 0, 0.25, [ScoreNote(midi: 62, hand: .right, duration: 0.25)]),
            step(2, 0, 0.5, [ScoreNote(midi: 64, hand: .right, duration: 0.25)]),
        ], endTime: 0.75)
    }

    private func follower(_ score: Score, loop: Measures? = nil) -> WaitFollower {
        WaitFollower(score, .right, loop: loop, toleranceMs: tol, holdFullBeats: true, msPerWhole: msPerWhole)
    }

    @Test func fullHoldAdvancesWhenTheGateIsUp() {
        let f = follower(quarters())
        #expect(f.onNoteOn(60, at: 0) == [.holding(step: 0)])
        #expect(f.tick(at: 499).isEmpty)
        #expect(f.tick(at: 500) == [.advanced(from: 0, to: 1, wrapped: false)])
        #expect(f.position == 1)
    }

    @Test func earlyReleaseIsShortAndTheCursorMovesOn() {
        let f = follower(quarters())
        #expect(f.onNoteOn(60, at: 0) == [.holding(step: 0)])
        #expect(f.onNoteOff(60, at: 100) == [.cut(step: 0), .short(step: 0, midi: 60), .advanced(from: 0, to: 1, wrapped: false)])
        #expect(f.position == 1)
        #expect(!f.holding)
        #expect(f.onNoteOn(62, at: 200) == [.holding(step: 1)])
    }

    @Test func nextKeyTooEarlyIsShortCountsForTheNextStepAndIsNotAWrongKey() {
        let f = follower(quarters())
        _ = f.onNoteOn(60, at: 0)
        #expect(f.onNoteOn(62, at: 100) == [.cut(step: 0), .short(step: 0, midi: 62), .advanced(from: 0, to: 1, wrapped: false), .holding(step: 1)])
        #expect(f.mistakes.contains { if case .wrong = $0 { true } else { false } } == false)
        #expect(f.position == 1)
        #expect(f.holding)
    }

    @Test func nextKeyInTheEarlyWindowCountsForTheNextStep() {
        let f = follower(quarters())
        _ = f.onNoteOn(60, at: 0)
        // Gate 500 ms, tolerance 180: the window opens at 320.
        #expect(f.onNoteOn(62, at: 350) == [.advanced(from: 0, to: 1, wrapped: false), .holding(step: 1)])
        #expect(f.position == 1)
    }

    @Test func restMustBeWaitedOutAndTheCursorWalksIt() {
        let score = Score(steps: [
            step(0, 0, 0.0, [ScoreNote(midi: 60, hand: .right, duration: 0.25)]),
            step(1, 0, 0.25, []),
            step(2, 0, 0.75, [ScoreNote(midi: 62, hand: .right, duration: 0.25)]),
        ], endTime: 1.0)
        let f = follower(score)
        _ = f.onNoteOn(60, at: 0)
        #expect(f.onNoteOn(62, at: 200) == [.cut(step: 0), .short(step: 0, midi: 62), .advanced(from: 0, to: 2, wrapped: false), .holding(step: 2)])
        #expect(f.position == 2)
        let clean = follower(score)
        _ = clean.onNoteOn(60, at: 0)
        let mid = clean.tick(at: 500)
        #expect(mid.contains(.walked(step: 1)))
        #expect(clean.tick(at: 1500).contains(.advanced(from: 0, to: 2, wrapped: false)))
    }

    @Test func longNoteAcrossStepsMustStayDown() {
        let score = Score(steps: [
            step(0, 0, 0.0, [ScoreNote(midi: 48, hand: .left, duration: 1.0), ScoreNote(midi: 60, hand: .right, duration: 0.25)]),
            step(1, 0, 0.25, [ScoreNote(midi: 62, hand: .right, duration: 0.25)]),
            step(2, 0, 0.5, [ScoreNote(midi: 64, hand: .right, duration: 0.25)]),
        ], endTime: 1.0)
        let f = WaitFollower(score, .both, toleranceMs: tol, holdFullBeats: true, msPerWhole: msPerWhole)
        _ = f.onNoteOn(48, at: 0)
        #expect(f.onNoteOn(60, at: 0) == [.holding(step: 0)])
        _ = f.tick(at: 500)
        #expect(f.position == 1)
        #expect(f.onNoteOff(48, at: 600) == [.short(step: 0, midi: 48)])
        #expect(f.position == 1, "the cursor does not go back")
    }

    @Test func staccatoIsExemptFromTheReleaseCheck() {
        let score = Score(steps: [
            step(0, 0, 0.0, [ScoreNote(midi: 60, hand: .right, duration: 0.25, staccato: true)]),
            step(1, 0, 0.25, [ScoreNote(midi: 62, hand: .right, duration: 0.25)]),
        ], endTime: 0.5)
        let f = follower(score)
        _ = f.onNoteOn(60, at: 0)
        #expect(f.onNoteOff(60, at: 40) == [.ignored])
        #expect(f.holding)
        #expect(f.tick(at: 500) == [.advanced(from: 0, to: 1, wrapped: false)])
    }

    @Test func tieUsesTheFullTiedLength() {
        let score = Score(steps: [
            step(0, 0, 0.0, [ScoreNote(midi: 60, hand: .right, duration: 0.5)]),
            step(1, 0, 0.25, [ScoreNote(midi: 60, hand: .right, tieContinuation: true, duration: 0.25)]),
            step(2, 0, 0.5, [ScoreNote(midi: 62, hand: .right, duration: 0.25)]),
        ], endTime: 0.75)
        let f = follower(score)
        #expect(f.onNoteOn(60, at: 0) == [.holding(step: 0)])
        #expect(f.onNoteOff(60, at: 100) == [.cut(step: 0), .short(step: 0, midi: 60), .advanced(from: 0, to: 2, wrapped: false)])
        #expect(f.position == 2)
    }

    @Test func repeatedNoteMayBeRestruckInTheEarlyWindow() {
        let score = Score(steps: [
            step(0, 0, 0.0, [ScoreNote(midi: 60, hand: .right, duration: 0.25)]),
            step(1, 0, 0.25, [ScoreNote(midi: 60, hand: .right, duration: 0.25)]),
        ], endTime: 0.5)
        let f = follower(score)
        _ = f.onNoteOn(60, at: 0)
        #expect(f.onNoteOn(60, at: 350) == [.advanced(from: 0, to: 1, wrapped: false), .holding(step: 1)])
    }

    @Test func loopGateRunsToTheEndOfTheRegion() {
        let f = follower(quarters(), loop: 0...0)
        _ = f.onNoteOn(60, at: 0)
        _ = f.tick(at: 500)
        _ = f.onNoteOn(62, at: 500)
        _ = f.tick(at: 1000)
        #expect(f.onNoteOn(64, at: 1000) == [.holding(step: 2)])
        // Last step of the loop: gate runs to the region end (0.75), 500 ms more.
        #expect(f.tick(at: 1499).isEmpty)
        #expect(f.tick(at: 1500) == [.advanced(from: 2, to: 0, wrapped: true)])
    }

    @Test func lastNoteFinishesAfterItsOwnValueWithoutTrailingRests() {
        let score = Score(steps: [
            step(0, 0, 0.0, [ScoreNote(midi: 60, hand: .right, duration: 0.25)]),
        ], endTime: 1.0)
        let f = follower(score)
        _ = f.onNoteOn(60, at: 0)
        #expect(f.tick(at: 499).isEmpty)
        #expect(f.tick(at: 500) == [.finished(from: 0)])
    }

    @Test func tempoChangeMidPassAppliesAtTheNextHold() {
        let f = follower(quarters())
        _ = f.onNoteOn(60, at: 0)
        f.setMsPerWhole(1000)
        #expect(f.tick(at: 500) == [.advanced(from: 0, to: 1, wrapped: false)])
        #expect(f.onNoteOn(62, at: 500) == [.holding(step: 1)])
        #expect(f.tick(at: 749).isEmpty)
        #expect(f.tick(at: 750) == [.advanced(from: 1, to: 2, wrapped: false)])
    }

    @Test func settingOffAdvancesAsSoonAsTheStepIsStruck() {
        let f = WaitFollower(quarters(), .right, toleranceMs: tol, holdFullBeats: false, msPerWhole: msPerWhole)
        #expect(f.onNoteOn(60, at: 0) == [.advanced(from: 0, to: 1, wrapped: false)])
    }

    @Test func elasticStallUsesTheTogetherRule() {
        let chord = Score(steps: [
            step(0, 0, 0.0, [ScoreNote(midi: 60, hand: .right), ScoreNote(midi: 64, hand: .right)]),
            step(1, 0, 0.5, [ScoreNote(midi: 67, hand: .right)]),
        ], endTime: 1.0)
        let f = ElasticFollower(chord, .right, msPerWhole: 2000, toleranceMs: 100)
        _ = f.advanceBy(0.2)
        #expect(f.stalled)
        _ = f.onNoteOn(60, at: 0)
        let second = f.onNoteOn(64, at: 150)
        #expect(second.contains(.apart(step: 0)))
        #expect(second.contains(.hit(step: 0, midi: 64, deviationMs: 85)))
        #expect(!f.stalled)
        #expect(f.hits == 2)
        #expect(f.wrongs == 1)
    }
}
