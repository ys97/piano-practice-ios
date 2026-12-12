import Foundation
import Testing
@testable import PianoPractice

/// The bundled pages run in a real web view through the app's scheme handler and `window.Android` shim.
@MainActor
@Suite(.serialized)
struct WebPageTests {
    @Test func osmdRendersABuiltInScoreAndReportsItsSteps() async throws {
        let web = ScoreWeb()
        var loaded: LoadedScore?
        var error: String?
        web.onLoaded = { loaded = $0 }
        web.onError = { error = $0 }
        let xml = String(data: AppState.bundled("scores/twinkle.musicxml")!, encoding: .utf8)!
        web.load(xml)
        #expect(await until(30) { loaded != nil || error != nil })
        #expect(error == nil)
        let score = try #require(loaded).score
        #expect(score.measureCount == 12)
        #expect(score.signatures.first == TimeSignature(beats: 4, beatType: 4))
        #expect(loaded?.quarterBpm == 90)
        // Twinkle opens on C4 in the right hand.
        #expect(score.steps.first?.notes.contains { $0.midi == 60 && $0.hand == .right } == true)
        #expect(WaitFollower(score, .both).position == 0)
    }

    @Test func robotHandsPlanAPiece() async throws {
        let hands = HandsWeb()
        let score = Score(steps: (0..<8).map { i in step(i, i / 4, Double(i) * 0.25, [ScoreNote(midi: 60 + [0, 2, 4, 5, 7, 5, 4, 2][i], hand: .right)]) },
                          endTime: 2.0, signatures: [TimeSignature(beats: 4, beatType: 4)])
        hands.load(score, secPerWhole: 2.0)
        #expect(hands.planState == .planning)
        #expect(await until(60) { hands.planState != .planning })
        #expect(hands.planState == .ready)
    }
}
