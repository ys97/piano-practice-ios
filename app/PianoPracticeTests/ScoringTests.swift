import Foundation
import Testing
@testable import PianoPractice

struct PianoSamplesTests {
    let piano: PianoSamples

    init() throws {
        let manifest = try Data(contentsOf: Bundle.main.resourceURL!.appending(path: "piano/manifest.json"))
        piano = try PianoSamples.parse(manifest) { _ in ([0, 0, 0, 0], 44_100) }
    }

    @Test func bundledManifestCoversTheKeyboard() {
        #expect(piano.layers.count == 2)
        for layer in piano.layers {
            for midi in 21...108 { #expect(layer.zones.count { ($0.lo...$0.hi).contains(midi) } == 1, "key \(midi)") }
        }
    }

    @Test func noteBetweenRecordingsIsPitchShiftedFromItsZone() {
        let p = piano.pick(61, 0.1, 44_100)
        #expect(p.count == 1)
        #expect(p[0].zone.root == 60)
        #expect(abs(p[0].step - pow(2, 1 / 12.0)) < 1e-9)
    }

    @Test func stepAllowsForTheOutputRate() {
        #expect(abs(piano.pick(60, 0.1, 48_000)[0].step - 44_100 / 48_000.0) < 1e-9)
    }

    @Test func velocityOutsideTheLayersPlaysOneLayer() {
        #expect(layerOf(piano.pick(60, 0.05, 44_100)) == piano.layers.first!.velocity)
        #expect(layerOf(piano.pick(60, 1, 44_100)) == piano.layers.last!.velocity)
    }

    @Test func velocityBetweenLayersCrossfadesAtEqualPower() {
        let mid = (piano.layers[0].velocity + piano.layers[1].velocity) / 2
        let parts = piano.pick(60, mid, 44_100)
        #expect(parts.count == 2)
        #expect(abs(parts[0].gain - 1 / Float(2).squareRoot()) < 1e-4)
        #expect(abs(parts.map { $0.gain * $0.gain }.reduce(0, +) - 1) < 1e-4)
    }

    /// The bundled recordings decode on iOS: every zone gets real audio.
    @Test func bundledSamplesDecode() throws {
        let loaded = try PianoSamples.load()
        let manifest = try JSONSerialization.jsonObject(with: Data(contentsOf: Bundle.main.resourceURL!.appending(path: "piano/manifest.json"))) as! [String: Any]
        let seconds = (manifest["layers"] as! [[String: Any]]).sorted { ($0["centre"] as! Double) < ($1["centre"] as! Double) }
            .map { ($0["samples"] as! [[String: Any]]).map { $0["seconds"] as! Double } }
        #expect(loaded.layers.count == 2)
        for (l, layer) in loaded.layers.enumerated() {
            for (i, z) in layer.zones.enumerated() {
                #expect(z.rate == 44_100)
                #expect(abs(Double(z.pcm.count) / Double(z.rate) - seconds[l][i]) < 0.05, "length of \(z.root)")
                #expect(z.pcm.prefix(4410).contains { abs(Int($0)) > 1000 }, "audible attack in \(z.root)")
            }
        }
    }

    private func layerOf(_ parts: [PianoSamples.Part]) -> Float? {
        guard parts.count == 1 else { return nil }
        return piano.layers.first { $0.zones.contains { $0 === parts[0].zone } }?.velocity
    }
}

/// The preparatory-drill shape: drill 1 is two 4/4 bars between repeat signs, drill 2 two 3/4
/// bars between repeat signs. The cursor unrolls repeats, so measure indices go back.
struct RepeatsAndMeterTests {
    let score: Score = {
        let bars: [(Int, [Int])] = [
            (0, [60, 62, 64, 65]), (1, [67, 65, 64, 62]), (0, [60, 62, 64, 65]), (1, [67, 65, 64, 62]),
            (2, [60, 64, 67]), (3, [60]), (2, [60, 64, 67]), (3, [60]),
        ]
        var steps: [ScoreStep] = []
        var t = 0.0
        for (m, notes) in bars {
            let len = m < 2 ? 0.25 : notes.count == 1 ? 0.75 : 0.25
            for n in notes {
                steps.append(step(steps.count, m, t, [ScoreNote(midi: n, hand: .right, duration: len)]))
                t += len
            }
        }
        return Score(steps: steps, endTime: t, signatures: [TimeSignature(beats: 4, beatType: 4), TimeSignature(beats: 4, beatType: 4),
                                                             TimeSignature(beats: 3, beatType: 4), TimeSignature(beats: 3, beatType: 4)])
    }()

    @Test func theSampleUnrollsToTheExpectedTimeline() {
        #expect(score.steps.count == 24)
        #expect(abs(score.endTime - 7) < 1e-9)
        #expect(score.measureCount == 4)
    }

    @Test func aRegionCoveringARepeatedDrillIncludesTheRepeat() {
        #expect(score.stepRange(0...1) == 0..<16)
        #expect(score.span(0...1) == (0, 4))
        #expect(score.stepRange(2...3) == 16..<24)
        #expect(score.span(2...3) == (4, 7))
    }

    @Test func aRegionInsideARepeatUsesItsFirstOccurrence() {
        #expect(score.stepRange(1...1) == 4..<8)
        #expect(score.span(1...1) == (1, 2))
    }

    @Test func aRegionAcrossARepeatSignTakesThePassThatReachesTheNextBar() {
        #expect(score.stepRange(1...2) == 12..<19)
    }

    @Test func countInUsesTheRegionsFirstBar() {
        #expect(score.beatsIn(score.firstMeasure(nil)) == 4)
        #expect(score.beatsIn(score.firstMeasure(2...3)) == 3)
        #expect(score.beatsIn(score.firstMeasure(1...2)) == 4)
    }

    @Test func downbeatsFollowMeterChangesAndRepeats() {
        #expect(score.downbeats(nil) == [0, 4, 8, 12, 16, 19, 22, 25])
        #expect(score.downbeats(2...3) == [0, 3, 6, 9])
    }

    @Test func waitModeLoopsADrillThroughItsRepeat() {
        let f = WaitFollower(score, .both, loop: 2...3)
        #expect(f.position == 16)
        var played: [Int] = []
        for i in 0..<8 {
            played.append(f.position)
            let e = f.onNoteOn(f.remaining.first!)
            if i == 7 { #expect(e == [.advanced(from: 23, to: 16, wrapped: true)]) }
        }
        #expect(played == Array(16...23))
    }

    @Test func waitModeWithoutLoopGoesThroughEveryRepeat() {
        let f = WaitFollower(score, .both)
        var n = 0
        while !f.finished {
            _ = f.onNoteOn(f.remaining.first!)
            n += 1
        }
        #expect(n == 24)
    }

    @Test func tempoModeFollowsAThreeFourDrillAndItsRepeat() {
        let f = TempoFollower(score, .both, region: 2...3, msPerWhole: 2000)
        #expect(f.advanceTo(0) == [.moved(step: 16)])
        guard case let .hit(s1, _, _)? = f.onNoteOn(60, 0.75), case let .hit(s2, _, _)? = f.onNoteOn(60, 1.5 + 0.01) else {
            Issue.record("expected hits")
            return
        }
        #expect(s1 == 19)
        #expect(s2 == 20)
        _ = f.advanceTo(3.0 + 0.2)
        #expect(f.finished)
        #expect(f.hits == 2)
        #expect(f.misses == 6)
    }

    @Test func errorsInBothPassesOfARepeatAddUpInTheirMeasure() {
        let s = PassScorer(score, .both, nil, timed: false)
        s.wrong(4)
        s.missed(12, 1)
        s.wrong(20)
        #expect(s.result().measureErrors == [0, 2, 1, 0])
    }

    @Test func accompanimentForARepeatedRegionRunsThroughTheRepeat() {
        #expect(playNotes(score, .left, 2...3, autoChannels).map(\.time) == [0.0, 0.25, 0.5, 0.75, 1.5, 1.75, 2.0, 2.25])
    }

    @Test func oneHandPiecesMoveEveryStudentNoteToThatHand() {
        let left = score.withStudentHand(.left)
        #expect(left.steps.allSatisfy { $0.notes.allSatisfy { $0.hand == .left } })
        #expect(left.expected(left.steps[0], .left) == [60])
        #expect(left.expected(left.steps[0], .right).isEmpty)
        #expect(left.signatures == score.signatures)
    }
}

struct ScoringTests {
    // Three measures of four quarter notes, right hand only: 12 expected notes.
    let score = Score(steps: (0..<12).map { i in step(i, i / 4, Double(i) * 0.25, [ScoreNote(midi: 60 + i, hand: .right)]) }, endTime: 3.0)

    private func result(_ hits: Int, deviation: Double = 0, timed: Bool = true, wrongAt: [Int] = [], missedAt: [Int] = []) -> PassResult {
        let s = PassScorer(score, .both, nil, timed: timed)
        for _ in 0..<hits { s.hit(deviation) }
        for w in wrongAt { s.wrong(w) }
        for m in missedAt { s.missed(m, 1) }
        return s.result()
    }

    @Test func cleanPassScoresFull() {
        let r = result(12)
        #expect(r.pitch == 100)
        #expect(r.rhythm == 100)
        #expect(r.overall == 100)
        #expect(r.measureErrors == [0, 0, 0])
    }

    @Test func missedAndWrongNotesLowerThePitchScoreAndLandInTheirMeasure() {
        let r = result(10, wrongAt: [9], missedAt: [5, 6])
        #expect(r.pitch == 77)
        #expect(r.misses == 2)
        #expect(r.wrongs == 1)
        #expect(r.measureErrors == [0, 2, 1])
    }

    @Test func rhythmCreditFallsFromSixtyToOneEightyMs() {
        #expect(result(12, deviation: -60).rhythm == 100)
        #expect(result(12, deviation: 120).rhythm == 50)
        #expect(result(12, deviation: 180).rhythm == 0)
        let r = result(12, deviation: 120)
        #expect(r.meanAbsDeviationMs == 120)
        #expect(r.overall == 75)
    }

    @Test func waitModeHasNoRhythmScore() {
        let r = result(12, timed: false, wrongAt: [0, 1, 2])
        #expect(r.rhythm == nil)
        #expect(r.meanAbsDeviationMs == nil)
        #expect(r.pitch == 80)
        #expect(r.overall == 80)
        #expect(r.measureErrors == [3, 0, 0])
    }

    @Test func expectedCountsOnlyTheRegionAndHands() {
        #expect(PassScorer(score, .left, nil, timed: false).result().expected == 0)
        #expect(PassScorer(score, .both, 1...2, timed: false).result().expected == 8)
    }

    @Test func heatLevels() {
        #expect([0, 1, 2, 3, 4, 9].map(heatLevel) == [0, 1, 2, 2, 3, 3])
    }

    @Test func hardestMeasureSumsRecentPassesAndPrefersTheEarlierOnATie() {
        #expect(hardestMeasure([]) == nil)
        #expect(hardestMeasure([[0, 0, 0]]) == nil)
        #expect(hardestMeasure([[0, 2, 0], [1, 1, 0]]) == 1)
        #expect(hardestMeasure([[2, 2, 0]]) == 0)
        #expect(hardestMeasure([[0, 0, 9], [1, 0, 0], [1, 0, 0], [0, 0, 1]]) == 0)
    }

    @Test func ladderSpeedsUpOnlyAfterACompletePassAtThePassMark() {
        let scale = TempoScale(target: 88, startBpm: 60)
        let good = result(12)
        let bad = result(9, missedAt: [0, 1, 2])
        #expect(scale.next(60, good, complete: true, passScore: 90) == 63)
        #expect(scale.next(60, bad, complete: true, passScore: 90) == 60)
        #expect(scale.next(60, good, complete: false, passScore: 90) == 60)
        #expect(scale.next(84, good, complete: true, passScore: 90) == 88)
        #expect(scale.next(88, good, complete: true, passScore: 90) == 88)
        #expect(scale.next(96, good, complete: true, passScore: 90) == 96)
    }

    @Test func stepsWalkTheMetronomeMarksThroughBothAnchors() {
        let scale = TempoScale(target: 88, startBpm: Ladder().startBpm)
        #expect(scale.slow == 60)
        let walk = Array(sequence(first: scale.slow) { b in scale.up(b).flatMap { $0 <= 88 ? $0 : nil } })
        #expect(walk == [60, 63, 66, 69, 72, 76, 80, 84, 88])
        #expect(scale.max == 106)
        #expect(scale.stops.last == 104)
        #expect(scale.up(104) == nil)
        #expect(scale.stops.first == 40)
        #expect(scale.down(40) == nil)
        #expect(scale.up(53) == 54)
        #expect(scale.down(53) == 52)
        #expect(scale.down(Int((88 * 1.03).rounded())) == 88)
        let odd = TempoScale(target: 90, startBpm: 60)
        #expect(odd.up(88) == 90)
        #expect(odd.up(90) == 92)
        #expect(scale.percent(60) == 68)
        #expect(odd.percent(89) == 98)
        #expect(odd.percent(90) == 100)
    }

    @Test func aPieceMarkedSlowerThanTheSlowAnchorOpensAtItsMarkedTempo() {
        let scale = TempoScale(target: 50, startBpm: 60)
        #expect(scale.slow == 50)
        #expect(scale.target == 50)
        #expect(scale.max == 60)
        #expect(scale.up(50) == 52)
        #expect(scale.stops.last == 60)
        #expect(scale.next(50, result(12), complete: true, passScore: 90) == 50)
        #expect(TempoScale(target: 88, startBpm: 65).up(63) == 65)
    }

    @Test func ladderFromSlowReachesTheMarkedTempoExactly() {
        let good = result(12)
        for target in 30...200 {
            let scale = TempoScale(target: target, startBpm: 60)
            let seen = Array(sequence(first: scale.slow) { b in
                let n = scale.next(b, good, complete: true, passScore: 90)
                return n != b ? n : nil
            })
            #expect(seen.last == target)
            #expect(seen.allSatisfy { $0 <= target })
        }
    }

    @Test func holdAccuracyDefaultsToNullAndPassesThroughScorer() {
        let scorer = PassScorer(score, .both, nil, timed: true)
        for _ in 0..<12 { scorer.hit(0) }
        #expect(scorer.result().holdAccuracy == nil)
        let withHold = scorer.result(holdAccuracy: 83)
        #expect(withHold.holdAccuracy == 83)
        #expect(withHold.overall == 100)
    }

    @Test func strictAndRelaxedTimingTolerancesScaleRhythmCredit() {
        let strict = PassScorer(score, .both, nil, timed: true, fullCreditMs: TimingTolerance.strict.fullCreditMs, toleranceMs: TimingTolerance.strict.toleranceMs)
        for _ in 0..<12 { strict.hit(75) }
        #expect(strict.result().rhythm == 50)
        let relaxed = PassScorer(score, .both, nil, timed: true, fullCreditMs: TimingTolerance.relaxed.fullCreditMs, toleranceMs: TimingTolerance.relaxed.toleranceMs)
        for _ in 0..<12 { relaxed.hit(75) }
        #expect(relaxed.result().rhythm == 100)
    }

    @Test func aRepeatedStepIsCountedOnceWhenItPasses() {
        let s = PassScorer(score, .both, nil, timed: false)
        // A step passed with a timing mistake: its hits, plus one wrong.
        s.wrong(0)
        s.hit()
        let r = s.result()
        #expect(r.hits == 1)
        #expect(r.wrongs == 1)
        #expect(r.measureErrors[0] == 1)
    }

    @Test func tieContinuationsAndGraceNotesAreNotExpected() {
        let s2 = Score(steps: [
            step(0, 0, 0.0, [ScoreNote(midi: 60, hand: .right, duration: 0.5)]),
            step(1, 0, 0.25, [ScoreNote(midi: 60, hand: .right, tieContinuation: true)]),
            step(2, 0, 0.5, [ScoreNote(midi: 62, hand: .right, grace: true), ScoreNote(midi: 64, hand: .right, duration: 0.5)]),
        ], endTime: 1.0)
        let s = PassScorer(s2, .both, nil, timed: true)
        s.hit(0)
        s.hit(0)
        let r = s.result()
        #expect(r.expected == 2)
        #expect(r.pitch == 100)
    }
}
