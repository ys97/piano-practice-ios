import SwiftUI

@MainActor
@Observable
final class MetronomeModel {
    private let prefs = UserDefaults(suiteName: "metronome_prefs")!
    private(set) var bpm: Int
    private(set) var beats: Int
    private(set) var unit: Int
    private(set) var accent: Bool
    private(set) var detect: Bool
    private(set) var subdivision: Int
    private(set) var running = false
    private(set) var hits: [RhythmHit] = []
    @ObservationIgnored let tap = TapTempo()
    @ObservationIgnored var audio: AudioEngine?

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
    let state: AppState
    @State private var model = MetronomeModel()
    @State private var showOptions = false
    @Environment(\.tokens) private var t
    @Environment(\.compact) private var compact

    var body: some View {
        let m = model
        VStack(spacing: 0) {
            HStack(spacing: 24) {
                PaperCard(padding: compact ? 12 : 24) {
                    HStack(alignment: .lastTextBaseline, spacing: 0) {
                        Text("\(m.bpm)").font(.system(size: compact ? 64 : 112, weight: .light, design: .serif)).foregroundStyle(t.ink)
                        Text(" BPM · \(m.beats)/\(m.unit)").font(.system(size: compact ? 18 : 24)).foregroundStyle(t.secondary)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("metronome_bpm")
                    Slider(value: Binding(get: { Double(m.bpm) }, set: { m.setBpm(Int($0.rounded())) }), in: Double(TapTempo.minBpm)...Double(TapTempo.maxBpm))
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(bpmPresets, id: \.self) { p in SoftButton("\(p)", selected: m.bpm == p) { m.setBpm(p) } }
                        }
                    }
                    HStack(spacing: 8) {
                        ForEach([-5, -1, 1, 5], id: \.self) { d in SoftButton(d > 0 ? "+\(d)" : "−\(-d)") { m.setBpm(m.bpm + d) } }
                        Spacer()
                        PrimaryButton("Tap") { if let b = m.tap.tap(nowMillis()) { m.setBpm(b) } }
                    }
                }
                .frame(maxHeight: .infinity, alignment: .top)
                PaperCard(padding: compact ? 12 : 24) {
                    TimelineView(.animation(paused: !m.running)) { ctx in
                        let position = m.running ? (state.audio.beatPositionAt(HostClock.now()) ?? -1) : -1
                        BeatLights(beats: m.beats, accent: m.accent, position: position)
                    }
                    Spacer().frame(height: compact ? 8 : 20)
                    if m.detect {
                        let last = m.hits.last
                        let mark: Mark = if let last {
                            abs(last.deviationMs) <= Rhythm.onTimeMs ? .correct : abs(last.deviationMs) <= 60 ? .missed : .wrong
                        } else { .info }
                        FeedbackLine(text: last?.verdict ?? (m.running ? "跟着拍子弹任意键" : "开始节拍器后弹键"), mark: mark, size: compact ? 22 : 34)
                        if !m.hits.isEmpty {
                            let mean = m.hits.map(\.deviationMs).reduce(0, +) / Double(m.hits.count)
                            let spread = m.hits.map { abs($0.deviationMs) }.reduce(0, +) / Double(m.hits.count)
                            Text("最近 \(m.hits.count) 次：平均 \(mean < 0 ? "快" : "慢") \(Int(abs(mean).rounded())) ms，平均偏差 \(Int(spread.rounded())) ms")
                                .font(.system(size: 16)).foregroundStyle(t.secondary)
                            DeviationStrip(hits: m.hits)
                        }
                    } else {
                        Text("节奏检测已关闭（选项里可开）").font(.system(size: 16)).foregroundStyle(t.secondary)
                    }
                }
                .frame(maxHeight: .infinity, alignment: .top)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, compact ? 4 : 12)
            Keyboard(state: state, low: 48, high: 72, height: 110)
        }
        .onAppear { m.audio = state.audio }
        .onDisappear { m.stop() }
        .onInput(state.input) { model.on($0) }
        .toolbar {
            ToolbarItemGroup(placement: .topBarLeading) {
                ForEach([(2, 4), (3, 4), (4, 4), (6, 8)], id: \.0) { b, u in
                    Button((m.beats == b && m.unit == u ? "✓ " : "") + "\(b)/\(u)") { m.setTimeSig(b, u) }
                }
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button(m.running ? "停止" : "开始", systemImage: m.running ? "pause.fill" : "play.fill") { m.toggle() }
                    .labelStyle(.titleAndIcon)
                    .buttonStyle(.glassProminent)
                Button("节拍器选项", systemImage: "ellipsis") { showOptions = true }
            }
            ToolbarSpacer(.fixed, placement: .topBarTrailing)
        SharedToolbar(state: state)
        }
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
        HStack(spacing: compact ? 8 : 14) {
            ForEach(0..<beats, id: \.self) { i in
                let on = i == index
                let down = i == 0 && accent
                let size: CGFloat = compact ? (down ? 34 : 26) : (down ? 52 : 40)
                // The downbeat is bigger and ringed, so it reads without colour.
                Circle()
                    .fill(on && phase < 0.25 ? t.accent : on ? t.accent.opacity(0.35) : t.chip)
                    .overlay { if down { Circle().stroke(t.ink.opacity(0.6), lineWidth: 3) } }
                    .frame(width: size, height: size)
            }
        }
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
