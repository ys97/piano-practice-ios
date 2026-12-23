import SwiftUI

@MainActor
final class IntervalModel: ObservableObject {
    private let prefs = TestMode.defaults("interval_prefs")
    @Published private(set) var mode: IntervalMode
    @Published private(set) var enabled: Set<Interval>
    @Published private(set) var directions: Set<IntervalDirection>
    @Published private(set) var harmonic: Bool
    @Published private(set) var quiz: IntervalQuiz
    @Published private(set) var version = 0
    @Published var feedback: String?
    @Published var good = false
    @Published var wrongKey: Int?
    @Published var solved: IntervalQuestion?
    var play: ([Int], Double, Double) -> Void = { _, _, _ in }

    init() {
        let p = prefs
        mode = p.string(forKey: "mode").flatMap(IntervalMode.init(rawValue:)) ?? .playSecond
        let e = Set((p.stringArray(forKey: "enabled") ?? []).compactMap(Interval.init(rawValue:)))
        enabled = e.isEmpty ? Interval.beginner : e
        let d = Set((p.stringArray(forKey: "directions") ?? []).compactMap(IntervalDirection.init(rawValue:)))
        directions = d.isEmpty ? [.up] : d
        harmonic = p.bool(forKey: "harmonic")
        quiz = IntervalQuiz(IntervalConfig(), random: TestMode.random())
        rebuild()
    }

    private func rebuild() {
        quiz = IntervalQuiz(IntervalConfig(mode: mode, intervals: enabled, directions: directions, harmonic: harmonic), random: TestMode.random())
        feedback = nil
        good = false
        wrongKey = nil
        solved = nil
        version += 1
        if mode == .ear { playQuestion() }
    }

    func setMode(_ m: IntervalMode) {
        mode = m
        prefs.set(m.rawValue, forKey: "mode")
        rebuild()
    }

    func toggle(_ iv: Interval) {
        if enabled.contains(iv) { if enabled.count > 1 { enabled.remove(iv) } } else { enabled.insert(iv) }
        prefs.set(enabled.map(\.rawValue), forKey: "enabled")
        rebuild()
    }

    func toggle(_ d: IntervalDirection) {
        if directions.contains(d) { if directions.count > 1 { directions.remove(d) } } else { directions.insert(d) }
        prefs.set(directions.map(\.rawValue), forKey: "directions")
        rebuild()
    }

    func setHarmonic(_ v: Bool) {
        harmonic = v
        prefs.set(v, forKey: "harmonic")
        rebuild()
    }

    func playQuestion() {
        let q = quiz.question!
        if harmonic { play([q.root.midi, q.second.midi], 1400, 0) } else { play([q.root.midi, q.second.midi], 800, 750) }
    }

    func next() {
        quiz.nextQuestion()
        solved = nil
        wrongKey = nil
        feedback = nil
        version += 1
        if mode == .ear { playQuestion() }
    }

    func onResult(_ r: IntervalResult?, _ s: Settings) {
        switch r {
        case let .correct(q):
            good = true
            wrongKey = nil
            solved = q
            feedback = "正确！\(q.root.label(s.naming)) → \(q.second.label(s.naming)) 是\(q.interval.zh)"
            // The quiz moved on to a new question.
            if mode == .ear { version += 1; playQuestion() }
        case let .wrong(_, played, chosen):
            good = false
            wrongKey = played
            if let played { feedback = "错音：\(midiLabel(played, s.naming, preferFlat: s.preferFlat))" }
            else if let chosen { feedback = "不是\(chosen.zh)，" + (mode == .ear ? "再听一次" : "再看一次") }
            else { feedback = "再试一次" }
        default: break
        }
        version += 1
    }
}

struct IntervalScreen: View {
    @ObservedObject var state: AppState
    @ObservedObject var model: IntervalModel
    @State private var showOptions = false
    @Environment(\.tokens) private var t
    @Environment(\.compact) private var compact

    var body: some View {
        let m = model
        let s = state.settings
        let _ = m.version
        let q = m.quiz.question!
        let prompt = switch m.mode {
        case .playSecond: "从 \(q.root.label(s.naming)) \(q.direction.zh)弹一个 \(q.interval.zh)"
        case .nameShown: "谱上是什么音程？选出名称，或弹出这两个音"
        case .ear: "听两个音，判断音程"
        }
        var chords: [StaffChord] = []
        if let sv = m.solved { chords.append(StaffChord(notes: [sv.root, sv.second], x: 0.02, kind: .hit, clef: sv.clef)) }
        let wrongNote = m.wrongKey.map { SpelledNote.fromMidi($0, preferFlat: s.preferFlat) }
        switch m.mode {
        case .playSecond:
            chords.append(StaffChord(notes: [q.root], x: 0.3, kind: .target, clef: q.clef, label: q.root.label(s.naming)))
            if let w = wrongNote { chords.append(StaffChord(notes: [w], x: 0.55, kind: .wrong, clef: q.clef)) }
        case .nameShown:
            if m.harmonic {
                chords.append(StaffChord(notes: [q.root, q.second], x: 0.4, kind: .target, clef: q.clef))
            } else {
                chords.append(StaffChord(notes: [q.root], x: 0.3, kind: .target, clef: q.clef))
                chords.append(StaffChord(notes: [q.second], x: 0.5, kind: .target, clef: q.clef))
            }
            if let w = wrongNote { chords.append(StaffChord(notes: [w], x: 0.75, kind: .wrong, clef: q.clef)) }
        case .ear: break
        }
        var marks: [Int: Color] = [:]
        if m.mode == .playSecond { marks[q.root.midi] = t.accent.opacity(0.55) }
        if let w = m.wrongKey { marks[w] = t.wrong }

        return VStack(spacing: 0) {
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 0) {
                    Title(prompt, size: compact ? 20 : 26)
                        .accessibilityIdentifier("interval_prompt")
                    if let f = m.feedback {
                        FeedbackLine(text: f, mark: m.good ? .correct : .wrong, size: compact ? 17 : 22)
                            .accessibilityIdentifier("interval_feedback")
                    }
                }
                Spacer(minLength: 0)
                Stats(items: [("✓ 正确", "\(m.quiz.correct)"), ("✗ 错误", "\(m.quiz.wrong)"), ("正确率", percentText(m.quiz.accuracy)), ("连对", "\(m.quiz.streak)")])
                    .accessibilityIdentifier("interval_stats")
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            // The solved pair may sit on the other staff; keep the grand staff while it shows.
            GrandStaff(chords: chords, showLandmarks: s.showLandmarks, only: compact && (m.solved == nil || m.solved?.clef == q.clef) ? q.clef : nil)
                .padding(.horizontal, 12)
            if m.mode != .playSecond {
                FlowLayout {
                    ForEach(Interval.allCases.filter(m.enabled.contains), id: \.self) { iv in
                        SoftButton(iv.zh) { m.onResult(m.quiz.answer(iv), state.settings) }
                            .frame(minWidth: compact ? 64 : 96)
                            .accessibilityIdentifier("interval_answer_\(iv.rawValue)")
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            // 听辨 is answered with the buttons; keys are ignored there.
            if m.mode != .ear {
                Keyboard(state: state, marks: marks, height: 120, glyphs: m.wrongKey.map { [$0: "✗"] } ?? [:])
            }
        }
        .onAppear { m.play = { [state] midis, dur, step in state.playReference(midis, durationMs: dur, stepMs: step) } }
        .onInput(state.input) { e in
            if case let .noteOn(midi, _, _, _) = e { model.onResult(model.quiz.onNote(midi), state.settings) }
        }
        .apply { withToolbar($0) }
        .sheet(isPresented: $showOptions) {
            SheetForm(title: "音程选项") {
                Section("方向") {
                    FlowLayout {
                        ForEach(IntervalDirection.allCases, id: \.self) { d in ToggleChip(d.zh, selected: m.directions.contains(d)) { m.toggle(d) } }
                        if m.mode != .playSecond { ToggleChip("和声音程（同时响）", selected: m.harmonic) { m.setHarmonic(!m.harmonic) } }
                    }
                }
                Section("音程范围（\(m.enabled.count)）") {
                    FlowLayout {
                        ForEach(Interval.allCases, id: \.self) { iv in ToggleChip(iv.zh, selected: m.enabled.contains(iv)) { m.toggle(iv) } }
                    }
                }
            }
        }
    }

    // The bar, by the system's version: the items are the same; iOS 26 and 27 add how the bar treats them.
    @ViewBuilder
    private func withToolbar(_ page: some View) -> some View {
        if #available(iOS 27, *) {
            page.toolbar {
                modeItem
#if compiler(>=6.4)
                    .visibilityPriority(.high)
#endif
                // On a bar too narrow for everything, the system moves items into 更多, lowest priority first.
                listenItem
#if compiler(>=6.4)
                    .visibilityPriority(.low)
#endif
                nextItem
#if compiler(>=6.4)
                    .visibilityPriority(.high)
#endif
                optionsItem
                SharedToolbar(state: state)
            }
        } else if #available(iOS 26, *) {
            page.toolbar {
                modeItem
                listenItem
                nextItem
                optionsItem
                SharedToolbar(state: state)
            }
        } else {
            page.toolbar {
                modeItem
                listenItem
                nextItem
                optionsItem
                SharedToolbarItems(state: state)
            }
        }
    }

    private var modeItem: some ToolbarContent {
        let m = model
        return ToolbarItem(placement: .topBarLeading) {
            BarPicker("练习方式", IntervalMode.allCases.map(\.zh), selected: IntervalMode.allCases.firstIndex(of: m.mode)) { m.setMode(IntervalMode.allCases[$0]) }
                .accessibilityIdentifier("interval_mode")
        }
    }

    private var listenItem: some ToolbarContent {
        let m = model
        return ToolbarItem(placement: .topBarTrailing) {
            BarButton(m.mode == .ear ? "重播" : "听一听", systemImage: "speaker.wave.2") { m.playQuestion() }
                .accessibilityIdentifier("interval_listen")
        }
    }

    private var nextItem: some ToolbarContent {
        let m = model
        return ToolbarItem(placement: .topBarTrailing) {
            Button { m.next() } label: { MainActionLabel("下一题") }
                .glassProminentButtonStyle()
                .accessibilityIdentifier("interval_next")
        }
    }

    private var optionsItem: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Button("音程选项", systemImage: "ellipsis") { showOptions = true }
                .accessibilityIdentifier("interval_options")
        }
    }
}
