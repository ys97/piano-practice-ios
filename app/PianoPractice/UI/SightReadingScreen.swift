import SwiftUI

/// 识谱 preferences, in their own defaults domain like Android's `sight_prefs`.
@MainActor
@Observable
final class SightModel {
    private let prefs = UserDefaults(suiteName: "sight_prefs")!
    private(set) var clef: ClefChoice
    private(set) var range: (Int, Int)
    private(set) var accidentals: Bool
    private(set) var keySignature: KeySignature
    private(set) var mode: SightMode
    private(set) var hint: Bool
    private(set) var session: SightReadingSession
    private(set) var version = 0
    var wrongKey: Int?
    var hitFlash: ([SpelledNote], Clef)?
    var message = ""

    init() {
        let p = prefs
        let c = p.string(forKey: "clef").flatMap(ClefChoice.init(rawValue:)) ?? .treble
        clef = c
        range = Self.loadRange(p, c)
        accidentals = p.bool(forKey: "accidentals")
        keySignature = p.string(forKey: "keySignature").flatMap(KeySignature.init(rawValue:)) ?? .c
        mode = p.string(forKey: "sightMode").flatMap(SightMode.init(rawValue:)) ?? .single
        hint = p.bool(forKey: "hint")
        session = SightReadingSession(SightReadingConfig())
        rebuild()
    }

    private static func loadRange(_ p: UserDefaults, _ clef: ClefChoice) -> (Int, Int) {
        let def = SightReadingConfig.defaultRange(clef)
        let allowed = SightReadingConfig.allowedRange(clef)
        func clamp(_ v: Int) -> Int { min(allowed.upperBound, max(allowed.lowerBound, v)) }
        let lo = clamp(p.object(forKey: "low_\(clef.rawValue)") == nil ? def.lowerBound : p.integer(forKey: "low_\(clef.rawValue)"))
        let hi = clamp(p.object(forKey: "high_\(clef.rawValue)") == nil ? def.upperBound : p.integer(forKey: "high_\(clef.rawValue)"))
        return hi > lo && isWhiteKey(lo) && isWhiteKey(hi) ? (lo, hi) : (def.lowerBound, def.upperBound)
    }

    private func rebuild() {
        session = SightReadingSession(SightReadingConfig(clef: clef, lowMidi: range.0, highMidi: range.1, accidentals: accidentals, keySignature: keySignature, mode: mode))
        wrongKey = nil
        hitFlash = nil
        message = mode == .single ? "看谱弹出第一个音" : "看谱弹出目标\(mode.zh)"
        version += 1
    }

    func setClef(_ c: ClefChoice) {
        clef = c
        range = Self.loadRange(prefs, c)
        prefs.set(c.rawValue, forKey: "clef")
        rebuild()
    }

    func setRange(_ lo: Int, _ hi: Int) {
        guard (lo, hi) != range else { return }
        range = (lo, hi)
        prefs.set(lo, forKey: "low_\(clef.rawValue)")
        prefs.set(hi, forKey: "high_\(clef.rawValue)")
        rebuild()
    }

    func setAccidentals(_ v: Bool) {
        accidentals = v
        prefs.set(v, forKey: "accidentals")
        rebuild()
    }

    func setKeySignature(_ k: KeySignature) {
        keySignature = k
        prefs.set(k.rawValue, forKey: "keySignature")
        rebuild()
    }

    func setMode(_ m: SightMode) {
        mode = m
        prefs.set(m.rawValue, forKey: "sightMode")
        rebuild()
    }

    func setHint(_ v: Bool) {
        hint = v
        prefs.set(v, forKey: "hint")
    }

    func skip() {
        session.skip()
        wrongKey = nil
        version += 1
    }

    func on(_ e: InputEvent, _ settings: Settings) {
        guard case let .noteOn(midi, _, _, _) = e else { return }
        switch session.onNote(midi) {
        case let .correct(target, reactionMs):
            hitFlash = (target.notes, target.clef)
            wrongKey = nil
            message = "正确！\(target.notes.map { $0.label(settings.naming) }.joined(separator: " ")) · \(reactionMs) ms"
            let flash = version + 1
            Task {
                try? await Task.sleep(for: .milliseconds(350))
                if version == flash { hitFlash = nil }
            }
        case let .partial(target, played, _):
            wrongKey = nil
            message = "已按对 \(played.count)/\(target.notes.count) 个音，继续补齐"
        case let .wrong(_, played):
            wrongKey = played
            message = "错音：你弹的是 \(midiLabel(played, settings.naming, preferFlat: keySignature.preferFlat || settings.preferFlat))，再试一次"
        }
        version += 1
    }
}

struct SightReadingScreen: View {
    let state: AppState
    @State private var model = SightModel()
    @State private var showOptions = false
    @Environment(\.tokens) private var t
    @Environment(\.compact) private var compact

    var body: some View {
        let m = model
        let s = state.settings
        let _ = m.version
        let session = m.session
        let target = session.current
        let flat = m.keySignature.preferFlat || s.preferFlat
        var chords: [StaffChord] = []
        if let (notes, c) = m.hitFlash { chords.append(StaffChord(notes: notes, x: 0.02, kind: .hit, clef: c)) }
        chords.append(StaffChord(notes: target.notes, x: 0.2, kind: .target, clef: target.clef,
                                 label: m.hint ? target.notes.map { $0.label(s.naming) }.joined(separator: " ") : nil))
        if let w = m.wrongKey { chords.append(StaffChord(notes: [SpelledNote.fromMidi(w, preferFlat: flat)], x: 0.34, kind: .wrong, clef: target.clef)) }
        for (i, q) in session.queue.dropFirst().enumerated() { chords.append(StaffChord(notes: q.notes, x: 0.55 + Double(i) * 0.17, kind: .queue, clef: q.clef)) }
        let allowed = SightReadingConfig.allowedRange(m.clef)
        var marks: [Int: Color] = [:]
        var glyphs: [Int: String] = [:]
        if m.hint { for x in session.remainingMidis { marks[x] = t.accent.opacity(0.55); glyphs[x] = "•" } }
        if let w = m.wrongKey { marks[w] = t.wrong; glyphs[w] = "✗" }
        let avg = session.averageReactionMs.map { String(format: "%.1fs", Double($0) / 1000) } ?? "--"

        return VStack(spacing: 0) {
            HStack(spacing: 16) {
                FeedbackLine(text: m.message, mark: m.wrongKey != nil ? .wrong : m.message.hasPrefix("正确") || m.message.hasPrefix("已按对") ? .correct : .info,
                             size: compact ? 18 : 26)
                Spacer(minLength: 0)
                Stats(items: [("✓ 正确", "\(session.correct)"), ("✗ 错误", "\(session.wrong)"), ("正确率", percentText(session.accuracy)),
                              ("连对", "\(session.streak)"), ("平均反应", avg)])
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            GrandStaff(chords: chords, showLandmarks: s.showLandmarks, only: compact && m.clef != .grand ? target.clef : nil, keySignature: m.keySignature)
                .padding(.horizontal, 12)
            if m.hint {
                Text(target.notes.map { StaffLayout.describe($0.diatonicStep, target.clef) }.joined(separator: " · "))
                    .font(.system(size: 16)).foregroundStyle(t.secondary).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 20)
            }
            Keyboard(state: state, low: min(36, allowed.lowerBound), high: min(96, max(84, allowed.upperBound)), marks: marks, glyphs: glyphs)
        }
        .onInput(state.input) { model.on($0, state.settings) }
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Segments(ClefChoice.allCases.map(\.zh), selected: ClefChoice.allCases.firstIndex(of: m.clef)!) { m.setClef(ClefChoice.allCases[$0]) }
            }
            ToolbarItem(placement: .topBarLeading) {
                Button { m.setHint(!m.hint) } label: { Text((m.hint ? "✓ " : "") + "显示音名") }
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button("听目标音", systemImage: "speaker.wave.2") { state.playReference(target.notes.map(\.midi)) }
                    .labelStyle(.iconOnly)
                Button("跳过") { m.skip() }
                Button("识谱选项", systemImage: "ellipsis") { showOptions = true }
            }
            ToolbarSpacer(.fixed, placement: .topBarTrailing)
        SharedToolbar(state: state)
        }
        .sheet(isPresented: $showOptions) { SightOptions(model: model, naming: s.naming) }
    }
}

private struct SightOptions: View {
    let model: SightModel
    let naming: NoteNaming

    var body: some View {
        let m = model
        let whites = SightReadingConfig.allowedRange(m.clef).filter(isWhiteKey)
        SheetForm(title: "识谱选项") {
            Section("题型") {
                Picker("题型", selection: Binding(get: { m.mode }, set: { m.setMode($0) })) {
                    ForEach(SightMode.allCases, id: \.self) { Text($0.zh).tag($0) }
                }
                .pickerStyle(.segmented)
            }
            Section("调号") {
                FlowLayout {
                    ForEach(KeySignature.allCases, id: \.self) { k in
                        ToggleChip(k.zh, selected: m.keySignature == k) { m.setKeySignature(k) }
                    }
                }
            }
            Section("音域 \(midiLabel(m.range.0, naming)) – \(midiLabel(m.range.1, naming))") {
                RangeSlider(
                    lower: Double(whites.firstIndex(of: m.range.0) ?? 0), upper: Double(whites.firstIndex(of: m.range.1) ?? whites.count - 1),
                    bounds: 0...Double(whites.count - 1),
                ) { lo, hi in
                    let l = whites[Int(lo.rounded())], h = whites[Int(hi.rounded())]
                    if h > l { m.setRange(l, h) }
                }
            }
            Section("音符") {
                Toggle("含升降号", isOn: Binding(get: { m.accidentals }, set: { m.setAccidentals($0) }))
            }
        }
    }
}

/// Practice counters: serif figures, or one line of text on a short screen.
struct Stats: View {
    let items: [(String, String)]
    @Environment(\.compact) private var compact
    @Environment(\.tokens) private var t

    var body: some View {
        if compact {
            Text(items.map { "\($0.0) \($0.1)" }.joined(separator: "  ")).font(.system(size: 17, weight: .semibold)).foregroundStyle(t.ink).lineLimit(1)
        } else {
            HStack(spacing: 0) {
                ForEach(items.indices, id: \.self) { i in Figure(value: items[i].1, label: items[i].0, size: 30).frame(width: 84) }
            }
        }
    }
}

/// Two thumbs on one track, snapping to whole steps.
struct RangeSlider: View {
    let lower: Double
    let upper: Double
    let bounds: ClosedRange<Double>
    var enabled = true
    let onChange: (Double, Double) -> Void

    var body: some View {
        // Two native sliders read better than a custom track and stay accessible.
        VStack(spacing: 4) {
            Slider(value: Binding(get: { lower }, set: { onChange(min($0.rounded(), upper), upper) }), in: bounds, step: 1) {
                Text("起点")
            } minimumValueLabel: { Text("起").font(.caption) } maximumValueLabel: { Text("") }
            Slider(value: Binding(get: { upper }, set: { onChange(lower, max($0.rounded(), lower)) }), in: bounds, step: 1) {
                Text("终点")
            } minimumValueLabel: { Text("止").font(.caption) } maximumValueLabel: { Text("") }
        }
        .disabled(!enabled)
    }
}

/// Wraps its children onto new lines.
struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(proposal.width ?? .infinity, subviews)
        return CGSize(width: rows.map(\.width).max() ?? 0, height: rows.map(\.height).reduce(0, +) + spacing * CGFloat(max(0, rows.count - 1)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(bounds.width, subviews) {
            var x = bounds.minX
            for i in row.items {
                let s = subviews[i].sizeThatFits(.unspecified)
                subviews[i].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(s))
                x += s.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row {
        var items: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func arrange(_ maxWidth: CGFloat, _ subviews: Subviews) -> [Row] {
        var rows: [Row] = [Row()]
        for i in subviews.indices {
            let s = subviews[i].sizeThatFits(.unspecified)
            if !rows[rows.count - 1].items.isEmpty && rows[rows.count - 1].width + spacing + s.width > maxWidth { rows.append(Row()) }
            var r = rows[rows.count - 1]
            r.width += (r.items.isEmpty ? 0 : spacing) + s.width
            r.height = max(r.height, s.height)
            r.items.append(i)
            rows[rows.count - 1] = r
        }
        return rows
    }
}
