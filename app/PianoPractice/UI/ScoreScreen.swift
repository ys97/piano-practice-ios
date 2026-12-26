import SwiftUI
import UniformTypeIdentifiers
import os

private let scoreLog = Logger(subsystem: "com.nimrc.piano", category: "Score")

/// How far ahead the app's own notes are handed to the player.
private let lookaheadMs = 250.0
/// Notes the app plays stop a little early so repeated notes re-strike.
private let gate = 0.92

/// 跟弹: everything the page does, outside the view so input callbacks always see current state.
@MainActor
final class ScoreModel: ObservableObject {
    enum Activity { case idle, run, demo, replay }

    let state: AppState
    @Published private(set) var loaded: LoadedScore?
    @Published var error: String?
    @Published private(set) var pieceKey: String?
    @Published var handsChoice = HandSelection.both { didSet { rebuild() } }
    @Published var loopOn = false {
        didSet {
            if !loopOn { rangeStart = nil }
            if loopOn != oldValue && !swappingScore { rebuild() }
        }
    }
    @Published private(set) var loopLo = 0
    @Published private(set) var loopHi = 0
    @Published var followMode = FollowMode.wait {
        didSet {
            jumpMeasure = nil
            rangeStart = nil
            tapRangeSet = false
            rebuild()
        }
    }
    @Published var keyHint = true
    @Published var previewHands = false { didSet { previewRobot() } }
    @Published private(set) var activity = Activity.idle
    @Published var status = ""
    @Published private(set) var wrongKey: Int?
    @Published private(set) var countIn: Int?
    @Published private(set) var lastResult: PassResult?
    @Published private(set) var passedJustNow = false
    @Published private(set) var playing: Set<Int> = []
    @Published private(set) var version = 0
    @Published private(set) var chosenPercent: Double?
    @Published private(set) var robot: HandsWeb?
    @Published private(set) var tempo: TempoFollower?
    @Published private(set) var elastic: ElasticFollower?
    private(set) var follower: WaitFollower?
    private var nextStatus: String?
    private var jumpMeasure: Int?
    /// The first measure tapped for a loop; the next tap on another measure sets the range.
    private var rangeStart: Int?
    /// True after two taps have set a range. The next tap then clears that range.
    /// A range from the loop switch is not a tap range, so the next tap starts a new selection.
    private var tapRangeSet = false
    /// Set while `setLoaded` swaps the score, so resetting `loopOn` does not rebuild mid-swap.
    private var swappingScore = false
    /// A cancelled loop leaves the cursor where it is and keeps the pass's marks.
    private var keepMarksNextRebuild = false
    private var scorer: PassScorer?
    private var recorder: Recorder?
    private var holdChecker: HoldChecker?
    private var task: Task<Void, Never>?
    private var holdTask: Task<Void, Never>?
    private var loadingXml: String?
    /// Steps whose hits have already been counted this pass.
    private var scoredSteps = Set<Int>()
    /// The held step already started its accompaniment.
    private var holdAccompanied = false
    /// Step whose 短了 / 没同时按 stays on the status line until the next step passes.
    private var timingStatusStep: Int?
    /// Skip is advancing; the skipped step was not played.
    private var skipping = false

    init(state: AppState) {
        self.state = state
    }

    // MARK: - Derived

    var piece: Piece? { state.piece }
    var oneHand: Bool { piece?.hand != nil }
    var hands: HandSelection { oneHand ? .both : handsChoice }
    var measures: Int { loaded?.score.measureCount ?? 1 }
    /// The printed measure numbers, for everything shown: a pickup bar reads 弱起 and does not count.
    var numbers: MeasureNumbers { loaded?.numbers ?? MeasureNumbers() }
    var loop: Measures? { loopOn && measures > 1 ? loopLo...loopHi : nil }
    var busy: Bool { activity != .idle }
    /// The measure the wait-mode cursor is in.
    var measureNow: Int? {
        guard followMode == .wait, let f = follower, let l = loaded else { return nil }
        return l.score.steps[safe: f.cursor]?.measure ?? (f.finished ? l.score.steps.last?.measure : nil)
    }
    /// The counter over the score in 等待, by printed number: "第 3 / 17 小节", "弱起 / 17 小节" on a pickup.
    var progressText: String? { measureNow.flatMap { measures > 1 ? numbers.progress($0, of: measures) : nil } }
    /// The loop pill, by printed number: "循环 3–5 ×".
    var loopPillText: String? { loopOn && measures > 1 ? numbers.loopPill(loopLo, loopHi) : nil }
    var record: PieceRecord { pieceKey.map(state.store.piece) ?? PieceRecord() }
    var beatUnit: Int { loaded?.score.beatUnit ?? 4 }
    var targetBpm: Int {
        let q = piece?.quarterBpm.map(Double.init) ?? loaded.flatMap { $0.quarterBpm > 0 ? $0.quarterBpm : nil } ?? 80
        return Int((q * Double(beatUnit) / 4).rounded())
    }
    var scale: TempoScale { TempoScale(target: targetBpm, startBpm: state.settings.ladder.startBpm) }
    /// Stored as percent of the marked tempo; 慢速 until the student picks a speed.
    var bpm: Int { chosenPercent.map { min(300, max(20, Int((Double(targetBpm) * $0 / 100).rounded()))) } ?? scale.slow }
    var msPerWhole: Double { 60_000 / Double(bpm) * Double(beatUnit) }

    /// 按足拍数 and 判定松紧度 apply from the next wait-mode step, without restarting the pass.
    func followSettingsChanged() {
        guard followMode == .wait, let f = follower else { return }
        let s = state.settings
        f.setHoldFullBeats(s.checkDuration)
        f.setToleranceMs(s.timingTolerance.toleranceMs)
    }

    func setBpm(_ b: Int) {
        let p = 100 * Double(b) / Double(targetBpm)
        chosenPercent = p
        if let pieceKey { state.store.setTempoPercent(pieceKey, p) }
        follower?.setMsPerWhole(msPerWhole)
    }

    func setLoop(_ lo: Int, _ hi: Int) {
        rangeStart = lo
        jumpMeasure = nil
        guard (lo, hi) != (loopLo, loopHi) else { return }
        loopLo = lo
        loopHi = hi
        if loopOn { rebuild() }
    }

    /// The loop switch, from the options sheet or the pill. Turning it off leaves the cursor
    /// where it is: cancelling a selection is not a fresh start of the piece.
    func setLoopOn(_ on: Bool) {
        if on {
            rangeStart = nil
            tapRangeSet = false
            loopOn = true
        } else if loopOn {
            let at = followMode == .wait ? (measureNow ?? loopLo) : loopLo
            cancelLoop(leaveAt: at)
        }
    }

    /// Ends the loop with the cursor on `measure`, keeping the marks already painted.
    private func cancelLoop(leaveAt measure: Int) {
        guard loopOn else { return }
        rangeStart = nil
        tapRangeSet = false
        jumpMeasure = min(max(0, measure), max(0, measures - 1))
        keepMarksNextRebuild = true
        loopOn = false
    }

    private func label(_ m: Int) -> String { midiLabel(m, state.settings.naming, preferFlat: state.settings.preferFlat) }
    private var web: ScoreWeb { state.scoreWeb }
    private var hex: [String: String] { (state.settings.appearance == .light ? Tokens.light : Tokens.dark).hex }

    // MARK: - Piece and score

    func attach(_ t: Tokens) {
        listenForLoad(onScreen: true)
        web.onMeasureTap = { [weak self] in self?.measureTap($0) }
        theme(t)
        web.setZoom(Double(state.settings.scoreZoom) / 100)
        if state.piece == nil { state.setPiece(state.loadSavedPiece() ?? state.builtIns.first.flatMap(state.builtInPiece)!) }
        pieceChanged()
        syncRobot()
    }

    func detach() {
        cancelHoldClock()
        setActivity(.idle)
        // The model outlives the page; the hands and their planning do not.
        robot = nil
        listenForLoad(onScreen: false)
        web.onMeasureTap = { _ in }
    }

    /// Where the page's load results go. A score can finish loading after the page has gone: its result must
    /// still be kept, or the page would find it still loading when it comes back, and wait for it for good.
    private func listenForLoad(onScreen: Bool) {
        web.onLoaded = { [weak self] l in
            guard let self else { return }
            loadingXml = nil
            state.scoreLoaded(l)
            // Off screen it is only kept, and shown by `attach`: showing it starts a new pass, which would stop
            // whatever another page is playing.
            if onScreen { setLoaded(l) }
        }
        web.onError = { [weak self] e in
            self?.loadingXml = nil
            self?.state.scoreFailed()
            self?.error = e
        }
    }

    func theme(_ t: Tokens) {
        web.setTheme(paper: t.hex["paper"]!, ink: t.hex["music"]!, cursor: t.hex["accent"]!, cursorAlpha: t.dark ? 0.4 : 0.28,
                     wrong: t.hex["wrong"]!, missed: t.hex["missed"]!, tagBg: t.dark ? "rgba(20,20,20,.88)" : "rgba(255,255,255,.92)")
    }

    func pieceChanged() {
        guard let p = state.piece else { return }
        if p.key != pieceKey {
            pieceKey = p.key
            chosenPercent = state.store.piece(p.key).tempoPercent
            lastResult = nil
            passedJustNow = false
        }
        // The piece `attach` sets also arrives as a change: it is already loading.
        if p.xml == loadingXml { return }
        if let cached = state.loadScoreIfNeeded(p.xml) {
            if loaded == nil { setLoaded(cached) }
        } else {
            loadingXml = p.xml
            loaded = nil
            rebuild()
        }
    }

    private func setLoaded(_ raw: LoadedScore) {
        var l = raw
        // One-hand pieces (index.json "hand") play every student note with that hand.
        if let h = piece?.hand { l.score = l.score.withStudentHand(h) }
        loaded = l
        error = nil
        // The loop belongs to the piece that was open; the next one starts without one.
        swappingScore = true
        loopOn = false
        swappingScore = false
        loopLo = 0
        loopHi = min(3, l.score.measureCount - 1)
        jumpMeasure = nil
        rangeStart = nil
        tapRangeSet = false
        keepMarksNextRebuild = false
        loadRobot()
        rebuild()
    }

    // The robot hands, created only while they are wanted: the page and its planning cost memory and CPU.
    func syncRobot() {
        if state.settings.showHands {
            if robot == nil {
                robot = HandsWeb()
                loadRobot()
            }
        } else {
            robot = nil
        }
    }

    // Planned at the target tempo; slower demos play the same motion slower.
    func loadRobot() {
        guard let robot, let l = loaded else { return }
        robot.load(l.score, secPerWhole: 60 / Double(targetBpm) * Double(beatUnit))
    }

    private func previewRobot() {
        guard let robot, previewHands, followMode == .wait, activity == .idle,
              let pos = follower?.position, let step = loaded?.score.steps[safe: pos] else { return }
        robot.seek(step.time)
    }

    // MARK: - Follower

    /// A fresh pass: what Android rebuilds whenever the score, hands, loop, mode or restart changes.
    func rebuild() {
        let l = loaded
        // A jump is for this rebuild only; later rebuilds go back to the range start.
        let jm = jumpMeasure
        jumpMeasure = nil
        cancelHoldClock()
        scoredSteps.removeAll()
        holdAccompanied = false
        timingStatusStep = nil
        follower = l.map { l in
            let s = state.settings
            let wf = WaitFollower(l.score, hands, loop: loop, toleranceMs: s.timingTolerance.toleranceMs, holdFullBeats: s.checkDuration, msPerWhole: msPerWhole)
            if let jump = jm, loop.map({ $0.contains(jump) }) ?? true {
                var guardCount = 0
                while !wf.finished, l.score.steps[wf.position].measure < jump, guardCount < l.score.steps.count {
                    guardCount += 1
                    let prev = wf.position
                    _ = wf.skip()
                    if wf.position <= prev { break }
                }
            }
            return wf
        }
        setActivity(.idle)
        tempo = nil
        elastic = nil
        if keepMarksNextRebuild {
            keepMarksNextRebuild = false
        } else {
            web.clearMarks()
        }
        wrongKey = nil
        newWaitPass()
        guard let f = follower else {
            version += 1
            return
        }
        if f.position >= 0 { web.gotoStep(f.position) }
        let hint = switch followMode {
        case .wait: "弹出光标处的音"
        case .elastic: "按「开始」进入弹性跟弹"
        case .tempo: "按「开始」后先数一小节预备拍"
        }
        status = nextStatus ?? (f.finished ? "所选的手在这段没有音符" : hint)
        nextStatus = nil
        version += 1
        previewRobot()
    }

    func restart(from measure: Int? = nil) {
        jumpMeasure = measure
        rebuild()
    }

    private func newWaitPass() {
        guard let l = loaded else { return }
        scorer = followMode == .wait ? PassScorer(l.score, hands, loop, timed: false) : nil
        recorder = nil
        holdChecker = nil
        scoredSteps.removeAll()
        holdAccompanied = false
        timingStatusStep = nil
    }

    /// A wait-mode pass starts 300 ms before the first key, with the cursor already on `step`.
    private func beginWaitRecording(_ nanos: Int64, step: Int, midi: Int?, velocity: Int) {
        let r = Recorder(nanos - 300_000_000)
        r.cursor(nanos - 300_000_000, step)
        if let midi { r.on(nanos, midi, velocity) }
        recorder = r
    }

    /// Saves the pass, applies the speed ladder and reports the result.
    private func finishPass(strictTempo: Bool, _ nanos: Int64) {
        guard let sc = scorer else { return }
        let rec = recorder?.finish(nanos)
        holdChecker?.finish(Double(nanos) / 1e6)
        let holdAcc = holdChecker?.holdAccuracy
        scorer = nil
        recorder = nil
        holdChecker = nil
        if sc.empty { return }
        let r = sc.result(holdAccuracy: holdAcc)
        lastResult = r
        var msg = "这一遍：" + resultLine(r)
        let s = state.settings
        if let k = pieceKey {
            let attempt = Attempt(at: nowMillis(), tempoMode: strictTempo, hands: hands, loop: loop, percent: scale.percent(bpm), bpm: bpm, result: r, recording: rec)
            state.store.addAttempt(k, attempt)
            if piece?.course != nil && s.pass.passes(attempt) { passedJustNow = true }
            if strictTempo && s.autoSpeedUp {
                let next = scale.next(bpm, r, complete: true, passScore: s.ladder.passScore)
                if next != bpm {
                    setBpm(next)
                    msg += "  → 速度提到 ♩=\(next)" + (next == targetBpm ? "（原速）" : "")
                } else if bpm >= targetBpm && r.overall >= s.ladder.passScore {
                    msg += "  ✓ 已达原速"
                }
            }
        }
        status = msg
    }

    /// Wait mode: the other hand and the teacher part for a completed step.
    private func accompanyWait(_ from: Int, _ to: Int?, _ nanos: Int64) {
        guard let l = loaded else { return }
        let mix = state.settings.mix
        for n in waitAccompaniment(l.score, hands, loop, from: from, to: to, msPerWhole: msPerWhole) {
            guard let vel = mix.velocity(n.channel) else { continue }
            let on = nanos + Int64(n.delayMs * 1e6)
            let off = on + Int64(n.durationMs * gate * 1e6)
            state.player.note(n.midi, vel, on: on, off: off)
            recorder?.on(on, n.midi, vel, n.channel)
            recorder?.off(off, n.midi, n.channel)
        }
    }

    private func scoreStepOnce(_ step: Int) {
        guard scoredSteps.insert(step).inserted, let f = follower else { return }
        for _ in f.expected(step) { scorer?.hit() }
    }

    private func stopHoldTask() {
        holdTask?.cancel()
        holdTask = nil
    }

    private func cancelHoldClock() {
        stopHoldTask()
        follower?.cancelHold()
    }

    private func startHoldClock() {
        stopHoldTask()
        holdTask = Task { [weak self] in
            while let self, await self.frame() {
                guard let f = self.follower, f.holding else { return }
                let now = HostClock.now()
                let events = f.tick(at: Double(now) / 1e6)
                if !events.isEmpty {
                    for e in events { self.onFollow(e, nil, now, 0) }
                }
            }
        }
    }

    /// Stops the sounding accompaniment. Leaves a hold the follower has already started on the next step.
    private func haltAccompaniment(_ nanos: Int64) {
        state.player.stopAll()
        recorder?.cutAppNotes(nanos)
        stopHoldTask()
    }

    private var timingStatusVisible: Bool { status == "短了" || status == "没同时按" }

    private func onFollow(_ r: FollowEvent, _ midi: Int?, _ nanos: Int64, _ velocity: Int, wrapKeyToNewPass: Bool = false) {
        guard let f = follower else { return }
        let hit = hex["correct"]!
        switch r {
        case let .partial(step, _):
            if let midi { web.color(step, [midi], hit) }
            wrongKey = nil
            if status.hasPrefix("错音") { status = "" }
        case let .holding(step):
            web.color(step, f.expected(step), hit)
            web.untag(step, "wrong")
            accompanyHold(step, nanos)
            holdAccompanied = true
            timingStatusStep = nil
            status = "按住"
            startHoldClock()
            wrongKey = nil
        case .cut:
            haltAccompaniment(nanos)
            holdAccompanied = false
        case let .advanced(from, to, wrapped):
            if !skipping { web.color(from, f.expected(from), hit) }
            web.untag(from, "wrong")
            scoreStepOnce(from)
            // A hold already started this step's accompaniment; a later setting change must not play it again.
            if !holdAccompanied && follower?.holdFullBeats != true { accompanyWait(from, wrapped ? nil : to, nanos) }
            holdAccompanied = false
            web.gotoStep(to)
            if !wrapped { recorder?.cursor(nanos, to) }
            stopHoldTask()
            if follower?.holding == true { startHoldClock() }
            if f.gateLocked {
                // A broken hold gate blocks later keys; keep 短了 visible until it is re-held.
                status = "短了"
            } else if timingStatusStep == from {
                // Keep 短了 / 没同时按 until the next step passes.
            } else if timingStatusVisible {
                timingStatusStep = nil
                status = ""
            } else {
                status = ""
            }
            if wrapped {
                finishPass(strictTempo: false, nanos)
                newWaitPass()
                scoredSteps.removeAll()
                web.clearMarks()
                // Early-window wrap key, or an early wrap key after a short, starts the new pass.
                if wrapKeyToNewPass {
                    beginWaitRecording(nanos, step: to, midi: midi, velocity: velocity)
                }
                status += "\n从\(numbers.phrase(loop?.lowerBound ?? 0))再来一遍"
            }
            wrongKey = nil
        case let .walked(step):
            web.gotoStep(step)
            recorder?.cursor(nanos, step)
        case let .wrong(step, m):
            web.color(step, f.expected(step), hex["wrong"]!)
            web.tag(step, "wrong", "✗" + label(m))
            scorer?.wrong(step)
            wrongKey = m
            let want = f.remaining.sorted().map(label).joined(separator: " ")
            status = want.isEmpty ? "错音 \(label(m))" : "错音 \(label(m))，应弹 \(want)"
        case let .apart(step):
            web.color(step, f.expected(step), hit)
            web.tag(step, "wrong", "没同时按")
            scorer?.wrong(step)
            status = "没同时按"
            timingStatusStep = step
            wrongKey = nil
        case let .short(step, m):
            web.color(step, f.expected(step), hit)
            web.tag(step, "wrong", "短了")
            scorer?.wrong(step)
            status = "短了"
            timingStatusStep = step
            wrongKey = m
        case let .spanShort(step, m):
            web.tag(step, "wrong", "短了")
            scorer?.wrong(step)
            status = "短了"
            timingStatusStep = step
            wrongKey = m
        case let .finished(from):
            if !skipping { web.color(from, f.expected(from), hit) }
            web.untag(from, "wrong")
            scoreStepOnce(from)
            if !holdAccompanied && follower?.holdFullBeats != true { accompanyWait(from, nil, nanos) }
            holdAccompanied = false
            stopHoldTask()
            finishPass(strictTempo: false, nanos)
            wrongKey = nil
        case .ignored: break
        }
        version += 1
        previewRobot()
    }

    /// Wait-mode accompaniment for the step whose hold just began, through to the next student step.
    private func accompanyHold(_ from: Int, _ nanos: Int64) {
        guard let l = loaded, let f = follower else { return }
        accompanyWait(from, f.nextStudentStep(), nanos)
    }

    func skip() {
        guard let f = follower else { return }
        cancelHoldClock()
        if !f.finished {
            let step = f.position
            scorer?.missed(step, f.expected(step).count)
            scoredSteps.insert(step)
        }
        skipping = true
        onFollow(f.skip(), nil, HostClock.now(), 0)
        skipping = false
    }

    func hardSpot() {
        let same = record.attempts.filter { $0.hands == hands }
        let m = hardestMeasure((same.isEmpty ? record.attempts : same).map(\.result.measureErrors))
        guard let m else {
            status = "最近几遍没有错音和漏弹，换个地方练吧"
            return
        }
        nextStatus = "练难点：最近几遍\(numbers.phrase(m))错得最多，已设成循环"
        jumpMeasure = nil
        loopLo = m
        loopHi = m
        rangeStart = m
        tapRangeSet = false
        if loopOn { rebuild() } else { loopOn = true }
    }

    // MARK: - Measure taps

    /// Tap a measure: the first tap picks the start, the second one loops the span between them.
    /// Any tap once a range is set clears it. The first tap puts the cursor on that measure;
    /// completing a range starts at its first measure regardless of tap order, so the loop
    /// always plays from the beginning. Selection stays silent.
    func measureTap(_ raw: Int) {
        // 等待 stays idle, so its taps still land. A running 按速度 or 弹性 pass does not.
        guard loaded != nil, measures > 1, activity == .idle else { return }
        let m = min(max(0, measures - 1), max(0, raw))
        status = ""
        nextStatus = ""
        if tapRangeSet && loopOn && loopLo < loopHi {
            cancelLoop(leaveAt: m)
            return
        }
        if let a = rangeStart {
            if a == m {
                rangeStart = nil
                if loopOn {
                    cancelLoop(leaveAt: m)
                } else {
                    jumpMeasure = m
                    rebuild()
                }
                return
            }
            let lo = min(a, m), hi = max(a, m)
            rangeStart = lo
            // No jump here: the range's own start is where the loop should begin,
            // whichever endpoint was tapped first.
            setLoop(lo, hi)
            tapRangeSet = lo < hi
            if !loopOn { loopOn = true }
            return
        }
        // First tap selects that single measure right away: the heatmap outlines it and the
        // cursor sits on it, so the picked measure is always visible before the second tap.
        rangeStart = m
        tapRangeSet = false
        loopLo = m
        loopHi = m
        jumpMeasure = m
        if loopOn { rebuild() } else { loopOn = true }
    }

    // MARK: - Activities

    /// Stopping anything silences the app's notes and the metronome.
    func setActivity(_ a: Activity, replay: [RecEvent]? = nil) {
        task?.cancel()
        task = nil
        cancelHoldClock()
        activity = a
        switch a {
        case .idle:
            state.audio.stopMetronome()
            state.player.stopAll()
            robot?.stop()
            countIn = nil
            holdChecker = nil
            playing = []
        case .run:
            passedJustNow = false
            task = Task { await (followMode == .elastic ? runElastic() : runTempo()) }
        case .demo:
            task = Task { await runDemo() }
        case .replay:
            if let replay { task = Task { await runReplay(replay) } }
        }
    }

    private func frame() async -> Bool {
        try? await Task.sleep(for: .milliseconds(8))
        return !Task.isCancelled
    }

    private func passOver(_ nanos: Int64) {
        finishPass(strictTempo: followMode == .tempo, nanos)
        if loop != nil { setActivity(.run) } else { setActivity(.idle) }
    }

    private func runElastic() async {
        guard let l = loaded else { return }
        let score = l.score, s = state.settings, mpw = msPerWhole
        web.clearMarks()
        holdChecker = s.checkDuration ? HoldChecker(score, hands, region: loop, msPerWhole: mpw) : nil
        let ef = ElasticFollower(score, hands, region: loop, msPerWhole: mpw, toleranceMs: s.timingTolerance.toleranceMs)
        elastic = ef
        tempo = nil
        scorer = PassScorer(score, hands, loop, timed: true, fullCreditMs: s.timingTolerance.fullCreditMs, toleranceMs: s.timingTolerance.toleranceMs)
        let start = HostClock.now()
        recorder = Recorder(start)
        let queue = NoteQueue(playNotes(score, hands, loop, autoChannels))
        var last = start
        var announcedStall = false
        if let first = score.stepsIn(loop).first?.index {
            web.gotoStep(first)
            recorder?.cursor(start, first)
        }
        status = "弹性跟弹中…"
        while await frame() {
            let now = HostClock.now()
            let dt = min(0.25, max(0, Double(now - last) / 1e6 / mpw))
            last = now
            let events = ef.advanceBy(dt)
            for n in queue.due(ef.virtualElapsed) {
                guard let vel = s.mix.velocity(n.channel) else { continue }
                let off = now + Int64(n.duration * mpw * gate * 1e6)
                state.player.note(n.midi, vel, on: now, off: off)
                recorder?.on(now, n.midi, vel, n.channel)
                recorder?.off(off, n.midi, n.channel)
            }
            for case let .moved(step) in events {
                web.gotoStep(step)
                recorder?.cursor(now, step)
            }
            if ef.stalled {
                if !announcedStall && wrongKey == nil {
                    status = "等待你弹出当前音…"
                    announcedStall = true
                }
            } else {
                announcedStall = false
            }
            version += 1
            if ef.finished {
                passOver(now)
                return
            }
        }
    }

    // Strict tempo: the metronome's audio clock drives the cursor and the accompaniment.
    private func runTempo() async {
        guard let l = loaded else { return }
        let score = l.score, s = state.settings, mpw = msPerWhole, audio = state.audio
        web.clearMarks()
        holdChecker = s.checkDuration ? HoldChecker(score, hands, region: loop, msPerWhole: mpw) : nil
        let tf = TempoFollower(score, hands, region: loop, msPerWhole: mpw, toleranceMs: s.timingTolerance.toleranceMs)
        tempo = tf
        elastic = nil
        scorer = PassScorer(score, hands, loop, timed: true, fullCreditMs: s.timingTolerance.fullCreditMs, toleranceMs: s.timingTolerance.toleranceMs)
        recorder = nil
        let count = score.beatsIn(score.firstMeasure(loop))
        let downbeats = score.downbeats(loop)
        let queue = NoteQueue(playNotes(score, hands, loop, autoChannels))
        audio.startMetronome(bpm: Double(bpm), beatsPerBar: count, accent: true) { b in b < count ? b == 0 : downbeats.contains(b - Int64(count)) }
        // Put the cursor on the first step before the count-in, so the score scrolls to the
        // same readable position as 等待 and 弹性 while the count-in runs.
        if let first = score.stepsIn(loop).first?.index { web.gotoStep(first) }
        let unit = Double(score.beatUnit)
        func beatOf(_ whole: Double) -> Double { Double(count) + whole * unit }
        let missed = hex["missed"]!
        while await frame() {
            let now = HostClock.now()
            guard let pos = audio.beatPositionAt(now) else { continue }
            if recorder == nil { recorder = Recorder(audio.nanosAtBeat(Double(count)) ?? now) }
            let beats = pos - Double(count)
            let elapsed = beats / unit
            for n in queue.due(elapsed + lookaheadMs / mpw) {
                guard let vel = s.mix.velocity(n.channel), let on = audio.nanosAtBeat(beatOf(n.time)),
                      let off = audio.nanosAtBeat(beatOf(n.time + n.duration * gate)) else { continue }
                state.player.note(n.midi, vel, on: on, off: off)
                recorder?.on(on, n.midi, vel, n.channel)
                recorder?.off(off, n.midi, n.channel)
            }
            if beats < 0 {
                countIn = max(1, Int((-beats).rounded(.up)))
                continue
            }
            countIn = nil
            for e in tf.advanceTo(elapsed) {
                switch e {
                case let .moved(step):
                    web.gotoStep(step)
                    recorder?.cursor(now, step)
                case let .missed(step, midis):
                    web.color(step, midis, missed)
                    web.tag(step, "missed", "漏弹" + midis.sorted().map(label).joined())
                    scorer?.missed(step, midis.count)
                default: break
                }
            }
            version += 1
            if tf.finished {
                audio.stopMetronome()
                passOver(now)
                return
            }
        }
    }

    // 示范: plays the region at the current tempo, the chosen hands at full volume, the rest at their mix.
    private func runDemo() async {
        guard let l = loaded else { return }
        let score = l.score, mix = state.settings.mix, mpw = msPerWhole
        let all = playNotes(score, hands, loop, Set(Channel.allCases))
        let queue = NoteQueue(all)
        let steps = score.stepsIn(loop)
        let span = score.span(loop)
        let length = span.end - span.start
        let t0 = HostClock.now() + 300_000_000
        func nanos(_ whole: Double) -> Int64 { t0 + Int64(whole * mpw * 1e6) }
        web.clearMarks()
        status = "示范中（每分钟 \(bpm) 拍）"
        var cursor = -1
        robot?.play(fromWhole: span.start, msPerWhole: mpw, startNanos: t0)
        // However the demo ends, the hands go back to its start.
        defer { robot?.seek(span.start) }
        while await frame() {
            let elapsed = Double(HostClock.now() - t0) / 1e6 / mpw
            for n in queue.due(elapsed + lookaheadMs / mpw) {
                guard let vel = mix.velocity(n.channel) else { continue }
                state.player.note(n.midi, vel, on: nanos(n.time), off: nanos(n.time + n.duration * gate))
            }
            if let i = steps.lastIndex(where: { $0.time - span.start <= elapsed }), steps[i].index != cursor {
                cursor = steps[i].index
                web.gotoStep(cursor)
            }
            let lit = Set(all.filter { $0.channel != .teacher && elapsed >= $0.time && elapsed < $0.time + $0.duration * gate }.map(\.midi))
            if lit != playing { playing = lit }
            if elapsed * mpw > length * mpw + 400 {
                playing = []
                status = "示范结束"
                rebuild()
                return
            }
        }
    }

    // 回放: a recorded pass, with the cursor where it was.
    private func runReplay(_ events: [RecEvent]) async {
        let notes = Replay(events.filter { if case .cursor = $0 { false } else { true } })
        let cursors = Replay(events.filter { if case .cursor = $0 { true } else { false } })
        let lights = Replay(events.filter {
            switch $0 {
            case let .on(_, _, _, c): c == .student
            case let .off(_, _, c): c == .student
            case .cursor: false
            }
        })
        var lit = Set<Int>()
        let mix = state.settings.mix
        let t0 = HostClock.now() + 300_000_000
        web.clearMarks()
        status = "回放中"
        while await frame() {
            let elapsedMs = (HostClock.now() - t0) / 1_000_000
            for e in notes.due(elapsedMs + Int64(lookaheadMs)) {
                let at = t0 + e.timeMs * 1_000_000
                switch e {
                case let .on(_, midi, velocity, channel):
                    guard let vel = channel == .student ? velocity : mix.velocity(channel, base: velocity) else { continue }
                    state.player.on(midi, vel, at)
                case let .off(_, midi, _):
                    state.player.off(midi, at)
                case .cursor: break
                }
            }
            if case let .cursor(_, step)? = cursors.due(elapsedMs).last { web.gotoStep(step) }
            for e in lights.due(elapsedMs) {
                if case let .on(_, m, _, _) = e { lit.insert(m) } else if case let .off(_, m, _) = e { lit.remove(m) }
            }
            if lit != playing { playing = lit }
            if notes.done && cursors.done && elapsedMs > notes.durationMs + 500 {
                playing = []
                status = "回放结束"
                rebuild()
                return
            }
        }
    }

    // MARK: - Input

    func on(_ e: InputEvent) {
        guard let l = loaded, activity != .demo, activity != .replay else { return }
        let s = state.settings
        switch e {
        case let .noteOff(midi, time, _):
            recorder?.off(time, midi)
            if followMode == .wait, activity != .demo, activity != .replay, let f = follower {
                let events = f.onNoteOff(midi, at: Double(time) / 1e6)
                for e in events { onFollow(e, midi, time, 0) }
            } else if followMode == .elastic {
                elastic?.onNoteOff(midi)
            }
            if activity == .run && followMode != .wait, let early = holdChecker?.onNoteOff(midi, Double(time) / 1e6) {
                status = "长音松早了 \(label(early.midi))"
                version += 1
            }
            return
        case .pedal:
            return
        case let .noteOn(midi, velocity, time, _):
            if followMode != .wait {
                guard activity == .run else { return }
                let events: [TempoEvent]
                if followMode == .tempo {
                    guard let tf = tempo else { return }
                    let count = l.score.beatsIn(l.score.firstMeasure(loop))
                    guard let pos = state.audio.beatPositionAt(time) else { return }
                    let beats = pos - Double(count)
                    if beats < -0.5 { return }
                    recorder?.on(time, midi, velocity)
                    events = tf.onNoteOn(midi, beats / Double(l.score.beatUnit)).map { [$0] } ?? []
                } else {
                    guard let ef = elastic else { return }
                    recorder?.on(time, midi, velocity)
                    events = ef.onNoteOn(midi, at: Double(time) / 1e6)
                }
                for event in events {
                    switch event {
                    case let .hit(step, m, dev):
                        web.color(step, [m], hex["correct"]!)
                        scorer?.hit(dev)
                        holdChecker?.onNoteOn(step, m, Double(time) / 1e6)
                        wrongKey = nil
                        status = "\(label(m)) " + (abs(dev) <= s.timingTolerance.fullCreditMs ? "准" : dev < 0 ? "快 \(Int(abs(dev).rounded())) ms" : "慢 \(Int(dev.rounded())) ms")
                    case let .wrong(step, m):
                        web.tag(step, "wrong", "✗" + label(m))
                        scorer?.wrong(step)
                        wrongKey = m
                        status = "错音 \(label(m))"
                    case let .apart(step):
                        web.tag(step, "wrong", "没同时按")
                        scorer?.wrong(step)
                        status = "没同时按"
                    default: break
                    }
                }
                version += 1
                return
            }
            guard let f = follower else { return }
            let startPos = f.position
            let finishedBefore = f.finished
            let holdingBefore = f.holding
            let events = f.onNoteOn(midi, at: Double(time) / 1e6)
            let wrapping = events.contains { if case .advanced(_, _, true) = $0 { true } else { false } }
            // Early-window wrap key, or an early wrap key after a short, belongs to the new pass.
            let wrapKeyToNewPass = wrapping && holdingBefore
            if !wrapKeyToNewPass {
                let ignored = events.count == 1 && events[0] == .ignored
                if recorder == nil && !finishedBefore && !ignored {
                    beginWaitRecording(time, step: startPos, midi: nil, velocity: 0)
                }
                if !ignored || recorder != nil { recorder?.on(time, midi, velocity) }
            }
            for e in events { onFollow(e, midi, time, velocity, wrapKeyToNewPass: wrapKeyToNewPass) }
        }
    }

    // MARK: - Files

    func importFile(_ url: URL) {
        do {
            let xml = try MusicXml.decode(readPicked(url))
            let imported = state.store.importScore(name: url.lastPathComponent, xml: xml)
            state.setPiece(Piece(key: imported.key, name: imported.name, xml: xml, quarterBpm: imported.quarterBpm))
        } catch {
            scoreLog.error("import of \(url.lastPathComponent, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
            self.error = "这个文件打不开。请选 MusicXML 乐谱（.musicxml、.xml 或 .mxl）。"
        }
    }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}

struct ScoreScreen: View {
    @ObservedObject var state: AppState
    @ObservedObject var model: ScoreModel
    @State private var showPieces = false
    @State private var showOptions = false
    @State private var showHistory = false
    @State private var picking = false
    @Environment(\.tokens) private var t
    @Environment(\.compact) private var compact
    @Environment(\.horizontalSizeClass) private var width

    var body: some View {
        let m = model
        let _ = m.version
        let s = state.settings
        let f = m.follower
        let expected: Set<Int> = m.followMode == .wait && m.activity == .idle && f.map { !$0.finished } == true ? f!.remaining : []
        let all = m.loaded?.score.steps.flatMap { $0.notes.filter { $0.hand != .teacher }.map(\.midi) } ?? []
        let low = all.isEmpty ? 36 : min(48, all.min()! / 12 * 12)
        let high = all.isEmpty ? 84 : max(84, (all.max()! / 12 + 1) * 12)
        var marks: [Int: Color] = [:]
        var glyphs: [Int: String] = [:]
        if m.keyHint { for x in expected { marks[x] = t.accent.opacity(0.55); glyphs[x] = "•" } }
        for x in m.playing { marks[x] = t.correct.opacity(0.6) }
        if let w = m.wrongKey { marks[w] = t.wrong; glyphs[w] = "✗" }
        let showRobot = m.activity == .demo || (m.previewHands && m.followMode == .wait && m.activity == .idle)

        return VStack(spacing: 0) {
            statusRow
            // The score stays sharp: no glass over it, ever.
            GeometryReader { geo in
                ZStack(alignment: .topLeading) {
                    WebViewHost(view: state.scoreWeb.view)
                        .clipShape(.rect(cornerRadius: 22))
                        .padding(.horizontal, 4)
                        .accessibilityElement(children: .contain)
                        .accessibilityLabel("乐谱")
                        .accessibilityValue(m.loaded == nil ? "正在加载" : "共 \(m.numbers.total(m.measures)) 小节")
                        .accessibilityIdentifier("score_web")
                    if let robot = m.robot {
                        RobotHandsWindow(robot: robot, shown: showRobot, place: s.handsPlace, area: geo.size) { p in state.updateSettings { $0.handsPlace = p } }
                    }
                }
            }
            Keyboard(state: state, low: low, high: high, marks: marks, height: 120, glyphs: glyphs)
        }
        .onAppear {
            // A landscape phone has no room for the score's own title; the top bar names the piece.
            state.scoreWeb.setTitleShown(!compact)
            m.attach(t)
        }
        .onDisappear { m.detach() }
        .onChangeCompat(of: state.piece?.key) { _ in m.pieceChanged() }
        .onChangeCompat(of: t) { nt in m.theme(nt) }
        .onChangeCompat(of: s.scoreZoom) { z in state.scoreWeb.setZoom(Double(z) / 100) }
        .onChangeCompat(of: s.showHands) { _ in m.syncRobot() }
        .onChangeCompat(of: s.teacherShown) { v in state.scoreWeb.setTeacherVisible(v) }
        .onChangeCompat(of: compact) { c in state.scoreWeb.setTitleShown(!c) }
        .onChangeCompat(of: s.checkDuration) { _ in m.followSettingsChanged() }
        .onChangeCompat(of: s.timingTolerance) { _ in m.followSettingsChanged() }
        .onInput(state.input) { model.on($0) }
        .apply { withToolbar($0) }
        .sheet(isPresented: $showPieces) { piecesSheet }
        .sheet(isPresented: $showOptions) { optionsSheet }
        .sheet(isPresented: $showHistory) {
            HistorySheet(attempts: m.record.attempts, measures: m.measures, numbers: m.numbers, pieceName: m.piece?.name ?? "practice") { a in
                showHistory = false
                m.setActivity(.replay, replay: a.recording)
            }
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.xml, UTType(filenameExtension: "musicxml") ?? .xml, UTType(filenameExtension: "mxl") ?? .data, .data]) { r in
            if case let .success(url) = r { m.importFile(url) }
        }
    }

    // Fixed height: a status that changes must not resize the score, which would re-render it and drop the marks.
    private var statusRow: some View {
        let m = model
        let (text, mark): (String, Mark) =
            if let e = m.error { (e, .wrong) }
            else if m.loaded == nil { ("正在加载乐谱…", .info) }
            else if m.wrongKey != nil { (m.status, .wrong) }
            else if m.status == "没同时按" || m.status == "短了" { (m.status, .wrong) }
            else if m.status.hasPrefix("长音松早了") { (m.status, .missed) }
            else if m.status.hasPrefix("这一遍") || m.status.contains(" 准") { (m.status, .correct) }
            else { (m.status, .info) }
        let shown = m.lastResult ?? m.record.attempts.last?.result
        let nextCourse = m.piece?.course.flatMap { c in m.passedJustNow && c.index + 1 < state.course(c.book).count ? c : nil }
        return HStack(spacing: 16) {
            if m.oneHand {
                Text(m.piece?.hand == .left ? "左手曲" : "右手曲").font(size: 16).foregroundStyle(t.secondary)
            } else {
                // Left, both, right: in the order the hands sit on the keyboard.
                let order: [HandSelection] = [.left, .both, .right]
                Segments("练哪只手", order.map(\.zh), selected: order.firstIndex(of: m.hands), enabled: !m.busy) { m.handsChoice = order[$0] }
                    .accessibilityIdentifier("score_hands")
            }
            Group {
                if let c = m.countIn {
                    Title("预备 \(c)", size: compact ? 30 : 44, color: t.accent)
                } else {
                    FeedbackLine(text: String(text.split(separator: "\n", omittingEmptySubsequences: false).first ?? ""), mark: mark, size: compact ? 18 : 24)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier("feedback_line")
            if let at = m.measureNow, let progress = m.progressText {
                // Where the cursor is: the score scrolls, this does not.
                Text(progress).font(size: compact ? 14 : 16).foregroundStyle(t.secondary).fixedSize()
                    .accessibilityLabel("进度")
                    .accessibilityValue(m.numbers.progressSpoken(at, of: m.measures))
                    .accessibilityIdentifier("score_progress")
            }
            if let pill = m.loopPillText {
                SoftButton(pill, enabled: !m.busy) { m.setLoopOn(false) }
                    .accessibilityIdentifier("loop_pill")
            }
            if let c = nextCourse, !m.busy {
                SoftButton("下一首 →") { state.openCourse(c.book, c.index + 1) }
                    .accessibilityIdentifier("next_piece_pill")
            }
            if m.followMode == .tempo, let tf = m.tempo, m.activity == .run, !compact {
                Figure(value: "\(tf.hits)", label: "✓ 命中", size: 28, color: t.correct)
                Figure(value: "\(tf.misses)", label: "○ 漏弹", size: 28, color: t.missed)
                Figure(value: "\(tf.wrongs)", label: "✗ 错音", size: 28, color: t.wrong)
            } else if m.followMode == .elastic, let ef = m.elastic, m.activity == .run, !compact {
                Figure(value: "\(ef.hits)", label: "✓ 命中", size: 28, color: t.correct)
                Figure(value: "\(ef.hesitations)", label: "⏸ 停顿", size: 28, color: t.missed)
                Figure(value: "\(ef.wrongs)", label: "✗ 错音", size: 28, color: t.wrong)
            } else if let r = shown, m.loaded != nil {
                if !compact {
                    Figure(value: "\(r.pitch)", label: "音准", size: 28)
                    if let rh = r.rhythm { Figure(value: "\(rh)", label: "节奏", size: 28) }
                }
                Figure(value: "\(r.overall)", label: "总分", size: compact ? 22 : 28, color: t.accent)
                Heatmap(errors: Array(r.measureErrors.prefix(m.measures)), loop: m.loop, numbers: m.numbers) { m.measureTap($0) }
                    .frame(maxWidth: compact ? 240 : 360)
            }
        }
        .padding(.horizontal, 8)
        .frame(height: compact ? 48 : 72)
    }

    // Only what is used while playing sits on the bar: piece, speed, demo, start / stop. The rest is in 练习选项.
    // The bar, by the system's version: the items are the same; iOS 26 and 27 add how the bar treats them.
    @ViewBuilder
    private func withToolbar(_ page: some View) -> some View {
        let m = model
        if #available(iOS 27, *) {
            page.toolbar {
                pieceItem
#if compiler(>=6.4)
                    .visibilityPriority(.high)
#endif
                if let c = m.piece?.course, !compact { courseItems(c) }
                speedItem
                // On a bar too narrow for everything, the system moves items into 更多, lowest priority first.
                if !m.busy {
                    demoItem
#if compiler(>=6.4)
                        .visibilityPriority(.low)
#endif
                }
                // The page's one main action, always in the same corner.
                mainItem
#if compiler(>=6.4)
                    .visibilityPriority(.high)
#endif
                optionsItem
                SharedToolbar(state: state)
            }
        } else if #available(iOS 26, *) {
            page.toolbar {
                pieceItem
                if let c = m.piece?.course, !compact { courseItems(c) }
                speedItem
                if !m.busy { demoItem }
                mainItem
                optionsItem
                SharedToolbar(state: state)
            }
        } else {
            page.toolbar {
                pieceItem
                if let c = m.piece?.course, !compact { courseItems(c) }
                speedItem
                if !m.busy { demoItem }
                mainItem
                optionsItem
                SharedToolbarItems(state: state)
            }
        }
    }

    private var pieceItem: some ToolbarContent {
        let m = model
        return ToolbarItem(placement: .topBarLeading) {
            Button { showPieces = true } label: {
                HStack(spacing: 6) {
                    Image(systemName: "music.note")
                    Text(m.piece?.name ?? "选曲").lineLimit(1)
                }
                // A long name is cut short before it pushes MIDI and 设置 off the bar.
                .frame(maxWidth: !compact ? 320 : width == .regular ? 170 : 110)
            }
            .disabled(m.busy)
            .accessibilityLabel("曲子")
            .accessibilityValue(m.piece?.name ?? "")
            .accessibilityIdentifier("score_piece")
        }
    }

    private func courseItems(_ c: CourseRef) -> some ToolbarContent {
        let m = model
        return ToolbarItemGroup(placement: .topBarLeading) {
            Button("上一首", systemImage: "chevron.backward") { state.openCourse(c.book, c.index - 1) }.disabled(m.busy || c.index <= 0)
            Button("下一首", systemImage: "chevron.forward") { state.openCourse(c.book, c.index + 1) }
                .disabled(m.busy || c.index + 1 >= state.course(c.book).count)
        }
    }

    private var speedItem: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) { SpeedControl(model: model) }
    }

    private var demoItem: some ToolbarContent {
        let m = model
        return ToolbarItem(placement: .topBarTrailing) {
            BarButton("示范", systemImage: "play") { m.setActivity(.demo) }
                .disabled(m.loaded == nil)
                .accessibilityIdentifier("score_demo")
        }
    }

    private var mainItem: some ToolbarContent {
        let m = model
        return ToolbarItem(placement: .topBarTrailing) {
            Button(action: mainAction) { MainActionLabel(mainTitle) }
                .glassProminentButtonStyle()
                .disabled(m.loaded == nil)
                .accessibilityIdentifier("score_main")
        }
    }

    private var optionsItem: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Button("练习选项", systemImage: "ellipsis") { showOptions = true }
                .accessibilityIdentifier("score_options")
        }
    }

    private var mainTitle: String {
        switch model.activity {
        case .demo: "停止示范"
        case .replay: "停止回放"
        case .run: "停止"
        case .idle: model.followMode == .wait ? "从头开始" : "开始"
        }
    }

    private func mainAction() {
        let m = model
        if m.busy { m.setActivity(.idle) } else if m.followMode == .wait { m.restart() } else { m.setActivity(.run) }
    }

    private var piecesSheet: some View {
        let imports = { let _ = state.store.version; return state.store.listImports() }()
        let book = model.piece?.course?.book ?? state.book
        let entries = state.course(book)
        let currentKey = state.piece?.key
        return NavigationStack {
            GeometryReader { geo in
                HStack(spacing: 0) {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 4) {
                            Text("导入的乐谱")
                                .font(.footnote).foregroundStyle(.secondary)
                                .padding(.horizontal, 14).padding(.top, 8)
                            ForEach(imports, id: \.key) { imp in
                                HStack(spacing: 4) {
                                    Button {
                                        if let xml = state.store.loadImportedXml(imp.key) {
                                            state.setPiece(Piece(key: imp.key, name: imp.name, xml: xml, quarterBpm: imp.quarterBpm))
                                        } else {
                                            scoreLog.error("imported score \(imp.key, privacy: .public) is gone")
                                            model.error = "这份乐谱已经不在了，请重新导入。"
                                        }
                                    } label: {
                                        Text(imp.name).lineLimit(1)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            .padding(.vertical, 9).padding(.horizontal, 12)
                                            .background(currentKey == imp.key ? t.accent.opacity(0.16) : Color.clear, in: RoundedRectangle(cornerRadius: 8))
                                    }
                                    .tint(.primary)
                                    .accessibilityIdentifier("piece_\(imp.key)")
                                    Button("删除", role: .destructive) { state.store.deleteImport(imp.key) }.glassButtonStyle()
                                }
                                .padding(.horizontal, 8)
                            }
                            Button { picking = true } label: {
                                Label("导入乐谱…", systemImage: "plus")
                                    .font(.subheadline)
                                    .padding(.vertical, 8).padding(.horizontal, 12)
                            }
                            .tint(.primary)
                            .padding(.horizontal, 8)
                            Text("内置曲目")
                                .font(.footnote).foregroundStyle(.secondary)
                                .padding(.horizontal, 14).padding(.top, 12)
                            ForEach(state.builtIns, id: \.file) { p in
                                Button {
                                    if let piece = state.builtInPiece(p) { state.setPiece(piece) }
                                } label: {
                                    Text(p.zh).lineLimit(1)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(.vertical, 8).padding(.horizontal, 12)
                                        .background(currentKey == "builtin:\(p.file)" ? t.accent.opacity(0.16) : Color.clear, in: RoundedRectangle(cornerRadius: 8))
                                }
                                .tint(.primary)
                                .padding(.horizontal, 8)
                                .accessibilityIdentifier("piece_\(p.file)")
                            }
                        }
                        .padding(.bottom, 16)
                    }
                    .frame(width: max(150, min(280, geo.size.width * 0.36)))

                    Divider()

                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 2) {
                                ForEach(Array(entries.enumerated()), id: \.element.storeKey) { idx, e in
                                    Button {
                                        state.openCourse(book, idx)
                                    } label: {
                                        HStack(spacing: 8) {
                                            Text("\(idx + 1)")
                                                .monospacedDigit()
                                                .font(.footnote)
                                                .foregroundStyle(.secondary)
                                                .frame(width: 24, alignment: .trailing)
                                            Text(e.label).lineLimit(1)
                                            Spacer()
                                            if e.storeKey == currentKey {
                                                Image(systemName: "checkmark").foregroundStyle(t.accent)
                                            }
                                        }
                                        .padding(.vertical, 9).padding(.horizontal, 12)
                                        .background(e.storeKey == currentKey ? t.accent.opacity(0.16) : Color.clear, in: RoundedRectangle(cornerRadius: 8))
                                    }
                                    .tint(.primary)
                                    .id(e.storeKey)
                                    .accessibilityIdentifier("course_\(e.storeKey)")
                                }
                            }
                            .padding(.horizontal, 8)
                            .padding(.bottom, 16)
                        }
                        .onAppear {
                            if let currentKey {
                                DispatchQueue.main.async { proxy.scrollTo(currentKey, anchor: .center) }
                            }
                        }
                    }
                }
            }
            .navigationTitle(book.zh)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成", systemImage: "checkmark") { showPieces = false }
                        .accessibilityIdentifier("sheet_done")
                }
            }
        }
    }

    private var optionsSheet: some View {
        let m = model
        let s = state.settings
        let hasTeacher = m.loaded?.score.hasTeacher == true
        let kbHidden = isKeyboardHidden(compact: compact, midiConnected: state.midi.state.connected != nil)
        return SheetForm(title: "练习选项") {
            Section("模式") {
                VStack(alignment: .leading) {
                    RowLabel("跟弹方式", summary: m.followMode == .wait ? "等你弹对再往下走"
                        : m.followMode == .elastic ? "按速度走，犹豫时停住等你，不判漏弹" : "跟着节拍器按速度弹，打音准和节奏分")
                    Picker("跟弹方式", selection: Binding(get: { m.followMode }, set: { m.followMode = $0 })) {
                        ForEach(FollowMode.allCases, id: \.self) { Text($0.zh).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .disabled(m.busy)
                }
                if m.followMode == .tempo {
                    Toggle(isOn: Binding(get: { s.autoSpeedUp }, set: { v in state.updateSettings { $0.autoSpeedUp = v } })) {
                        RowLabel("渐进提速", summary: "过 \(s.ladder.passScore) 分后升一档，到原速为止")
                    }
                }
                if m.followMode == .wait {
                    Button {
                        m.skip()
                        showOptions = false
                    } label: { RowLabel("跳过当前音", summary: "卡住时往下走一步，记作漏弹") }
                        .disabled(m.busy)
                }
            }
            Section("段落") {
                Toggle(isOn: Binding(get: { m.loopOn }, set: { m.setLoopOn($0) })) {
                    RowLabel("循环小节", summary: m.loopOn && m.measures > 1 ? m.numbers.span(m.loopLo, m.loopHi, dash: " – ") : nil)
                }
                .disabled(m.measures <= 1 || m.busy)
                if m.loopOn && m.measures > 1 {
                    VStack(alignment: .leading) {
                        Text("拖动选择要循环的小节").font(size: 14).foregroundStyle(.secondary)
                        RangeSlider(lower: Double(m.loopLo), upper: Double(m.loopHi), bounds: 0...Double(m.measures - 1), enabled: !m.busy) { lo, hi in
                            m.setLoop(Int(lo.rounded()), Int(hi.rounded()))
                        }
                    }
                }
                Button {
                    m.hardSpot()
                    showOptions = false
                } label: { RowLabel("练难点", summary: "把最近几遍错得最多的小节设成循环") }
                    .disabled(m.busy || m.record.attempts.isEmpty)
            }
            Section("提示") {
                Toggle(isOn: Binding(get: { m.keyHint }, set: { m.keyHint = $0 })) {
                    RowLabel("琴键提示", summary: kbHidden ? "手机连接 MIDI 键盘时已隐藏屏幕琴键" : "在屏幕琴键上标出下一个音")
                }
                .disabled(kbHidden)
                if m.robot != nil && m.followMode == .wait {
                    Toggle(isOn: Binding(get: { m.previewHands }, set: { m.previewHands = $0 })) {
                        RowLabel("看当前手型", summary: "等待模式下显示当前音的机器手位置")
                    }
                }
            }
            if hasTeacher {
                Section("老师声部") {
                    Toggle("显示", isOn: Binding(get: { s.teacherShown }, set: { v in
                        state.updateSettings { $0.teacherShown = v }
                    }))
                    VolumeRow(title: "声音", volume: s.teacherVolume, on: s.teacherSound,
                              onVolume: { v in state.updateSettings { $0.teacherVolume = v } },
                              onToggle: { on in state.updateSettings { $0.teacherSound = on } })
                }
            }
            Section("伴奏音量") {
                VolumeRow(title: "另一只手（单手练习时 App 弹）", volume: s.otherHandVolume, on: !s.otherHandMuted,
                          onVolume: { v in state.updateSettings { $0.otherHandVolume = v } }, onToggle: { on in state.updateSettings { $0.otherHandMuted = !on } })
            }
            Section("记录") {
                let last = m.record.attempts.last { $0.recording != nil }
                Button("回放上一遍") {
                    showOptions = false
                    m.setActivity(.replay, replay: last?.recording)
                }
                .disabled(last == nil || m.busy)
                Button {
                    showOptions = false
                    showHistory = true
                } label: {
                    LabeledContent("练习记录", value: "\(m.record.attempts.count) 遍")
                }
            }
        }
    }
}

/// − ♩ 60 +, big enough to hit from the bench; steps along `TempoScale.stops`. Tapping the readout toggles 慢速 / 原速.
private struct SpeedControl: View {
    @ObservedObject var model: ScoreModel
    @Environment(\.tokens) private var t
    @Environment(\.compact) private var compact

    var body: some View {
        let m = model
        let scale = m.scale
        let bpm = m.bpm
        let atTarget = bpm == scale.target
        HStack(spacing: 4) {
            Button("−") { if let d = scale.down(bpm) { m.setBpm(d) } }
                .disabled(m.busy || scale.down(bpm) == nil)
                .accessibilityLabel("减速")
                .accessibilityIdentifier("speed_down")
            Button { m.setBpm(atTarget ? scale.slow : scale.target) } label: {
                VStack(spacing: 0) {
                    Text("♩=\(bpm)").font(size: compact ? 18 : 20, weight: .light, design: .serif).foregroundStyle(atTarget ? t.accent : t.ink)
                    if !compact {
                        Text(atTarget ? "100% · 原速" : "\(scale.percent(bpm))% · 原速 \(scale.target)")
                            .font(size: 11).foregroundStyle(atTarget ? t.accent : t.secondary)
                    }
                }
                .frame(minWidth: compact ? 52 : 72)
            }
            .disabled(m.busy)
            .accessibilityLabel("速度")
            .accessibilityValue("每分钟 \(bpm) 拍，原速的 \(scale.percent(bpm))%")
            .accessibilityHint(atTarget ? "回到慢速" : "切到原速")
            .accessibilityIdentifier("speed_readout")
            Button("+") { if let u = scale.up(bpm) { m.setBpm(u) } }
                .disabled(m.busy || scale.up(bpm) == nil)
                .accessibilityLabel("加速")
                .accessibilityIdentifier("speed_up")
        }
        .font(size: 22, weight: .medium)
    }
}
