import Foundation
import Testing
import UIKit
@testable import PianoPractice

/// Puts `view` in the app's window, where the app keeps its web views. To WebKit a web view in no window is
/// a background page: its WebGL setup runs at background priority, and once a call into the page returns,
/// WebKit suspends the page's helper processes and IndexedDB with them, so a plan may never start.
@MainActor
func show(_ view: UIView, _ size: CGSize) async throws {
    var window: UIWindow?
    _ = await until {
        window = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
        return window != nil
    }
    view.frame = CGRect(origin: .zero, size: size)
    try #require(window).addSubview(view)
}

/// The bundled pages run in a real web view through the app's scheme handler and `window.Android` shim.
@MainActor
@Suite(.serialized)
struct WebPageTests {
    @Test func osmdRendersABuiltInScoreAndReportsItsSteps() async throws {
        let web = ScoreWeb()
        try await show(web.view, CGSize(width: 700, height: 300))
        defer { web.view.removeFromSuperview() }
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
        // The size of the robot-hands window on a phone.
        try await show(hands.view, CGSize(width: 300, height: 143))
        defer { hands.view.removeFromSuperview() }
        let score = Score(steps: (0..<8).map { i in step(i, i / 4, Double(i) * 0.25, [ScoreNote(midi: 60 + [0, 2, 4, 5, 7, 5, 4, 2][i], hand: .right)]) },
                          endTime: 2.0, signatures: [TimeSignature(beats: 4, beatType: 4)])
        hands.load(score, secPerWhole: 2.0)
        #expect(hands.planState == .planning)
        #expect(await until(60) { hands.planState != .planning })
        #expect(hands.planState == .ready)
    }

    /// 跟弹 sets its piece as it appears, and the same piece then arrives as a change. It must be rendered
    /// (and its robot hands planned) once, not twice.
    @Test func scorePageLoadsItsPieceOnce() async throws {
        let state = makeState()
        state.updateSettings { $0.showHands = false }
        let web = state.scoreWeb
        try await show(web.view, CGSize(width: 700, height: 300))
        defer { web.view.removeFromSuperview() }
        // Count the page's loadScore() calls, once score.js has defined it.
        var pageReady = false
        for _ in 0..<1500 where !pageReady {
            pageReady = (try? await web.view.evaluateJavaScript("typeof loadScore")) as? String == "function"
            if !pageReady { try await Task.sleep(for: .milliseconds(20)) }
        }
        try #require(pageReady)
        _ = try await web.view.evaluateJavaScript(
            "window.__loads = 0; window.__load = window.loadScore; window.loadScore = function () { window.__loads++; return window.__load(); }; 0")

        let model = ScoreModel(state: state)
        model.attach(.dark)
        defer { model.detach() }
        // What onChange(of: state.piece?.key) delivers after `attach` has set the piece.
        model.pieceChanged()
        #expect(await until(30) { model.loaded != nil })
        #expect(state.piece?.key == "builtin:twinkle.musicxml")
        let loads = try await web.view.evaluateJavaScript("window.__loads") as? Int
        #expect(loads == 1)
    }

    /// The student leaves 跟弹 while its score is still loading. The load finishes while the page is away; when
    /// the page comes back it shows that score at once, without loading it again.
    @Test func scorePageKeepsAScoreThatLoadsWhileItIsAway() async throws {
        let state = makeState()
        state.updateSettings { $0.showHands = false }
        let web = state.scoreWeb
        try await show(web.view, CGSize(width: 700, height: 300))
        defer { web.view.removeFromSuperview() }

        let model = ScoreModel(state: state)
        model.attach(.dark)
        model.pieceChanged()
        #expect(model.loaded == nil)
        model.detach()
        #expect(await until(30) { state.lastLoadedScore != nil })
        #expect(model.loaded == nil, "kept, not shown, while the page is away")

        model.attach(.dark)
        defer { model.detach() }
        model.pieceChanged()
        #expect(model.loaded?.score.measureCount == 12)
        #expect(model.follower?.position == 0)
    }
}
