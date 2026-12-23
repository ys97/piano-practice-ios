import SwiftUI

@MainActor
final class MetronomeModel: ObservableObject {
    private let prefs = TestMode.defaults("metronome_prefs")
    @Published private(set) var bpm: Int
    @Published private(set) var beats: Int
    @Published private(set) var unit: Int
    @Published private(set) var accent: Bool
    @Published private(set) var detect: Bool
    @Published private(set) var subdivision: Int
    @Published private(set) var running = false
    @Published private(set) var hits: [RhythmHit] = []
    let tap = TapTempo()
    var audio: AudioEngine?

    init() {
        let p = prefs
        func int(_ k: String, _ d: Int) -> Int { p.object(forKey: k) == nil ? d : p.integer(forKey: k) }
        bpm = min(TapTempo.maxBpm, max(TapTempo.minBpm, int("bpm", 80)))
        beats = min(12, max(1, int("beats", 4)))
        unit = [2, 4, 8].contains(int("unit", 4)) ? int("unit", 4) : 4
        accent = p.object(forKey: "accent") == nil ? true : p.bool(forKey: "accent")
        detect = p.object(forKey: "detect") == nil ? true : p.bool(forKey: "detect")
        subdivision = [1, 2, 4].contains(int("subdivision", 1)) ? int("subdivision", 1) : 1
    }

    private func update() {
        if running { audio?.updateMetronome(bpm: Double(bpm), beatsPerBar: beats, accent: accent) }
    }

    func setBpm(_ v: Int) {
        let c = min(TapTempo.maxBpm, max(TapTempo.minBpm, v))
        guard c != bpm else { return }
        bpm = c
        prefs.set(c, forKey: "bpm")
        update()
    }

    func setBeats(_ v: Int) {
        beats = min(12, max(1, v))
        prefs.set(beats, forKey: "beats")
        update()
    }

    func setUnit(_ v: Int) {
        unit = v
        prefs.set(v, forKey: "unit")
    }

    func setTimeSig(_ b: Int, _ u: Int) {
        setUnit(u)
        setBeats(b)
    }

    func setAccent(_ v: Bool) {
        accent = v
        prefs.set(v, forKey: "accent")
        update()
    }

    func setDetect(_ v: Bool) {
        detect = v
        prefs.set(v, forKey: "detect")
    }

    func setSubdivision(_ v: Int) {
        subdivision = v
        prefs.set(v, forKey: "subdivision")
    }

    func toggle() {
        running.toggle()
        if running {
            audio?.startMetronome(bpm: Double(bpm), beatsPerBar: beats, accent: accent)
            hits.removeAll()
        } else {
            audio?.stopMetronome()
        }
    }

    func stop() {
        if running { toggle() }
    }

    func on(_ e: InputEvent) {
        guard running, detect, case let .noteOn(_, _, time, _) = e, let pos = audio?.beatPositionAt(time), pos >= -0.5 else { return }
        hits.append(Rhythm.deviation(pos, beatMs: Rhythm.beatMs(Double(bpm)), subdivision: subdivision))
        if hits.count > 12 { hits.removeFirst(hits.count - 12) }
    }
}

private let bpmPresets = [60, 72, 80, 92, 100, 120]

struct MetronomeScreen: View {
    @ObservedObject var state: AppState
    @ObservedObject var model: MetronomeModel
    @State private var showOptions = false
    @Environment(\.tokens) private var t
    @Environment(\.compact) private var compact

    var body: some View {
        let m = model
        VStack(spacing: 0) {
            GeometryReader { geo in
                let gap: CGFloat = compact ? 12 : 24
                HStack(spacing: gap) {
                    tempoCard
                        // Wide enough for the six presets on a phone.
                        .frame(width: max(0, geo.size.width - gap) * 0.56)
                    beatCard
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, compact ? 4 : 12)
            Keyboard(state: state, low: 48, high: 72, height: 110)
        }
        .onAppear { m.audio = state.audio }
        .onDisappear { m.stop() }
        .onInput(state.input) { model.on($0) }
        .apply { withToolbar($0) }
        .sheet(isPresented: $showOptions) {
            SheetForm(title: "节拍器选项") {
                Section {
                    StepperRow(title: "每小节拍数", value: Binding(get: { m.beats }, set: { m.setBeats($0) }), range: 1...12, step: 1)
                    Picker("以几分音符为一拍", selection: Binding(get: { m.unit }, set: { m.setUnit($0) })) {
                        Text("2 分").tag(2)
                        Text("4 分").tag(4)
                        Text("8 分").tag(8)
                    }
                    Toggle("首拍重音", isOn: Binding(get: { m.accent }, set: { m.setAccent($0) }))
                    Toggle(isOn: Binding(get: { m.detect }, set: { m.setDetect($0) })) { RowLabel("节奏检测", summary: "比较按键和拍点，显示快慢多少毫秒") }
                    if m.detect {
                        Picker("对齐到", selection: Binding(get: { m.subdivision }, set: { m.setSubdivision($0) })) {
                            Text("每拍").tag(1)
                            Text("半拍").tag(2)
                            Text("1/4 拍").tag(4)
                        }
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
                signatureItem
                    // The segments draw their own glass. Inside the bar's shared glass as well they sat glass in glass and
                    // overflowed it, and with animations off (as in UI tests) a tap at a segment's centre, its accessibility
                    // activation point, did not choose it.
                    .sharedBackgroundVisibility(.hidden)
                toggleItem
                    // The last to leave a bar too narrow for everything.
#if compiler(>=6.4)
                    .visibilityPriority(.high)
#endif
                optionsItem
                SharedToolbar(state: state)
            }
        } else if #available(iOS 26, *) {
            page.toolbar {
                signatureItem
                    .sharedBackgroundVisibility(.hidden)
                toggleItem
                optionsItem
                SharedToolbar(state: state)
            }
        } else {
            page.toolbar {
                signatureItem
                toggleItem
                optionsItem
                SharedToolbarItems(state: state)
            }
        }
    }

    private var signatureItem: some ToolbarContent {
        let m = model
        let signatures = [(2, 4), (3, 4), (4, 4), (6, 8)]
        return ToolbarItem(placement: .topBarLeading) {
            Segments("拍号", signatures.map { "\($0.0)/\($0.1)" }, selected: signatures.firstIndex { $0 == (m.beats, m.unit) }) { i in
                m.setTimeSig(signatures[i].0, signatures[i].1)
            }
            .accessibilityIdentifier("metronome_signature")
        }
    }

    private var toggleItem: some ToolbarContent {
        let m = model
        return ToolbarItem(placement: .topBarTrailing) {
            Button { m.toggle() } label: { MainActionLabel(m.running ? "停止" : "开始") }
                .glassProminentButtonStyle()
                .accessibilityIdentifier("metronome_toggle")
        }
    }

    private var optionsItem: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Button("节拍器选项", systemImage: "ellipsis") { showOptions = true }
                .accessibilityIdentifier("metronome_options")
        }
    }

    private var tempoCard: some View {
        let m = model
        return PaperCard(padding: compact ? 12 : 24) {
            HStack(spacing: 0) {
                HStack(alignment: .lastTextBaseline, spacing: 0) {
                    Text("♩=").font(size: compact ? 18 : 24).foregroundStyle(t.secondary)
                        .accessibilityHidden(true)
                    Text("\(m.bpm)").font(size: compact ? 60 : 112, weight: .light, design: .serif).foregroundStyle(t.ink)
                        .accessibilityIdentifier("metronome_bpm")
                    Text(" · \(m.beats)/\(m.unit)").font(size: compact ? 18 : 24).foregroundStyle(t.secondary)
                        .accessibilityIdentifier("metronome_meter")
                }
                Spacer(minLength: 8)
                PrimaryButton("打拍测速") { if let b = m.tap.tap(nowMillis()) { m.setBpm(b) } }
                    .accessibilityLabel("打拍测速")
                    .accessibilityIdentifier("metronome_tap")
            }
            // Fine steps on either side of the slider: down on the left, up on the right.
            HStack(spacing: 8) {
                step(-5)
                step(-1)
                Slider(value: Binding(get: { Double(m.bpm) }, set: { m.setBpm(Int($0.rounded())) }), in: Double(TapTempo.minBpm)...Double(TapTempo.maxBpm)) {
                    Text("速度")
                }
                .accessibilityValue("每分钟 \(m.bpm) 拍")
                .accessibilityIdentifier("metronome_slider")
                step(1)
                step(5)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(bpmPresets, id: \.self) { p in
                        SoftButton("\(p)", selected: m.bpm == p) { m.setBpm(p) }
                            .accessibilityIdentifier("metronome_preset_\(p)")
                    }
                }
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private func step(_ d: Int) -> some View {
        SoftButton(d > 0 ? "+\(d)" : "−\(-d)") { model.setBpm(model.bpm + d) }
            .accessibilityLabel(d > 0 ? "加 \(d)" : "减 \(-d)")
            .accessibilityIdentifier("metronome_step_\(d)")
    }

    private var beatCard: some View {
        let m = model
        return PaperCard(padding: compact ? 12 : 24) {
            TimelineView(.animation(paused: !m.running)) { ctx in
                let position = m.running ? (state.audio.beatPositionAt(HostClock.now()) ?? -1) : -1
                BeatLights(beats: m.beats, accent: m.accent, position: position)
            }
            Spacer().frame(height: compact ? 4 : 20)
            if m.detect {
                let last = m.hits.last
                let mark: Mark = if let last {
                    abs(last.deviationMs) <= Rhythm.onTimeMs ? .correct : abs(last.deviationMs) <= 60 ? .missed : .wrong
                } else { .info }
                FeedbackLine(text: last?.verdict ?? (m.running ? "跟着拍子弹任意键" : "开始节拍器后弹键"), mark: mark, size: compact ? 20 : 34)
                    .minimumScaleFactor(0.7)
                    .accessibilityIdentifier("metronome_feedback")
                if !m.hits.isEmpty {
                    let mean = m.hits.map(\.deviationMs).reduce(0, +) / Double(m.hits.count)
                    let spread = m.hits.map { abs($0.deviationMs) }.reduce(0, +) / Double(m.hits.count)
                    Text("最近 \(m.hits.count) 次：平均 \(mean < 0 ? "快" : "慢") \(Int(abs(mean).rounded())) ms，平均偏差 \(Int(spread.rounded())) ms")
                        .font(size: compact ? 14 : 16).foregroundStyle(t.secondary)
                    DeviationStrip(hits: m.hits)
                }
            } else {
                Text("节奏检测已关闭（选项里可开）").font(size: 16).foregroundStyle(t.secondary)
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }
}

private struct BeatLights: View {
    let beats: Int
    let accent: Bool
    let position: Double
    @Environment(\.tokens) private var t
    @Environment(\.compact) private var compact

    var body: some View {
        let index = position >= 0 ? floorMod(Int(position.rounded(.down)), beats) : -1
        let phase = position >= 0 ? position - position.rounded(.down) : 1
        let full: CGFloat = compact ? 34 : 52
        // Shrinks to fit: twelve beats share the width four have.
        HStack(spacing: compact ? 8 : 14) {
            ForEach(0..<beats, id: \.self) { i in
                let on = i == index
                let down = i == 0 && accent
                // The downbeat is bigger and ringed, so it reads without colour.
                Circle()
                    .fill(on && phase < 0.25 ? t.accent : on ? t.accent.opacity(0.35) : t.chip)
                    .overlay { if down { Circle().stroke(t.ink.opacity(0.6), lineWidth: 3) } }
                    .scaleEffect(down ? 1 : 0.76)
                    .aspectRatio(1, contentMode: .fit)
                    .frame(maxWidth: full, maxHeight: full)
            }
        }
        .frame(height: full)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("拍点")
        .accessibilityValue(index >= 0 ? "第 \(index + 1) 拍，共 \(beats) 拍" : "共 \(beats) 拍")
        .accessibilityIdentifier("metronome_beats")
    }
}

private struct DeviationStrip: View {
    let hits: [RhythmHit]
    @Environment(\.tokens) private var t

    var body: some View {
        // Each press as a dot: left of centre is early, right is late, ±150 ms at the edges.
        Canvas { ctx, size in
            let mid = size.width / 2
            var axis = Path()
            axis.move(to: CGPoint(x: mid, y: 0))
            axis.addLine(to: CGPoint(x: mid, y: size.height))
            ctx.stroke(axis, with: .color(t.tertiary), lineWidth: 2)
            for (i, h) in hits.enumerated() {
                let x = mid + min(1, max(-1, h.deviationMs / 150)) * (mid - 10)
                let y = size.height * Double(i + 1) / Double(hits.count + 1)
                let c = abs(h.deviationMs) <= Rhythm.onTimeMs ? t.correct : h.deviationMs < 0 ? t.missed : t.wrong
                ctx.fill(Path(ellipseIn: CGRect(x: x - 4, y: y - 4, width: 8, height: 8)), with: .color(c))
            }
        }
        .frame(height: 60)
        .accessibilityLabel("节奏偏移 \(hits.count) 次")
    }
}
