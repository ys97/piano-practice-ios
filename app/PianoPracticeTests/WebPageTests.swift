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

    /// Student MIDI numbers currently under OSMD's cursor (teacher notes left out).
    private func studentMidisUnderCursor(_ web: ScoreWeb) async throws -> [Int] {
        let js = """
        (function () {
          if (!osmd || !osmd.cursor) return [];
          const out = [];
          for (const n of osmd.cursor.NotesUnderCursor()) {
            if (n.isRest() || !n.Pitch) continue;
            try {
              if (osmd.Sheet.Instruments.indexOf(n.ParentStaffEntry.ParentStaff.ParentInstrument) !== 0) continue;
            } catch (e) {}
            const m = midiOf(n);
            if (m != null) out.push(m);
          }
          return out.sort((a, b) => a - b);
        })()
        """
        let raw = try await web.view.evaluateJavaScript(js)
        return (raw as? [Int]) ?? (raw as? [NSNumber])?.map(\.intValue) ?? []
    }

    private func studentMidis(_ step: ScoreStep) -> [Int] {
        step.notes.filter { $0.hand != .teacher }.map(\.midi).sorted()
    }

    private func loadCourse(_ web: ScoreWeb, _ file: String) async throws -> LoadedScore {
        var loaded: LoadedScore?
        var error: String?
        web.onLoaded = { loaded = $0 }
        web.onError = { error = $0 }
        let xml = try MusicXml.decode(AppState.bundled("scores/\(file)")!)
        web.load(xml)
        #expect(await until(30) { loaded != nil || error != nil })
        #expect(error == nil)
        return try #require(loaded)
    }

    /// One score page, reloaded for every 小汤2 entry: OSMD steps, teacher part, and student notes for `hand`.
    @Test func everyThompson2ScoreLoadsOnTheScorePage() async throws {
        let web = ScoreWeb()
        try await show(web.view, CGSize(width: 700, height: 300))
        defer { web.view.removeFromSuperview() }
        let index = String(data: AppState.bundled("scores/thompson2/index.json")!, encoding: .utf8)!
        for e in CourseIndex.parse(.thompson2, index) {
            let loaded = try await loadCourse(web, e.file)
            #expect(!loaded.score.steps.isEmpty, "\(e.storeKey) no steps")
            #expect(loaded.score.hasTeacher == e.teacherPart, "\(e.storeKey) teacher")
            let score = e.studentHand.map(loaded.score.withStudentHand) ?? loaded.score
            let student = score.steps.flatMap { $0.notes.filter { $0.hand != .teacher } }
            #expect(!student.isEmpty, "\(e.storeKey) no student notes")
            if let h = e.studentHand {
                #expect(student.allSatisfy { $0.hand == h }, "\(e.storeKey) hand")
            }
        }
    }

    /// Hide after load, then walk every student step: the OSMD cursor must sit on Swift's notes, not skip re.
    @Test(arguments: ["beyer/001-theme.musicxml", "thompson1/01.musicxml"])
    func hiddenTeacherKeepsCursorOnStudentStepsAfterLoad(file: String) async throws {
        let web = ScoreWeb()
        try await show(web.view, CGSize(width: 700, height: 300))
        defer { web.view.removeFromSuperview() }
        web.setTeacherVisible(true)
        let loaded = try await loadCourse(web, file)
        #expect(loaded.score.hasTeacher, "\(file) needs a teacher part")
        web.setTeacherVisible(false)
        _ = try await web.view.evaluateJavaScript("cur")
        #expect(loaded.score.hasTeacher)
        try await assertStudentCursorMatches(web, loaded.score, file: file)
        try await assertShowingTeacherKeepsPosition(web, loaded.score, file: file)
        try await assertStudentCursorMatches(web, loaded.score, file: file)
    }

    /// Hide before load: extract must still report teacher notes, and the cursor must follow student steps.
    @Test(arguments: ["beyer/001-theme.musicxml", "thompson1/01.musicxml"])
    func hiddenTeacherBeforeLoadStillExtractsTeacherAndAlignsCursor(file: String) async throws {
        let web = ScoreWeb()
        try await show(web.view, CGSize(width: 700, height: 300))
        defer { web.view.removeFromSuperview() }
        web.setTeacherVisible(false)
        try await Task.sleep(for: .milliseconds(50))
        let loaded = try await loadCourse(web, file)
        #expect(loaded.score.hasTeacher, "\(file) loaded with the teacher hidden still has teacher notes")
        try await assertStudentCursorMatches(web, loaded.score, file: file)
        try await assertShowingTeacherKeepsPosition(web, loaded.score, file: file)
        #expect(loaded.score.hasTeacher)
        try await assertStudentCursorMatches(web, loaded.score, file: file)
    }

    /// Showing the teacher part again must leave the cursor on the same student step.
    private func assertShowingTeacherKeepsPosition(_ web: ScoreWeb, _ score: Score, file: String) async throws {
        let follower = WaitFollower(score, .both)
        var pos = follower.position
        // Walk a few student steps so the check is not only at the start.
        for _ in 0..<3 {
            guard let midi = follower.remaining.sorted().first else { break }
            if case let .advanced(_, to, _)? = follower.onNoteOn(midi).last { pos = to } else { break }
        }
        web.gotoStep(pos)
        _ = try await web.view.evaluateJavaScript("cur")
        let before = try await studentMidisUnderCursor(web)
        web.setTeacherVisible(true)
        let kept = try await web.view.evaluateJavaScript("cur") as? Int
        #expect(kept == pos, "\(file) showing the teacher moved cur from \(pos) to \(kept ?? -1)")
        let after = try await studentMidisUnderCursor(web)
        #expect(after == studentMidis(score.steps[pos]), "\(file) showing the teacher moved the cursor: \(before) -> \(after)")
        #expect(after == before)
    }

    private func assertStudentCursorMatches(_ web: ScoreWeb, _ score: Score, file: String) async throws {
        let follower = WaitFollower(score, .both)
        var guardCount = 0
        var pos = follower.position
        while pos >= 0, !follower.finished, guardCount < score.steps.count + 2 {
            guardCount += 1
            web.gotoStep(pos)
            _ = try await web.view.evaluateJavaScript("cur")
            let under = try await studentMidisUnderCursor(web)
            let want = studentMidis(score.steps[pos])
            #expect(under == want, "\(file) step \(pos): cursor \(under) vs Swift \(want)")
            guard let midi = follower.remaining.sorted().first else { break }
            let events = follower.onNoteOn(midi)
            if case let .advanced(_, to, _) = events.last { pos = to }
            else if events.contains(where: { if case .finished = $0 { true } else { false } }) { break }
            else if events.contains(where: { if case .partial = $0 { true } else { false } }) { continue }
            else { break }
        }
        #expect(guardCount > 0, "\(file) had no student steps")
    }

    /// Loads 跟弹 on `key` and waits until the follower is ready.
    private func openFollow(_ state: AppState, key: String) async throws -> ScoreModel {
        let web = state.scoreWeb
        try await show(web.view, CGSize(width: 700, height: 300))
        if let sep = key.firstIndex(of: ":"), let book = Book.of(String(key[..<sep])) {
            let idx = state.course(book).firstIndex { $0.storeKey == key }!
            #expect(state.openCourse(book, idx))
        } else {
            state.setPiece(state.builtInPiece(state.builtIns.first { key.hasSuffix($0.file) }!)!)
        }
        let model = ScoreModel(state: state)
        model.attach(.dark)
        #expect(await until(30) { model.loaded != nil && model.follower != nil })
        return model
    }

    private func pageCursor(_ web: ScoreWeb) async throws -> Int {
        (try await web.view.evaluateJavaScript("cur") as? Int) ?? -1
    }

    private func play(_ model: ScoreModel, _ midi: Int, on: Int64, off: Int64? = nil) {
        model.on(.noteOn(midi: midi, velocity: 80, timeNanos: on, source: .midi))
        if let off { model.on(.noteOff(midi: midi, timeNanos: off, source: .midi)) }
    }

    /// End to end: a long note let go early, then played properly; legato; a loop pass saved.
    @Test func waitHoldThroughScoreModelOnBeyerTheme() async throws {
        let state = makeState()
        state.updateSettings {
            $0.showHands = false
            $0.checkDuration = true
            $0.teacherSound = true
        }
        let web = state.scoreWeb
        let model = try await openFollow(state, key: "beyer:beyer-001-theme")
        defer {
            model.detach()
            web.view.removeFromSuperview()
        }
        model.setBpm(120)
        let score = try #require(model.loaded?.score)
        let first = try #require(score.steps.first)
        let midi = try #require(score.expected(first, .both).sorted().first)
        #expect(try await pageCursor(web) == 0)

        // Let the opening long note go early: the mistake is shown and the cursor moves on.
        var t = HostClock.now()
        play(model, midi, on: t)
        #expect(model.status == "按住")
        t += 80_000_000
        model.on(.noteOff(midi: midi, timeNanos: t, source: .midi))
        #expect(model.status == "短了")
        #expect((model.follower?.position ?? 0) > 0)
        #expect(try await pageCursor(web) == model.follower?.cursor)

        let nextMidi = try #require(model.follower?.remaining.sorted().first)
        t = HostClock.now()
        play(model, nextMidi, on: t)
        #expect(model.follower?.holding == true)
        #expect(model.status == "按住")
        let nextStudent = try #require(model.follower?.nextStudentStep())
        let holdMs = Int((score.steps[nextStudent].time - score.steps[model.follower!.position].time) * model.msPerWhole) + 40
        #expect(await until(Double(holdMs) / 1000 + 2) { model.follower?.holding == false && (model.follower?.position ?? 0) > 0 })
        #expect(model.status != "按住", "status clears when the clock advances")
        #expect(try await pageCursor(web) == model.follower?.cursor)

        // Legato through a one-measure loop, then finish the wrap.
        model.setLoop(0, 0)
        model.loopOn = true
        #expect(await until(5) { model.follower?.position == 0 && model.follower?.holding == false })
        let loopScore = try #require(model.loaded?.score)
        var sounding: [Int] = []
        var steps = 0
        while let f = model.follower, !f.finished, model.lastResult == nil, steps < loopScore.steps.count + 4 {
            steps += 1
            if !f.holding {
                let now = HostClock.now()
                for key in f.remaining.sorted() {
                    if sounding.contains(key) {
                        model.on(.noteOff(midi: key, timeNanos: now, source: .midi))
                        sounding.removeAll { $0 == key }
                    }
                    play(model, key, on: now)
                    sounding.append(key)
                }
            }
            guard let holding = model.follower, holding.holding else { break }
            let gateMs = waitGateMs(model, loopScore)
            if gateMs > 60 {
                try await Task.sleep(for: .milliseconds(Int(gateMs - 50)))
            }
            let now = HostClock.now()
            let nextKeys: [Int]
            if let next = holding.nextStudentStep() {
                nextKeys = loopScore.expected(loopScore.steps[next], model.hands).sorted()
            } else {
                let firstLoop = loopScore.stepRange(0...0).first { !loopScore.expected(loopScore.steps[$0], model.hands).isEmpty }
                nextKeys = firstLoop.map { loopScore.expected(loopScore.steps[$0], model.hands).sorted() } ?? []
            }
            for key in sounding where nextKeys.contains(key) {
                model.on(.noteOff(midi: key, timeNanos: now, source: .midi))
            }
            sounding.removeAll { nextKeys.contains($0) }
            for key in nextKeys {
                play(model, key, on: now)
                sounding.append(key)
            }
            try await Task.sleep(for: .milliseconds(50))
            let later = HostClock.now()
            for key in sounding where !nextKeys.contains(key) {
                model.on(.noteOff(midi: key, timeNanos: later, source: .midi))
            }
            sounding.removeAll { !nextKeys.contains($0) }
        }
        #expect(await until(8) { model.lastResult != nil || model.record.attempts.isEmpty == false })
        let result = try #require(model.lastResult ?? model.record.attempts.last?.result)
        #expect(result.wrongs == 0)
        #expect(result.hits == result.expected)
        #expect(model.record.attempts.last != nil)
        #expect(try await pageCursor(web) == 0)
    }

    private func waitGateMs(_ model: ScoreModel, _ score: Score) -> Double {
        guard let f = model.follower, score.steps.indices.contains(f.position) else { return 0 }
        let t0 = score.steps[f.position].time
        if let next = f.nextStudentStep() {
            return max(1, (score.steps[next].time - t0) * model.msPerWhole)
        }
        let end = score.span(model.loop).end
        return max(1, (end - t0) * model.msPerWhole)
    }

    @Test func skipCountsEveryExpectedKeyMissedAndDoesNotAlsoCountHits() async throws {
        let state = makeState()
        state.updateSettings { $0.showHands = false; $0.checkDuration = false }
        let web = state.scoreWeb
        let model = try await openFollow(state, key: "builtin:twinkle.musicxml")
        defer {
            model.detach()
            web.view.removeFromSuperview()
        }
        let score = try #require(model.loaded?.score)
        let want = score.expected(score.steps[0], model.hands)
        if want.count > 1, let first = want.sorted().first {
            play(model, first, on: HostClock.now())
        }
        model.skip()
        // Finish the rest cleanly so a pass is saved.
        var guardCount = 0
        while let f = model.follower, !f.finished, guardCount < 200 {
            guardCount += 1
            let keys = f.remaining.sorted()
            guard !keys.isEmpty else { break }
            let now = HostClock.now()
            for midi in keys { play(model, midi, on: now) }
            for midi in keys { model.on(.noteOff(midi: midi, timeNanos: now + 10_000_000, source: .midi)) }
        }
        let result = try #require(model.lastResult ?? model.record.attempts.last?.result)
        #expect(result.misses >= want.count)
        #expect(result.hits == result.expected - want.count)
    }

    @Test func holdClockDoesNotBumpVersionWhenTickIsEmpty() async throws {
        let state = makeState()
        state.updateSettings { $0.showHands = false; $0.checkDuration = true }
        let web = state.scoreWeb
        let model = try await openFollow(state, key: "builtin:twinkle.musicxml")
        defer {
            model.detach()
            web.view.removeFromSuperview()
        }
        let keys = try #require(model.follower?.remaining.sorted())
        let now = HostClock.now()
        for midi in keys { play(model, midi, on: now) }
        #expect(model.follower?.holding == true)
        let v = model.version
        try await Task.sleep(for: .milliseconds(40))
        #expect(model.version - v <= 1, "empty ticks must not redraw the screen")
    }

    @Test func changingHoldAndToleranceAppliesFromTheNextStepWithoutRestarting() async throws {
        let state = makeState()
        state.updateSettings { $0.showHands = false; $0.checkDuration = true }
        let web = state.scoreWeb
        let model = try await openFollow(state, key: "builtin:twinkle.musicxml")
        defer {
            model.detach()
            web.view.removeFromSuperview()
        }
        model.setBpm(120)
        let keys = try #require(model.follower?.remaining.sorted())
        let now = HostClock.now()
        for midi in keys { play(model, midi, on: now) }
        #expect(model.follower?.holding == true)
        let pos = model.follower?.position
        state.updateSettings { $0.checkDuration = false }
        model.followSettingsChanged()
        #expect(model.follower?.position == pos, "the running pass is not restarted")
        #expect(model.follower?.holding == true)
        #expect(await until(4) { model.follower?.holding == false })
        let next = try #require(model.follower?.remaining.sorted())
        let later = HostClock.now()
        for midi in next { play(model, midi, on: later) }
        #expect(model.follower?.holding == false, "按足拍数 off applies from the next step")
        #expect((model.follower?.position ?? 0) > (pos ?? 0))
    }

    @Test func wrongKeyDuringAHoldDoesNotAskForAnEmptyChord() async throws {
        let state = makeState()
        state.updateSettings { $0.showHands = false; $0.checkDuration = true }
        let web = state.scoreWeb
        let model = try await openFollow(state, key: "builtin:twinkle.musicxml")
        defer {
            model.detach()
            web.view.removeFromSuperview()
        }
        let keys = try #require(model.follower?.remaining.sorted())
        let now = HostClock.now()
        for midi in keys { play(model, midi, on: now) }
        #expect(model.follower?.holding == true)
        #expect(model.follower?.remaining.isEmpty == true)
        let wrong = (keys.first ?? 60) == 61 ? 62 : 61
        play(model, wrong, on: now + 20_000_000)
        #expect(model.status.hasPrefix("错音 "))
        #expect(!model.status.contains("应弹"), "remaining is empty while holding")
        #expect(!model.status.hasSuffix(" "))
    }

    @Test func turningHoldOffDuringAHoldDoesNotReplayThatStepsAccompaniment() async throws {
        let state = makeState()
        state.updateSettings {
            $0.showHands = false
            $0.checkDuration = true
            $0.teacherSound = true
        }
        let web = state.scoreWeb
        let model = try await openFollow(state, key: "beyer:beyer-001-theme")
        defer {
            model.detach()
            web.view.removeFromSuperview()
        }
        model.setBpm(120)
        let midi = try #require(model.follower?.remaining.sorted().first)
        play(model, midi, on: HostClock.now())
        #expect(model.follower?.holding == true)
        state.updateSettings { $0.checkDuration = false }
        model.followSettingsChanged()
        #expect(await until(6) { model.follower?.holding == false })
        try await finishWaitPass(model)
        let rec = try #require(model.record.attempts.last?.recording)
        let teacherOns = rec.compactMap { e -> Int? in
            if case let .on(_, midi, _, channel) = e, channel == .teacher { return midi }
            return nil
        }
        let score = try #require(model.loaded?.score)
        let expected = playNotes(score, model.hands, nil, [.teacher]).map(\.midi)
        #expect(teacherOns.count == expected.count, "a step's accompaniment must start once")
        for m in Set(expected) {
            #expect(teacherOns.filter { $0 == m }.count == expected.filter { $0 == m }.count,
                    "teacher key \(m) must start once")
        }
    }

    @Test func loopWrapRecordsTheLegatoKeyAndFirstAccompanimentInTheNewPass() async throws {
        let state = makeState()
        state.updateSettings { $0.showHands = false; $0.checkDuration = true }
        let web = state.scoreWeb
        let model = try await openFollow(state, key: "builtin:twinkle.musicxml")
        defer {
            model.detach()
            web.view.removeFromSuperview()
        }
        model.handsChoice = .right
        model.setLoop(0, 0)
        model.loopOn = true
        #expect(await until(5) { model.follower?.position == 0 && model.loop == 0...0 })
        #expect(model.hands == .right)
        #expect(model.follower?.remaining == [60])
        model.setBpm(120)
        try await playTwinkleLoopLegato(model)
        #expect(await until(5) { model.record.attempts.count >= 1 })
        let first = try #require(model.record.attempts.first?.recording)
        let firstStudent = first.compactMap { e -> Int? in
            if case let .on(_, midi, _, channel) = e, channel == .student { return midi }
            return nil
        }
        #expect(firstStudent == [60, 60, 67, 67], "the wrap key belongs to the next pass")
        try await playTwinkleLoopLegato(model)
        #expect(await until(5) { model.record.attempts.count >= 2 })
        let second = try #require(model.record.attempts.last?.recording)
        let secondStudent = second.compactMap { e -> Int? in
            if case let .on(_, midi, _, channel) = e, channel == .student { return midi }
            return nil
        }
        #expect(secondStudent.first == 60, "回放 of the next pass needs its first note")
        #expect(second.contains { if case .cursor = $0 { true } else { false } })
        let secondOther = second.compactMap { e -> Int? in
            if case let .on(_, midi, _, channel) = e, channel == .otherHand { return midi }
            return nil
        }
        #expect(secondOther.contains(48), "the first step's accompaniment belongs in the new pass")
        let firstOther = first.compactMap { e -> Int? in
            if case let .on(_, midi, _, channel) = e, channel == .otherHand { return midi }
            return nil
        }
        #expect(firstOther.contains(48))
    }

    @Test func loopWrapWithHoldOffKeepsTheLastKeyInTheFinishedPass() async throws {
        let state = makeState()
        state.updateSettings { $0.showHands = false; $0.checkDuration = false }
        let web = state.scoreWeb
        let model = try await openFollow(state, key: "builtin:twinkle.musicxml")
        defer {
            model.detach()
            web.view.removeFromSuperview()
        }
        model.handsChoice = .right
        model.setLoop(0, 0)
        model.loopOn = true
        #expect(await until(5) { model.follower?.position == 0 && model.loop == 0...0 })
        model.setBpm(120)
        try await playTwinkleLoopHoldOff(model)
        #expect(await until(5) { model.record.attempts.count >= 1 })
        let first = try #require(model.record.attempts.first?.recording)
        let firstStudent = first.compactMap { e -> Int? in
            if case let .on(_, midi, _, channel) = e, channel == .student { return midi }
            return nil
        }
        #expect(firstStudent == [60, 60, 67, 67], "the last key of the pass belongs to the finished recording")
        try await playTwinkleLoopHoldOff(model)
        #expect(await until(5) { model.record.attempts.count >= 2 })
        let second = try #require(model.record.attempts.last?.recording)
        let secondStudent = second.compactMap { e -> Int? in
            if case let .on(_, midi, _, channel) = e, channel == .student { return midi }
            return nil
        }
        #expect(secondStudent == [60, 60, 67, 67], "the next pass must not start with the previous last key")
    }

    @Test func clockOrSkipWrapLeavesTheNewRecordingUntilTheNextKey() async throws {
        let state = makeState()
        state.updateSettings { $0.showHands = false; $0.checkDuration = true }
        let web = state.scoreWeb
        let model = try await openFollow(state, key: "builtin:twinkle.musicxml")
        defer {
            model.detach()
            web.view.removeFromSuperview()
        }
        model.handsChoice = .right
        model.setLoop(0, 0)
        model.loopOn = true
        #expect(await until(5) { model.follower?.position == 0 && model.loop == 0...0 })
        model.setBpm(120)
        try await playTwinkleLoopUntilLastHold(model)
        #expect(await until(6) { model.record.attempts.count >= 1 && model.follower?.position == 0 && model.follower?.holding == false })
        try await Task.sleep(for: .milliseconds(800))
        play(model, 60, on: HostClock.now())
        #expect(model.follower?.holding == true)
        try await finishTwinkleLoopHoldOn(model, started: true)
        #expect(await until(5) { model.record.attempts.count >= 2 })
        let afterTick = try #require(model.record.attempts.last?.recording)
        let tickFirst = afterTick.compactMap { e -> (Int64, Int)? in
            if case let .on(t, midi, _, channel) = e, channel == .student { return (t, midi) }
            return nil
        }.first
        #expect(tickFirst?.1 == 60)
        #expect((tickFirst?.0 ?? 9999) < 500, "回放 must start 300 ms before the first key, not after the pause")

        model.restart()
        model.setLoop(0, 0)
        model.loopOn = true
        #expect(await until(5) { model.follower?.position == 0 && model.loop == 0...0 })
        for _ in 0..<4 { model.skip() }
        #expect(await until(5) { model.record.attempts.count >= 3 && model.follower?.position == 0 })
        try await Task.sleep(for: .milliseconds(800))
        play(model, 60, on: HostClock.now())
        try await finishTwinkleLoopHoldOn(model, started: true)
        #expect(await until(5) { model.record.attempts.count >= 4 })
        let afterSkip = try #require(model.record.attempts.last?.recording)
        let skipFirst = afterSkip.compactMap { e -> (Int64, Int)? in
            if case let .on(t, midi, _, channel) = e, channel == .student { return (t, midi) }
            return nil
        }.first
        #expect(skipFirst?.1 == 60)
        #expect((skipFirst?.0 ?? 9999) < 500, "skip wrap must not record the pause before the next key")
    }

    @Test func elasticApartColoursTheKeptKeyAndHitsAddUp() async throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <score-partwise version="3.1">
          <part-list><score-part id="P1"><part-name>Piano</part-name></score-part></part-list>
          <part id="P1">
            <measure number="1">
              <attributes>
                <divisions>1</divisions><key><fifths>0</fifths></key>
                <time><beats>4</beats><beat-type>4</beat-type></time>
                <staves>2</staves>
                <clef number="1"><sign>G</sign><line>2</line></clef>
                <clef number="2"><sign>F</sign><line>4</line></clef>
              </attributes>
              <note><pitch><step>C</step><octave>4</octave></pitch><duration>4</duration><voice>1</voice><type>whole</type><staff>1</staff></note>
              <backup><duration>4</duration></backup>
              <note><pitch><step>C</step><octave>3</octave></pitch><duration>4</duration><voice>2</voice><type>whole</type><staff>2</staff></note>
            </measure>
            <measure number="2">
              <note><pitch><step>D</step><octave>4</octave></pitch><duration>4</duration><voice>1</voice><type>whole</type><staff>1</staff></note>
            </measure>
          </part>
        </score-partwise>
        """
        let state = makeState()
        state.updateSettings { $0.showHands = false; $0.timingTolerance = .strict }
        let imported = state.store.importScore(name: "chord", xml: xml, quarterBpm: 60)
        state.setPiece(Piece(key: imported.key, name: imported.name, xml: xml, quarterBpm: 60))
        let web = state.scoreWeb
        try await show(web.view, CGSize(width: 700, height: 300))
        let model = ScoreModel(state: state)
        model.attach(.dark)
        defer {
            model.detach()
            web.view.removeFromSuperview()
        }
        #expect(await until(30) { model.loaded != nil })
        model.followMode = .elastic
        model.setBpm(60)
        model.setActivity(.run)
        #expect(await until(5) { model.elastic != nil })
        #expect(await until(4) { model.elastic?.stalled == true })
        var t = HostClock.now()
        play(model, 60, on: t)
        model.on(.noteOff(midi: 60, timeNanos: t + 10_000_000, source: .midi))
        t += 1_000_000_000
        play(model, 48, on: t)
        #expect(model.elastic?.stalled == false)
        #expect(model.status == "没同时按")
        #expect(model.elastic?.hits == 2)
        let first = try await noteColour(web, step: 0, midi: 60)
        let second = try await noteColour(web, step: 0, midi: 48)
        #expect(first?.uppercased().contains("2F8A71") == true || first?.uppercased().contains("62B9A1") == true,
                "the first key stays coloured as played, got \(first ?? "nil")")
        #expect(second?.uppercased().contains("2F8A71") == true || second?.uppercased().contains("62B9A1") == true,
                "the last key counts as a hit, got \(second ?? "nil")")
        #expect(await until(4) { model.elastic?.stalled == true || model.elastic?.finished == true })
        play(model, 62, on: HostClock.now())
        #expect(await until(8) { model.lastResult != nil })
        let result = try #require(model.lastResult)
        #expect(result.hits == result.expected)
        #expect(result.wrongs == 1)
    }

    private func finishWaitPass(_ model: ScoreModel) async throws {
        var guardCount = 0
        while let f = model.follower, !f.finished, guardCount < 40 {
            guardCount += 1
            if f.holding {
                #expect(await until(6) { model.follower?.holding == false || model.follower?.finished == true })
                continue
            }
            let keys = f.remaining.sorted()
            guard !keys.isEmpty else { break }
            let now = HostClock.now()
            for midi in keys { play(model, midi, on: now) }
        }
        #expect(await until(5) { model.lastResult != nil || model.follower?.finished == true })
    }

    /// Right-hand twinkle measure 1: C C G G, then legato C to wrap the loop.
    private func playTwinkleLoopLegato(_ model: ScoreModel) async throws {
        let keys = [60, 60, 67, 67]
        let first = HostClock.now()
        for key in model.follower?.remaining.sorted() ?? [] { play(model, key, on: first) }
        #expect(model.follower?.holding == true, "status \(model.status) remaining \(String(describing: model.follower?.remaining))")
        for i in 1..<keys.count {
            try await Task.sleep(for: .milliseconds(450))
            let now = HostClock.now()
            if keys[i] == keys[i - 1] {
                model.on(.noteOff(midi: keys[i - 1], timeNanos: now, source: .midi))
            }
            play(model, keys[i], on: now)
            #expect(model.follower?.holding == true, "step \(i) should hold")
        }
        try await Task.sleep(for: .milliseconds(450))
        play(model, 60, on: HostClock.now())
        #expect(model.follower?.position == 0)
        #expect(model.follower?.holding == true)
    }

    /// Right-hand twinkle measure 1 with 按足拍数 off: each key advances at once.
    private func playTwinkleLoopHoldOff(_ model: ScoreModel) async throws {
        let keys = [60, 60, 67, 67]
        for (i, key) in keys.enumerated() {
            let now = HostClock.now()
            play(model, key, on: now)
            model.on(.noteOff(midi: key, timeNanos: now + 10_000_000, source: .midi))
            if i < keys.count - 1 {
                #expect(model.follower?.holding == false)
                #expect((model.follower?.position ?? -1) > 0)
            }
        }
        #expect(model.follower?.position == 0)
        #expect(model.record.attempts.isEmpty == false || model.lastResult != nil)
    }

    /// Play the first three keys of the twinkle loop and leave the last step holding.
    private func playTwinkleLoopUntilLastHold(_ model: ScoreModel) async throws {
        let keys = [60, 60, 67, 67]
        let first = HostClock.now()
        for key in model.follower?.remaining.sorted() ?? [] { play(model, key, on: first) }
        #expect(model.follower?.holding == true)
        for i in 1..<keys.count {
            try await Task.sleep(for: .milliseconds(450))
            let now = HostClock.now()
            if keys[i] == keys[i - 1] {
                model.on(.noteOff(midi: keys[i - 1], timeNanos: now, source: .midi))
            }
            play(model, keys[i], on: now)
            #expect(model.follower?.holding == true, "step \(i) should hold")
        }
    }

    private func finishTwinkleLoopHoldOn(_ model: ScoreModel, started: Bool) async throws {
        let keys = [60, 60, 67, 67]
        let from = started ? 1 : 0
        if !started {
            let first = HostClock.now()
            for key in model.follower?.remaining.sorted() ?? [] { play(model, key, on: first) }
        }
        for i in from..<keys.count {
            try await Task.sleep(for: .milliseconds(450))
            let now = HostClock.now()
            if keys[i] == keys[i - 1] {
                model.on(.noteOff(midi: keys[i - 1], timeNanos: now, source: .midi))
            }
            play(model, keys[i], on: now)
        }
        try await Task.sleep(for: .milliseconds(450))
        play(model, 60, on: HostClock.now())
    }

    private func noteColour(_ web: ScoreWeb, step: Int, midi: Int) async throws -> String? {
        let js = """
        (function () {
          for (const g of gnotes[\(step)] || []) {
            if (!g || !g.sourceNote) continue;
            if (midiOf(g.sourceNote) !== \(midi)) continue;
            const el = g.getSVGGElement && g.getSVGGElement();
            if (!el) continue;
            const head = el.querySelector(".vf-notehead path, path, ellipse") || el;
            return (head.getAttribute("fill") || head.style.fill || "").toString();
          }
          return "";
        })()
        """
        return try await web.view.evaluateJavaScript(js) as? String
    }

    private func noteTurnsGreen(_ web: ScoreWeb, step: Int, midi: Int) async -> Bool {
        for _ in 0..<40 {
            let c = ((try? await noteColour(web, step: step, midi: midi)) ?? "").uppercased()
            if c.contains("2F8A71") || c.contains("62B9A1") { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return false
    }

    @Test func earlyNextKeyKeepsTheNextStepsHoldAndItsAccompaniment() async throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <score-partwise version="3.1">
          <part-list>
            <score-part id="P1"><part-name>Student</part-name></score-part>
            <score-part id="P2"><part-name>Teacher</part-name></score-part>
          </part-list>
          <part id="P1">
            <measure number="1">
              <attributes>
                <divisions>1</divisions><key><fifths>0</fifths></key>
                <time><beats>3</beats><beat-type>4</beat-type></time>
                <clef><sign>G</sign><line>2</line></clef>
              </attributes>
              <note><pitch><step>C</step><octave>4</octave></pitch><duration>3</duration><type>half</type><dot/></note>
            </measure>
            <measure number="2">
              <note><pitch><step>D</step><octave>4</octave></pitch><duration>3</duration><type>half</type><dot/></note>
            </measure>
          </part>
          <part id="P2">
            <measure number="1">
              <attributes>
                <divisions>1</divisions><key><fifths>0</fifths></key>
                <time><beats>3</beats><beat-type>4</beat-type></time>
                <clef><sign>F</sign><line>4</line></clef>
              </attributes>
              <note><pitch><step>C</step><octave>3</octave></pitch><duration>3</duration><type>half</type><dot/></note>
            </measure>
            <measure number="2">
              <note><pitch><step>E</step><octave>3</octave></pitch><duration>3</duration><type>half</type><dot/></note>
            </measure>
          </part>
        </score-partwise>
        """
        let state = makeState()
        state.updateSettings {
            $0.showHands = false
            $0.checkDuration = true
            $0.teacherSound = true
        }
        let imported = state.store.importScore(name: "dotted", xml: xml, quarterBpm: 60)
        state.setPiece(Piece(key: imported.key, name: imported.name, xml: xml, quarterBpm: 60))
        let web = state.scoreWeb
        try await show(web.view, CGSize(width: 700, height: 300))
        let model = ScoreModel(state: state)
        model.attach(.dark)
        defer {
            model.detach()
            web.view.removeFromSuperview()
        }
        #expect(await until(30) { model.loaded != nil && model.follower != nil })
        model.setBpm(60)
        var t = HostClock.now()
        play(model, 60, on: t)
        #expect(model.follower?.holding == true)
        t += 1_000_000_000
        play(model, 62, on: t)
        #expect(model.status == "按住")
        #expect(model.follower?.position == 1)
        #expect(model.follower?.holding == true, "the next step's hold must survive the short")
        try await Task.sleep(for: .milliseconds(200))
        #expect(model.follower?.holding == true, "the next hold is not cancelled")
        #expect(await until(5) { model.follower?.finished == true || model.follower?.holding == false })
        try await finishWaitPass(model)
        let rec = try #require(model.record.attempts.last?.recording)
        let teacherOns = rec.compactMap { e -> (Int64, Int)? in
            if case let .on(time, midi, _, channel) = e, channel == .teacher { return (time, midi) }
            return nil
        }
        #expect(teacherOns.contains { $0.1 == 52 }, "the next step's teacher note must still sound")
        let nextTeacher = teacherOns.first { $0.1 == 52 }
        let nextOff = rec.compactMap { e -> Int64? in
            if case let .off(time, midi, channel) = e, channel == .teacher, midi == 52 { return time }
            return nil
        }.first
        #expect((nextOff ?? 0) > (nextTeacher?.0 ?? 0) + 200, "accompaniment of the next step is not cut")
    }

    @Test func holdOffApartStaysUntilAFreshPressAndAccompanimentPlays() async throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <score-partwise version="3.1">
          <part-list>
            <score-part id="P1"><part-name>Student</part-name></score-part>
            <score-part id="P2"><part-name>Teacher</part-name></score-part>
          </part-list>
          <part id="P1">
            <measure number="1">
              <attributes>
                <divisions>1</divisions><key><fifths>0</fifths></key>
                <time><beats>4</beats><beat-type>4</beat-type></time>
                <clef><sign>G</sign><line>2</line></clef>
              </attributes>
              <note><pitch><step>C</step><octave>4</octave></pitch><duration>4</duration><type>whole</type></note>
              <note><chord/><pitch><step>E</step><octave>4</octave></pitch><duration>4</duration><type>whole</type></note>
            </measure>
            <measure number="2">
              <note><pitch><step>G</step><octave>4</octave></pitch><duration>4</duration><type>whole</type></note>
            </measure>
          </part>
          <part id="P2">
            <measure number="1">
              <attributes>
                <divisions>1</divisions><key><fifths>0</fifths></key>
                <time><beats>4</beats><beat-type>4</beat-type></time>
                <clef><sign>F</sign><line>4</line></clef>
              </attributes>
              <note><pitch><step>C</step><octave>3</octave></pitch><duration>4</duration><type>whole</type></note>
            </measure>
            <measure number="2">
              <note><pitch><step>G</step><octave>2</octave></pitch><duration>4</duration><type>whole</type></note>
            </measure>
          </part>
        </score-partwise>
        """
        let state = makeState()
        state.updateSettings {
            $0.showHands = false
            $0.checkDuration = false
            $0.teacherSound = true
        }
        let imported = state.store.importScore(name: "apart-off", xml: xml, quarterBpm: 60)
        state.setPiece(Piece(key: imported.key, name: imported.name, xml: xml, quarterBpm: 60))
        let web = state.scoreWeb
        try await show(web.view, CGSize(width: 700, height: 300))
        let model = ScoreModel(state: state)
        model.attach(.dark)
        defer {
            model.detach()
            web.view.removeFromSuperview()
        }
        #expect(await until(30) { model.loaded != nil && model.follower != nil })
        var t = HostClock.now()
        play(model, 60, on: t)
        t += 300_000_000
        play(model, 64, on: t)
        #expect(model.status == "没同时按")
        #expect(model.follower?.holding == false)
        #expect(model.follower?.position == 0)
        model.on(.noteOff(midi: 60, timeNanos: t + 10_000_000, source: .midi))
        model.on(.noteOff(midi: 64, timeNanos: t + 10_000_000, source: .midi))
        play(model, 60, on: t + 20_000_000)
        play(model, 64, on: t + 30_000_000)
        #expect(model.follower?.position == 1)
        play(model, 67, on: t + 50_000_000)
        #expect(await until(5) { model.lastResult != nil })
        let rec = try #require(model.record.attempts.last?.recording)
        let teacherOns = rec.compactMap { e -> Int? in
            if case let .on(_, midi, _, channel) = e, channel == .teacher { return midi }
            return nil
        }
        #expect(teacherOns.contains(48), "按足拍数 off: a passed step still plays accompaniment")
    }

    @Test func loopShortAndApartLastStepRecordsBothPasses() async throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <score-partwise version="3.1">
          <part-list><score-part id="P1"><part-name>Piano</part-name></score-part></part-list>
          <part id="P1">
            <measure number="1">
              <attributes>
                <divisions>1</divisions><key><fifths>0</fifths></key>
                <time><beats>4</beats><beat-type>4</beat-type></time>
                <clef><sign>G</sign><line>2</line></clef>
              </attributes>
              <note><pitch><step>C</step><octave>4</octave></pitch><duration>2</duration><type>half</type></note>
              <note><pitch><step>D</step><octave>4</octave></pitch><duration>2</duration><type>half</type></note>
            </measure>
            <measure number="2">
              <note><pitch><step>E</step><octave>4</octave></pitch><duration>4</duration><type>whole</type></note>
            </measure>
          </part>
        </score-partwise>
        """
        let state = makeState()
        state.updateSettings { $0.showHands = false; $0.checkDuration = true }
        let imported = state.store.importScore(name: "loop-short", xml: xml, quarterBpm: 60)
        state.setPiece(Piece(key: imported.key, name: imported.name, xml: xml, quarterBpm: 60))
        let web = state.scoreWeb
        try await show(web.view, CGSize(width: 700, height: 300))
        let model = ScoreModel(state: state)
        model.attach(.dark)
        defer {
            model.detach()
            web.view.removeFromSuperview()
        }
        #expect(await until(30) { model.loaded != nil && model.follower != nil })
        model.setLoop(0, 0)
        model.loopOn = true
        #expect(await until(5) { model.loop == 0...0 && model.follower?.position == 0 })
        model.setBpm(60)

        var t = HostClock.now()
        play(model, 60, on: t)
        #expect(await until(5) { model.follower?.holding == false && model.follower?.position == 1 })
        t = HostClock.now()
        play(model, 62, on: t)
        t += 80_000_000
        model.on(.noteOff(midi: 62, timeNanos: t, source: .midi))
        #expect(await until(5) { model.record.attempts.count >= 1 && model.follower?.position == 0 })
        let first = try #require(model.record.attempts.first?.recording)
        #expect(first.contains { if case let .on(_, midi, _, channel) = $0 { midi == 62 && channel == .student } else { false } })

        t = HostClock.now()
        play(model, 60, on: t)
        #expect(model.follower?.holding == true)
        #expect(await until(5) { model.follower?.holding == false && model.follower?.position == 1 })
        t = HostClock.now()
        play(model, 62, on: t)
        #expect(await until(5) { model.follower?.holding == false })
        play(model, 60, on: HostClock.now())
        #expect(await until(5) { model.record.attempts.count >= 2 })
        let second = try #require(model.record.attempts.last?.recording)
        let secondStudent = second.compactMap { e -> Int? in
            if case let .on(_, midi, _, channel) = e, channel == .student { return midi }
            return nil
        }
        #expect(secondStudent.first == 60, "the wrap key belongs to the new pass")
    }

    @Test func apartTimingMistakeKeepsPlayedColourAndTheRedTag() async throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <score-partwise version="3.1">
          <part-list><score-part id="P1"><part-name>Piano</part-name></score-part></part-list>
          <part id="P1">
            <measure number="1">
              <attributes>
                <divisions>1</divisions><key><fifths>0</fifths></key>
                <time><beats>4</beats><beat-type>4</beat-type></time>
                <clef><sign>G</sign><line>2</line></clef>
              </attributes>
              <note><pitch><step>C</step><octave>4</octave></pitch><duration>4</duration><type>whole</type></note>
              <note><chord/><pitch><step>E</step><octave>4</octave></pitch><duration>4</duration><type>whole</type></note>
            </measure>
            <measure number="2">
              <note><pitch><step>G</step><octave>4</octave></pitch><duration>4</duration><type>whole</type></note>
            </measure>
          </part>
        </score-partwise>
        """
        let state = makeState()
        state.updateSettings { $0.showHands = false; $0.checkDuration = true }
        let imported = state.store.importScore(name: "apart-colour", xml: xml, quarterBpm: 60)
        state.setPiece(Piece(key: imported.key, name: imported.name, xml: xml, quarterBpm: 60))
        let web = state.scoreWeb
        try await show(web.view, CGSize(width: 700, height: 300))
        let model = ScoreModel(state: state)
        model.attach(.dark)
        defer {
            model.detach()
            web.view.removeFromSuperview()
        }
        #expect(await until(30) { model.loaded != nil && model.follower != nil })
        var t = HostClock.now()
        play(model, 60, on: t)
        t += 300_000_000
        play(model, 64, on: t)
        #expect(model.status == "没同时按")
        #expect(model.follower?.holding == false)
        #expect(model.follower?.position == 0)
        let c60 = try await noteColour(web, step: 0, midi: 60)
        let c64 = try await noteColour(web, step: 0, midi: 64)
        #expect(c60?.uppercased().contains("2F8A71") == true || c60?.uppercased().contains("62B9A1") == true,
                "played notes stay coloured as played, got \(c60 ?? "nil")")
        #expect(c64?.uppercased().contains("2F8A71") == true || c64?.uppercased().contains("62B9A1") == true,
                "played notes stay coloured as played, got \(c64 ?? "nil")")
        model.on(.noteOff(midi: 60, timeNanos: t + 10_000_000, source: .midi))
        model.on(.noteOff(midi: 64, timeNanos: t + 10_000_000, source: .midi))
        play(model, 60, on: t + 20_000_000)
        play(model, 64, on: t + 30_000_000)
        #expect(model.follower?.holding == true)
        try await finishWaitPass(model)
        let result = try #require(model.lastResult ?? model.record.attempts.last?.result)
        #expect(result.hits == result.expected)
        #expect(result.wrongs == 1)
    }

    @Test func apartThenEarlyNextKeyCutsTheOldAccompanimentAndKeepsTheNextHold() async throws {
        try await apartThenHoldEndsEarly(cutByNextKey: true)
    }

    @Test func apartThenEarlyReleaseCutsTheOldAccompanimentAndKeepsTheNextHold() async throws {
        try await apartThenHoldEndsEarly(cutByNextKey: false)
    }

    /// Chord lands apart and stays; a fresh simultaneous press holds; the hold then ends before the early window.
    private func apartThenHoldEndsEarly(cutByNextKey: Bool) async throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <score-partwise version="3.1">
          <part-list>
            <score-part id="P1"><part-name>Student</part-name></score-part>
            <score-part id="P2"><part-name>Teacher</part-name></score-part>
          </part-list>
          <part id="P1">
            <measure number="1">
              <attributes>
                <divisions>1</divisions><key><fifths>0</fifths></key>
                <time><beats>3</beats><beat-type>4</beat-type></time>
                <clef><sign>G</sign><line>2</line></clef>
              </attributes>
              <note><pitch><step>C</step><octave>4</octave></pitch><duration>3</duration><type>half</type><dot/></note>
              <note><chord/><pitch><step>E</step><octave>4</octave></pitch><duration>3</duration><type>half</type><dot/></note>
            </measure>
            <measure number="2">
              <note><pitch><step>D</step><octave>4</octave></pitch><duration>3</duration><type>half</type><dot/></note>
            </measure>
          </part>
          <part id="P2">
            <measure number="1">
              <attributes>
                <divisions>1</divisions><key><fifths>0</fifths></key>
                <time><beats>3</beats><beat-type>4</beat-type></time>
                <clef><sign>F</sign><line>4</line></clef>
              </attributes>
              <note><pitch><step>C</step><octave>3</octave></pitch><duration>3</duration><type>half</type><dot/></note>
            </measure>
            <measure number="2">
              <note><pitch><step>E</step><octave>3</octave></pitch><duration>3</duration><type>half</type><dot/></note>
            </measure>
          </part>
        </score-partwise>
        """
        let state = makeState()
        state.updateSettings {
            $0.showHands = false
            $0.checkDuration = true
            $0.teacherSound = true
        }
        let imported = state.store.importScore(name: cutByNextKey ? "apart-early-key" : "apart-early-off", xml: xml, quarterBpm: 60)
        state.setPiece(Piece(key: imported.key, name: imported.name, xml: xml, quarterBpm: 60))
        let web = state.scoreWeb
        try await show(web.view, CGSize(width: 700, height: 300))
        let model = ScoreModel(state: state)
        model.attach(.dark)
        defer {
            model.detach()
            web.view.removeFromSuperview()
        }
        #expect(await until(30) { model.loaded != nil && model.follower != nil })
        model.setBpm(60)
        var t = HostClock.now()
        play(model, 60, on: t)
        t += 300_000_000
        play(model, 64, on: t)
        #expect(model.status == "没同时按")
        #expect(model.follower?.holding == false)
        #expect(model.follower?.position == 0)
        model.on(.noteOff(midi: 60, timeNanos: t + 10_000_000, source: .midi))
        model.on(.noteOff(midi: 64, timeNanos: t + 10_000_000, source: .midi))
        play(model, 60, on: t + 20_000_000)
        play(model, 64, on: t + 30_000_000)
        #expect(model.follower?.holding == true)
        t += 80_000_000
        if cutByNextKey {
            play(model, 62, on: t)
        } else {
            model.on(.noteOff(midi: 60, timeNanos: t, source: .midi))
            play(model, 62, on: t + 20_000_000)
        }
        #expect(model.follower?.position == 1)
        #expect(model.follower?.holding == true, "the next step's hold must survive")
        try await Task.sleep(for: .milliseconds(200))
        #expect(model.follower?.holding == true, "the next hold is not cancelled")
        #expect(await until(5) { model.follower?.finished == true || model.follower?.holding == false })
        try await finishWaitPass(model)
        let rec = try #require(model.record.attempts.last?.recording)
        let firstOn = rec.compactMap { e -> Int64? in
            if case let .on(time, midi, _, channel) = e, channel == .teacher, midi == 48 { return time }
            return nil
        }.first
        let firstOff = rec.compactMap { e -> Int64? in
            if case let .off(time, midi, channel) = e, channel == .teacher, midi == 48 { return time }
            return nil
        }.first
        #expect(firstOn != nil, "the retried step started its accompaniment")
        #expect((firstOff ?? 9_999) < (firstOn ?? 0) + 800, "old accompaniment is cut in the recording")
        let nextOn = rec.compactMap { e -> Int64? in
            if case let .on(time, midi, _, channel) = e, channel == .teacher, midi == 52 { return time }
            return nil
        }.first
        let nextOff = rec.compactMap { e -> Int64? in
            if case let .off(time, midi, channel) = e, channel == .teacher, midi == 52 { return time }
            return nil
        }.first
        #expect(nextOn != nil, "the next step's teacher note must still sound")
        #expect((nextOff ?? 0) > (nextOn ?? 0) + 200, "accompaniment of the next step is not cut")
    }

    @Test func skipDoesNotPaintTheSkippedMiddleOrLastStepGreen() async throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <score-partwise version="3.1">
          <part-list><score-part id="P1"><part-name>Piano</part-name></score-part></part-list>
          <part id="P1">
            <measure number="1">
              <attributes>
                <divisions>1</divisions><key><fifths>0</fifths></key>
                <time><beats>4</beats><beat-type>4</beat-type></time>
                <clef><sign>G</sign><line>2</line></clef>
              </attributes>
              <note><pitch><step>C</step><octave>4</octave></pitch><duration>4</duration><type>whole</type></note>
            </measure>
            <measure number="2">
              <note><pitch><step>D</step><octave>4</octave></pitch><duration>4</duration><type>whole</type></note>
            </measure>
            <measure number="3">
              <note><pitch><step>E</step><octave>4</octave></pitch><duration>4</duration><type>whole</type></note>
            </measure>
            <measure number="4">
              <note><pitch><step>F</step><octave>4</octave></pitch><duration>4</duration><type>whole</type></note>
            </measure>
          </part>
        </score-partwise>
        """
        let state = makeState()
        state.updateSettings { $0.showHands = false; $0.checkDuration = false }
        let imported = state.store.importScore(name: "skip-colour", xml: xml, quarterBpm: 60)
        state.setPiece(Piece(key: imported.key, name: imported.name, xml: xml, quarterBpm: 60))
        let web = state.scoreWeb
        try await show(web.view, CGSize(width: 700, height: 300))
        let model = ScoreModel(state: state)
        model.attach(.dark)
        defer {
            model.detach()
            web.view.removeFromSuperview()
        }
        #expect(await until(30) { model.loaded != nil && model.follower != nil })
        play(model, 60, on: HostClock.now())
        #expect(model.follower?.position == 1)
        #expect(await noteTurnsGreen(web, step: 0, midi: 60), "a step passed by a key keeps its colour")
        model.skip()
        #expect(model.follower?.position == 2)
        try await Task.sleep(for: .milliseconds(80))
        let skippedMiddle = try await noteColour(web, step: 1, midi: 62)
        #expect(skippedMiddle?.isEmpty == false, "skipped middle colour must be readable, got \(skippedMiddle ?? "nil")")
        #expect(skippedMiddle?.uppercased().contains("2F8A71") != true && skippedMiddle?.uppercased().contains("62B9A1") != true,
                "a skipped middle step must not be coloured as correct, got \(skippedMiddle ?? "nil")")
        play(model, 64, on: HostClock.now())
        #expect(model.follower?.position == 3)
        #expect(await noteTurnsGreen(web, step: 2, midi: 64), "a step passed by a key keeps its colour")
        model.skip()
        #expect(await until(5) { model.lastResult != nil || model.follower?.finished == true })
        try await Task.sleep(for: .milliseconds(80))
        let skippedLast = try await noteColour(web, step: 3, midi: 65)
        #expect(skippedLast?.isEmpty == false, "skipped last colour must be readable, got \(skippedLast ?? "nil")")
        #expect(skippedLast?.uppercased().contains("2F8A71") != true && skippedLast?.uppercased().contains("62B9A1") != true,
                "a skipped last step must not be coloured as correct, got \(skippedLast ?? "nil")")
        let result = try #require(model.lastResult ?? model.record.attempts.last?.result)
        #expect(result.misses >= 2)
    }

    @Test func missedChordKeyAfterAnApartLoopStepDoesNotWrap() async throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <score-partwise version="3.1">
          <part-list><score-part id="P1"><part-name>Piano</part-name></score-part></part-list>
          <part id="P1">
            <measure number="1">
              <attributes>
                <divisions>1</divisions><key><fifths>0</fifths></key>
                <time><beats>4</beats><beat-type>4</beat-type></time>
                <clef><sign>G</sign><line>2</line></clef>
              </attributes>
              <note><pitch><step>C</step><octave>4</octave></pitch><duration>2</duration><type>half</type></note>
              <note><pitch><step>D</step><octave>4</octave></pitch><duration>2</duration><type>half</type></note>
              <note><chord/><pitch><step>F</step><octave>4</octave></pitch><duration>2</duration><type>half</type></note>
            </measure>
            <measure number="2">
              <note><pitch><step>E</step><octave>4</octave></pitch><duration>4</duration><type>whole</type></note>
            </measure>
          </part>
        </score-partwise>
        """
        let state = makeState()
        state.updateSettings { $0.showHands = false; $0.checkDuration = true }
        let imported = state.store.importScore(name: "loop-late", xml: xml, quarterBpm: 60)
        state.setPiece(Piece(key: imported.key, name: imported.name, xml: xml, quarterBpm: 60))
        let web = state.scoreWeb
        try await show(web.view, CGSize(width: 700, height: 300))
        let model = ScoreModel(state: state)
        model.attach(.dark)
        defer {
            model.detach()
            web.view.removeFromSuperview()
        }
        #expect(await until(30) { model.loaded != nil && model.follower != nil })
        model.setLoop(0, 0)
        model.loopOn = true
        #expect(await until(5) { model.loop == 0...0 && model.follower?.position == 0 })
        model.setBpm(60)
        var t = HostClock.now()
        play(model, 60, on: t)
        #expect(await until(5) { model.follower?.holding == false && model.follower?.position == 1 })
        t = HostClock.now()
        play(model, 62, on: t)
        model.on(.noteOff(midi: 62, timeNanos: t + 20_000_000, source: .midi))
        play(model, 65, on: t + 300_000_000)
        #expect(model.status == "没同时按")
        #expect(model.follower?.position == 1)
        #expect(model.record.attempts.isEmpty)
        play(model, 62, on: t + 340_000_000)
        #expect(model.follower?.position == 1)
        #expect(model.status.hasPrefix("错音") == false)
        play(model, 65, on: t + 350_000_000)
        #expect(model.follower?.holding == true)
        #expect(await until(5) { model.record.attempts.count >= 1 && model.follower?.position == 0 })
        t = HostClock.now()
        play(model, 60, on: t)
        #expect(model.follower?.holding == true)
        #expect(await until(5) { model.follower?.holding == false && model.follower?.position == 1 })
        t = HostClock.now()
        play(model, 62, on: t)
        play(model, 65, on: t + 20_000_000)
        #expect(await until(5) { model.record.attempts.count >= 2 })
        let second = try #require(model.record.attempts.last?.recording)
        let secondStudent = second.compactMap { e -> Int? in
            if case let .on(_, midi, _, channel) = e, channel == .student { return midi }
            return nil
        }
        #expect(secondStudent.first == 60, "the wrap starts the new pass on the first step")
    }

    /// Tap the printed measure number and return the index `measureAtPoint` reports.
    private func tapPrintedNumber(_ web: ScoreWeb, _ printed: String) async throws -> Int {
        let found = try await web.view.evaluateJavaScript("""
        (function () {
          const el = [...document.querySelectorAll('.osmd-measure-number')].find((n) => (n.textContent || '').trim() === '\(printed)');
          if (!el) return false;
          el.scrollIntoView({ block: 'center', inline: 'center' });
          return true;
        })()
        """) as? Bool
        #expect(found == true, "printed \(printed) is on the page")
        try await Task.sleep(for: .milliseconds(30))
        let mapped = try await web.view.evaluateJavaScript("""
        (function () {
          const el = [...document.querySelectorAll('.osmd-measure-number')].find((n) => (n.textContent || '').trim() === '\(printed)');
          if (!el) return -1;
          const r = el.getBoundingClientRect();
          return measureAtPoint(r.left + r.width / 2, r.top + r.height / 2);
        })()
        """) as? Int
        return mapped ?? -1
    }

    private func printedIndex(_ web: ScoreWeb, _ printed: Int) async throws -> Int {
        let idx = try await web.view.evaluateJavaScript("""
        (function () {
          const measures = osmd.Sheet.SourceMeasures || [];
          for (let i = 0; i < measures.length; i++) {
            const n = measures[i].getPrintedMeasureNumber ? measures[i].getPrintedMeasureNumber() : measures[i].MeasureNumber;
            if (n === \(printed)) return i;
          }
          return -1;
        })()
        """) as? Int
        return idx ?? -1
    }

    @Test func printedMeasureNumbersSelectTheirOwnMeasure() async throws {
        let web = ScoreWeb()
        try await show(web.view, CGSize(width: 700, height: 300))
        defer { web.view.removeFromSuperview() }
        _ = try await loadCourse(web, "twinkle.musicxml")
        let plain = try await printedIndex(web, 3)
        #expect(plain == 2)
        #expect(try await tapPrintedNumber(web, "3") == plain)

        _ = try await loadCourse(web, "beyer/067.musicxml")
        let pickup = try await printedIndex(web, 3)
        #expect(pickup == 3, "Beyer 67 prints the XML number, and the pickup is index 0")
        #expect(try await tapPrintedNumber(web, "3") == pickup)
        #expect(try await tapPrintedNumber(web, "1") == 1)
        let extra = try await web.view.evaluateJavaScript("measureIndexFromId('osmd-m3x-0')") as? Int
        #expect(extra == 3)
    }

    @Test func printedMeasureNumbersStillHitWhenZoomed() async throws {
        let web = ScoreWeb()
        try await show(web.view, CGSize(width: 700, height: 300))
        defer { web.view.removeFromSuperview() }
        _ = try await loadCourse(web, "beyer/067.musicxml")
        web.setZoom(1.4)
        try await Task.sleep(for: .milliseconds(200))
        #expect(try await tapPrintedNumber(web, "3") == 3)
    }

    /// The page reports each measure's printed number: Beyer 67 is its pickup (0) and then 1…17.
    @Test func pagesReportPrintedMeasureNumbers() async throws {
        let web = ScoreWeb()
        try await show(web.view, CGSize(width: 700, height: 300))
        defer { web.view.removeFromSuperview() }
        let pickup = try await loadCourse(web, "beyer/067.musicxml")
        #expect(pickup.numbers.printed == Array(0...17))
        let plain = try await loadCourse(web, "twinkle.musicxml")
        #expect(plain.numbers.printed == Array(1...plain.score.measureCount))
    }

    /// Beyer 67 opens on a pickup: the counter and loop pill read the printed numbers, the pickup is 弱起
    /// and the total leaves it out. Tapping the printed 3 reads "第 3 / 17 小节" and "循环 3–3 ×".
    @Test func pickupCounterAndLoopPillShowPrintedNumbers() async throws {
        let state = makeState()
        state.updateSettings { $0.showHands = false }
        let model = try await openFollow(state, key: "beyer:beyer-067")
        defer { model.detach() }
        #expect(model.measures == 18)
        #expect(model.numbers.total(model.measures) == 17)
        #expect(model.measureNow == 0)
        #expect(model.progressText == "弱起 / 17 小节")
        #expect(model.numbers.progressSpoken(0, of: model.measures) == "弱起小节，共 17 小节")
        #expect(model.loopPillText == nil)

        let three = try await tapPrintedNumber(state.scoreWeb, "3")
        #expect(three == 3)
        model.measureTap(three)
        #expect(await until(5) { model.measureNow == 3 })
        #expect(model.progressText == "第 3 / 17 小节")
        #expect(model.loopPillText == "循环 3–3 ×")
        #expect(model.numbers.label(three) == "3", "the heat map cell under the printed 3")
        #expect(model.numbers.label(0) == "弱起")

        let five = try await tapPrintedNumber(state.scoreWeb, "5")
        #expect(five == 5)
        model.measureTap(five)
        #expect(model.loopLo == 3 && model.loopHi == 5)
        #expect(model.loopPillText == "循环 3–5 ×")
        #expect(model.numbers.span(model.loopLo, model.loopHi, dash: " – ") == "第 3 – 5 小节")
        #expect(await until(5) { model.measureNow == 3 })
        #expect(model.progressText == "第 3 / 17 小节")
    }

    /// Without a pickup the counter and pill read exactly as before: index + 1 of the measure count.
    @Test func plainCounterAndLoopPillAreUnchanged() async throws {
        let state = makeState()
        state.updateSettings { $0.showHands = false }
        let model = try await openFollow(state, key: "builtin:twinkle.musicxml")
        defer { model.detach() }
        let count = model.measures
        #expect(count > 5)
        #expect(model.numbers.total(count) == count)
        #expect(model.progressText == "第 1 / \(count) 小节")
        let three = try await tapPrintedNumber(state.scoreWeb, "3")
        #expect(three == 2)
        model.measureTap(three)
        #expect(await until(5) { model.measureNow == 2 })
        #expect(model.progressText == "第 3 / \(count) 小节")
        #expect(model.loopPillText == "循环 3–3 ×")
        model.measureTap(4)
        #expect(model.loopPillText == "循环 3–5 ×")
        #expect(model.numbers.label(0) == "1")
    }

    @Test func twoTapsSetALoopAndTheThirdTapClearsIt() async throws {
        let state = makeState()
        state.updateSettings { $0.showHands = false }
        let model = try await openFollow(state, key: "builtin:twinkle.musicxml")
        defer { model.detach() }
        model.measureTap(2)
        #expect(model.loopOn)
        #expect(model.loopLo == 2 && model.loopHi == 2)
        model.measureTap(5)
        #expect(model.loopOn)
        #expect(model.loopLo == 2 && model.loopHi == 5)
        model.measureTap(1)
        #expect(!model.loopOn)
    }

    @Test func tapAfterTheLoopSwitchStartsANewSelection() async throws {
        let state = makeState()
        state.updateSettings { $0.showHands = false }
        let model = try await openFollow(state, key: "builtin:twinkle.musicxml")
        defer { model.detach() }
        model.setLoopOn(true)
        #expect(model.loopOn)
        #expect(model.loopLo == 0 && model.loopHi == 3)
        model.measureTap(5)
        #expect(model.loopOn)
        #expect(model.loopLo == 5 && model.loopHi == 5)
    }

    @Test func tapsDuringARunningPassAreIgnored() async throws {
        let state = makeState()
        state.updateSettings { $0.showHands = false }
        let model = try await openFollow(state, key: "builtin:twinkle.musicxml")
        defer {
            model.setActivity(.idle)
            model.detach()
        }
        model.followMode = .tempo
        model.setActivity(.run)
        #expect(model.activity == .run)
        model.measureTap(4)
        #expect(model.activity == .run)
        #expect(!model.loopOn)
    }

    @Test func marksSurviveARerenderAndClearOnRestartAndOnANewPiece() async throws {
        let state = makeState()
        state.updateSettings { $0.showHands = false }
        let model = try await openFollow(state, key: "builtin:twinkle.musicxml")
        defer { model.detach() }
        let web = state.scoreWeb
        web.color(0, [60], "#C0392B")
        #expect(await marked(web, painted: true))
        _ = try await web.view.evaluateJavaScript("rerender()")
        #expect(await marked(web, painted: true))
        model.restart()
        #expect(await marked(web, painted: false))

        web.color(0, [60], "#C0392B")
        #expect(await marked(web, painted: true))
        let mary = try #require(state.builtIns.first { $0.file == "mary.musicxml" })
        state.setPiece(try #require(state.builtInPiece(mary)))
        model.pieceChanged()
        #expect(await until(30) { model.loaded != nil && state.piece?.key == "builtin:mary.musicxml" })
        let kept = try await web.view.evaluateJavaScript("colorMarks.length") as? Int
        #expect(kept == 0)
    }

    // MARK: Fitting the score's height

    /// 跟弹's score area on a landscape iPhone 18 Pro, in points.
    private static let phoneScore = CGSize(width: 662, height: 174)

    private func pageReady(_ web: ScoreWeb) async throws {
        var ready = false
        for _ in 0..<1500 where !ready {
            ready = (try? await web.view.evaluateJavaScript("typeof fitZoom")) as? String == "function"
            if !ready { try await Task.sleep(for: .milliseconds(20)) }
        }
        try #require(ready)
    }

    /// Where the cursor's system of the student's part sits, after moving the cursor to `step`:
    /// its top and bottom in the page's view, and the view's height, in CSS px.
    private func cursorSystemInView(_ web: ScoreWeb, step: Int) async throws -> (top: Double, bottom: Double, height: Double) {
        let js = """
        (function () {
          gotoStep(\(step));
          const s = cursorSpan(osmd.cursor.cursorElement.getBoundingClientRect());
          return [s.top - window.scrollY, s.bottom - window.scrollY, viewportHeight()];
        })()
        """
        let v = try #require(try await web.view.evaluateJavaScript(js) as? [NSNumber]).map(\.doubleValue)
        return (v[0], v[1], v[2])
    }

    private func tallestSystemPx(_ web: ScoreWeb) async throws -> Double {
        try #require(try await web.view.evaluateJavaScript("tallestSpan() * UNIT_PX * osmd.zoom") as? NSNumber).doubleValue
    }

    @Test func fitZoomKeepsAZoomThatFitsAndCapsOneThatDoesNot() async throws {
        let web = ScoreWeb()
        try await show(web.view, Self.phoneScore)
        defer { web.view.removeFromSuperview() }
        try await pageReady(web)
        func fit(_ want: Double, _ units: Double, _ viewport: Double) async throws -> Double {
            try #require(try await web.view.evaluateJavaScript("fitZoom(\(want), \(units), \(viewport), 6, FIT_FLOOR)") as? NSNumber).doubleValue
        }
        // A grand staff with fingering, 16 units, on a phone's 174 pt: 162 / 160 → 1.0, in 0.05 steps.
        #expect(try await fit(1.8, 16, 174) == 1.0)
        // The same on an iPad's taller page keeps all of the zoom asked for.
        #expect(try await fit(1.8, 16, 600) == 1.8)
        // A single staff, 10 units, fits a phone up to 1.6.
        #expect(try await fit(1.8, 10, 174) == 1.6)
        // A tall grand staff (Beyer 67, 23 units) fits a phone only at 0.7, whatever the zoom asked for.
        #expect(try await fit(1.8, 23, 174) == 0.7)
        #expect(try await fit(1.0, 23, 174) == 0.7)
        // Beyer with its teacher part shown, four staves (about 39 units), fits a phone at 0.4.
        #expect(try await fit(1.8, 39, 174) == 0.4)
        // Never larger than asked, never smaller than the floor (0.4).
        #expect(try await fit(1.2, 10, 174) == 1.2)
        #expect(try await fit(1.8, 60, 174) == 0.4)
        #expect(try await fit(0.6, 60, 174) == 0.4)
        // Nothing measured yet (no layout, no page height): the zoom asked for.
        #expect(try await fit(1.8, 0, 174) == 1.8)
        #expect(try await fit(1.8, 16, 0) == 1.8)
    }

    /// On a landscape phone at 180% Twinkle is drawn smaller, so each system's treble and bass staves fit
    /// the score area, and the cursor's whole system is in view at the start and in later systems.
    @Test func aZoomedGrandStaffFitsALandscapePhone() async throws {
        let web = ScoreWeb()
        try await show(web.view, Self.phoneScore)
        defer { web.view.removeFromSuperview() }
        var shown: [Double] = []
        web.onShownZoom = { shown.append($0) }
        web.setZoom(1.8)
        let loaded = try await loadCourse(web, "twinkle.musicxml")
        let z = try #require(shown.last)
        #expect(z < 1.8)
        #expect(z >= 0.6)
        #expect(web.shownZoom == z)
        #expect(try await tallestSystemPx(web) <= Self.phoneScore.height - 8)
        let steps = loaded.score.steps.count
        for step in [0, steps / 2, steps - 1] {
            let s = try await cursorSystemInView(web, step: step)
            #expect(s.top >= 0, "step \(step): the system's top is above the view (\(s.top))")
            #expect(s.bottom <= s.height, "step \(step): the system's bottom is below the view (\(s.bottom) of \(s.height))")
        }
    }

    /// A page tall enough for the zoom asked for (an iPad) draws at all of it.
    @Test func aTallPageKeepsTheFullZoom() async throws {
        let web = ScoreWeb()
        try await show(web.view, CGSize(width: 662, height: 600))
        defer { web.view.removeFromSuperview() }
        var shown: [Double] = []
        web.onShownZoom = { shown.append($0) }
        web.setZoom(1.8)
        _ = try await loadCourse(web, "twinkle.musicxml")
        #expect(shown.last == 1.8)
    }

    /// Beyer 67 prints fingering over the treble staff: the fitted system includes it, and it is in view.
    @Test func fingeringOverTheTopStaffStaysInView() async throws {
        let web = ScoreWeb()
        try await show(web.view, Self.phoneScore)
        defer { web.view.removeFromSuperview() }
        web.setZoom(1.8)
        let loaded = try await loadCourse(web, "beyer/067.musicxml")
        // The first system's span reaches well over its top staff line: the fingering and measure numbers.
        let over = try #require(try await web.view.evaluateJavaScript("""
        (function () {
          const sys = osmd.GraphicSheet.MusicPages[0].MusicSystems[0];
          return sys.StaffLines[0].PositionAndShape.AbsolutePosition.y - systemSpans()[0].top;
        })()
        """) as? NSNumber).doubleValue
        #expect(over > 1.5, "only \(over) units over the top staff")
        #expect(try await tallestSystemPx(web) <= Self.phoneScore.height - 8)
        for step in [0, loaded.score.steps.count / 2] {
            let s = try await cursorSystemInView(web, step: step)
            #expect(s.top >= 0 && s.bottom <= s.height, "step \(step): \(s.top)…\(s.bottom) of \(s.height)")
        }
    }

    /// Beyer 3 with its teacher part shown has four staves a system. On a landscape phone at 180% the whole
    /// system, the teacher's staves included, fits the score area, and the cursor's whole system is in view.
    @Test func aSystemWithTheTeacherShownFitsALandscapePhone() async throws {
        let web = ScoreWeb()
        try await show(web.view, Self.phoneScore)
        defer { web.view.removeFromSuperview() }
        var shown: [Double] = []
        web.onShownZoom = { shown.append($0) }
        web.setTeacherVisible(true)
        web.setZoom(1.8)
        let loaded = try await loadCourse(web, "beyer/003.musicxml")
        let staves = try await web.view.evaluateJavaScript("osmd.GraphicSheet.MusicPages[0].MusicSystems[0].StaffLines.length") as? Int
        #expect(staves == 4)
        // The span reaches the teacher's bottom staff.
        let reaches = try await web.view.evaluateJavaScript("""
        (function () {
          const lines = osmd.GraphicSheet.MusicPages[0].MusicSystems[0].StaffLines;
          const last = lines[lines.length - 1];
          return systemSpans()[0].bottom >= last.PositionAndShape.AbsolutePosition.y + last.StaffHeight;
        })()
        """) as? Bool
        #expect(reaches == true)
        #expect(try #require(shown.last) < 1.8)
        #expect(try await tallestSystemPx(web) <= Self.phoneScore.height - 8)
        let steps = loaded.score.steps.count
        for step in [0, steps / 2, steps - 1] {
            let s = try await cursorSystemInView(web, step: step)
            #expect(s.top >= 0 && s.bottom <= s.height, "step \(step): \(s.top)…\(s.bottom) of \(s.height)")
        }
    }

    /// Showing the teacher part draws the score smaller so the taller system fits; hiding it again goes
    /// back to the larger size.
    @Test func togglingTheTeacherPartRefitsTheZoom() async throws {
        let web = ScoreWeb()
        try await show(web.view, Self.phoneScore)
        defer { web.view.removeFromSuperview() }
        var shown: [Double] = []
        web.onShownZoom = { shown.append($0) }
        web.setTeacherVisible(false)
        web.setZoom(1.8)
        _ = try await loadCourse(web, "beyer/003.musicxml")
        let hidden = try #require(shown.last)
        shown.removeAll()
        web.setTeacherVisible(true)
        #expect(await until(10) { !shown.isEmpty })
        let withTeacher = try #require(shown.last)
        #expect(withTeacher < hidden)
        #expect(try await tallestSystemPx(web) <= Self.phoneScore.height - 8)
        let s = try await cursorSystemInView(web, step: 0)
        #expect(s.top >= 0 && s.bottom <= s.height, "\(s.top)…\(s.bottom) of \(s.height)")
        shown.removeAll()
        web.setTeacherVisible(false)
        #expect(await until(10) { !shown.isEmpty })
        #expect(shown.last == hidden)
    }

    /// The texts the score drew (title, composer, tempo marks, fingering, …).
    private func drawnTexts(_ web: ScoreWeb) async throws -> [String] {
        try #require(try await web.view.evaluateJavaScript(
            "Array.from(document.querySelectorAll('#osmd svg text')).map(t => t.textContent)") as? [String])
    }

    /// With the page scrolled to the top: the first system's top in the view, and the top of the text
    /// `text` (nil when not drawn), in CSS px.
    private func topsAtScrollZero(_ web: ScoreWeb, text: String) async throws -> (system: Double, text: Double?) {
        let js = """
        (function () {
          window.scrollTo(0, 0);
          const host = document.getElementById("osmd");
          const origin = host.getBoundingClientRect().top + window.scrollY;
          const system = origin + systemSpans()[0].top * UNIT_PX * osmd.zoom - window.scrollY;
          const t = Array.from(document.querySelectorAll('#osmd svg text')).find(e => e.textContent === \(jsString(text)));
          return [system, t ? t.getBoundingClientRect().top : -9999];
        })()
        """
        let v = try #require(try await web.view.evaluateJavaScript(js) as? [NSNumber]).map(\.doubleValue)
        return (v[0], v[1] == -9999 ? nil : v[1])
    }

    /// On a landscape phone the score's title block is not drawn: the first system starts at the top of
    /// the page, where nothing is half cut off, with its tempo mark and fingering; the fit and the cursor's
    /// line in view still hold. Beyer 3 with and without its teacher part, and 小星星.
    @Test func aHiddenTitleStartsTheScoreWithItsFirstSystem() async throws {
        let web = ScoreWeb()
        try await show(web.view, Self.phoneScore)
        defer { web.view.removeFromSuperview() }
        web.setTitleShown(false)
        web.setZoom(1.8)
        let cases: [(file: String, teacher: Bool, title: String, composer: String, mark: String?)] = [
            ("beyer/003.musicxml", true, "拜厄 第3条", "Ferdinand Beyer (Op. 101)", "Moderato"),
            ("beyer/003.musicxml", false, "拜厄 第3条", "Ferdinand Beyer (Op. 101)", "Moderato"),
            ("twinkle.musicxml", false, "Twinkle, Twinkle, Little Star", "Traditional", nil),
        ]
        for c in cases {
            web.setTeacherVisible(c.teacher)
            let loaded = try await loadCourse(web, c.file)
            let texts = try await drawnTexts(web)
            #expect(!texts.contains(c.title), "\(c.file)")
            #expect(!texts.contains(c.composer), "\(c.file)")
            if let mark = c.mark { #expect(texts.contains(mark), "\(c.file)") }
            let tops = try await topsAtScrollZero(web, text: c.mark ?? "")
            #expect(tops.system >= 0 && tops.system < 30, "\(c.file) teacher \(c.teacher): first system at \(tops.system)")
            if c.mark != nil { #expect(try #require(tops.text) >= 0, "\(c.file)") }
            #expect(try await tallestSystemPx(web) <= Self.phoneScore.height - 8, "\(c.file)")
            let steps = loaded.score.steps.count
            for step in [0, steps / 2, steps - 1] {
                let s = try await cursorSystemInView(web, step: step)
                #expect(s.top >= 0 && s.bottom <= s.height, "\(c.file) step \(step): \(s.top)…\(s.bottom) of \(s.height)")
            }
            // Back at the first step, the page is at the top again with no title above the first line.
            let first = try await cursorSystemInView(web, step: 0)
            #expect(first.top >= 0 && first.top < 30, "\(c.file): first line at \(first.top)")
        }
    }

    /// The title block is drawn by default (an iPad) and goes and comes back with setTitleShown, which
    /// re-renders the loaded score; the first system moves up when it goes.
    @Test func togglingTheTitleRerendersTheScore() async throws {
        let web = ScoreWeb()
        try await show(web.view, CGSize(width: 1000, height: 600))
        defer { web.view.removeFromSuperview() }
        web.setTeacherVisible(false)
        _ = try await loadCourse(web, "beyer/003.musicxml")
        #expect(try await drawnTexts(web).contains("拜厄 第3条"))
        #expect(try await drawnTexts(web).contains("Ferdinand Beyer (Op. 101)"))
        let withTitle = try await topsAtScrollZero(web, text: "Moderato")
        web.setTitleShown(false)
        var gone = false
        for _ in 0..<250 where !gone {
            gone = try await !drawnTexts(web).contains("拜厄 第3条")
            if !gone { try await Task.sleep(for: .milliseconds(20)) }
        }
        #expect(gone)
        #expect(try await !drawnTexts(web).contains("Ferdinand Beyer (Op. 101)"))
        let without = try await topsAtScrollZero(web, text: "Moderato")
        #expect(without.system < withTitle.system - 20, "\(without.system) vs \(withTitle.system)")
        #expect(try #require(without.text) >= 0)
        web.setTitleShown(true)
        var back = false
        for _ in 0..<250 where !back {
            back = try await drawnTexts(web).contains("拜厄 第3条")
            if !back { try await Task.sleep(for: .milliseconds(20)) }
        }
        #expect(back)
    }

    /// A single-staff piece keeps more of the zoom on a phone than a grand staff does.
    @Test func aSingleStaffKeepsMoreOfTheZoom() async throws {
        let web = ScoreWeb()
        try await show(web.view, Self.phoneScore)
        defer { web.view.removeFromSuperview() }
        var shown: [Double] = []
        web.onShownZoom = { shown.append($0) }
        web.setZoom(1.8)
        _ = try await loadCourse(web, "twinkle.musicxml")
        let grand = try #require(shown.last)
        _ = try await loadCourse(web, "beyer/prep-01.musicxml")
        let single = try #require(shown.last)
        #expect(single > grand)
        #expect(try await tallestSystemPx(web) <= Self.phoneScore.height - 8)
    }

    /// Twinkle's first note is a quarter, so `noteColour` reads the stem (`fill="none"`).
    /// The mark lives on the notehead.
    private func marked(_ web: ScoreWeb, painted: Bool) async -> Bool {
        let js = """
        (function () {
          for (const g of gnotes[0] || []) {
            if (!g || !g.sourceNote) continue;
            if (midiOf(g.sourceNote) !== 60) continue;
            const el = g.getSVGGElement && g.getSVGGElement();
            if (!el) continue;
            const head = el.querySelector(".vf-notehead path, .vf-notehead") || el;
            return (head.getAttribute("fill") || head.style.fill || "").toString();
          }
          return "";
        })()
        """
        for _ in 0..<40 {
            let c = ((try? await web.view.evaluateJavaScript(js) as? String) ?? "").uppercased()
            if !c.isEmpty && c.contains("C0392B") == painted { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return false
    }
}
