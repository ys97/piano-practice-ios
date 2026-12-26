import CoreAudioKit
import SwiftUI

struct DevicesSheet: View {
    @ObservedObject var state: AppState
    @State private var showBluetooth = false
    @Environment(\.tokens) private var t

    var body: some View {
        let midi = state.midi.state
        SheetForm(title: "MIDI 设备") {
            if !midi.supported {
                Text("这台设备没有 MIDI 支持，只能用屏幕琴键。").foregroundStyle(.secondary)
            }
            if let e = midi.error { FeedbackLine(text: e, mark: .wrong, size: 15, lines: 3) }
            Section {
                if midi.devices.isEmpty {
                    RowLabel("没有发现 MIDI 设备", summary: "用 USB 线接上键盘后会自动连接")
                }
                ForEach(midi.devices) { d in
                    Button { state.midi.connect(d.id) } label: {
                        HStack {
                            RowLabel(d.name, summary: "\(d.transport.zh) · 输出 \(d.outputs) · 输入 \(d.inputs)" + (d.outputs == 0 ? " · 不能作为输入" : ""))
                            Spacer()
                            if midi.connected?.id == d.id { Text("● 已连接").foregroundStyle(t.correct) }
                        }
                    }
                    .tint(.primary)
                }
            }
            Section("蓝牙 MIDI") {
                Button { showBluetooth = true } label: { RowLabel("扫描蓝牙 MIDI 键盘", summary: "连接后会出现在上面的列表里") }
                    .tint(.primary)
                    .accessibilityIdentifier("devices_bluetooth")
            }
        }
        .sheet(isPresented: $showBluetooth) { BluetoothMidiView().ignoresSafeArea() }
    }
}

/// The system's Bluetooth MIDI browser: it scans, pairs and adds the keyboard to CoreMIDI.
private struct BluetoothMidiView: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> UINavigationController {
        UINavigationController(rootViewController: CABTMIDICentralViewController())
    }

    func updateUIViewController(_ vc: UINavigationController, context: Context) {}
}

struct SettingsSheet: View {
    @ObservedObject var state: AppState
    @State private var showFeedback = false
    @Environment(\.tokens) private var t

    private func binding<V>(_ path: WritableKeyPath<Settings, V>) -> Binding<V> {
        Binding(get: { state.settings[keyPath: path] }, set: { v in state.updateSettings { $0[keyPath: path] = v } })
    }

    var body: some View {
        let s = state.settings
        let _ = state.store.version
        let stats = state.store.stats()
        SheetForm(title: "设置") {
            Section("显示") {
                Picker("外观", selection: binding(\.appearance)) {
                    ForEach(Appearance.allCases, id: \.self) { Text($0.zh).tag($0) }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("settings_appearance")
                Picker("音名", selection: binding(\.naming)) {
                    Text("C D E").tag(NoteNaming.letter)
                    Text("do re mi").tag(NoteNaming.solfege)
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("settings_naming")
                StepperRow(title: "谱面大小 %", summary: Settings.zoomNote(asked: s.scoreZoom, shown: state.scoreZoomShown),
                           value: binding(\.scoreZoom), range: 80...180, step: 10)
                Toggle(isOn: binding(\.preferFlat)) { RowLabel("黑键用降号拼写", summary: "D♭ 而不是 C♯") }
                    .accessibilityIdentifier("settings_prefer_flat")
                Toggle(isOn: binding(\.showLandmarks)) { RowLabel("锚点辅助线", summary: "C3 · F3 · C4 · G4 · C5") }
                Toggle(isOn: binding(\.showHands)) { RowLabel("示范时显示机器手", summary: "跟弹示范时乐谱上俯视的双手动画，标出指法") }
                Toggle(isOn: binding(\.monitorInput)) { RowLabel("App 跟随 MIDI 输入发声", summary: "MIDI 键盘没有喇叭时打开") }
            }
            Section("跟弹与判定") {
                StepperRow(title: "起始速度（每分钟拍数）", value: binding(\.ladder.startBpm), range: 30...200, step: 5)
                StepperRow(title: "提速需要的分数", value: binding(\.ladder.passScore), range: 50...100, step: 5)
                VStack(alignment: .leading) {
                    RowLabel("判定松紧度", summary: "误差容限 ±\(Int(s.timingTolerance.toleranceMs)) ms · 满分 ±\(Int(s.timingTolerance.fullCreditMs)) ms")
                    Picker("判定松紧度", selection: binding(\.timingTolerance)) {
                        ForEach(TimingTolerance.allCases, id: \.self) { Text($0.zh).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
                Toggle("按足拍数", isOn: binding(\.checkDuration))
            }
            Section("教程过关标准") {
                Toggle("必须双手", isOn: binding(\.pass.requireBothHands))
                StepperRow(title: "速度至少 %", value: binding(\.pass.percent), range: 50...120, step: 5)
                StepperRow(title: "总分至少", value: binding(\.pass.score), range: 50...100, step: 5)
            }
            Section("练琴统计") {
                LabeledContent("今日练习", value: "\(stats.todayAttempts) 遍 · \(stats.todayMinutes) 分钟")
                LabeledContent {
                    Text("\(stats.streakDays) 天").foregroundStyle(t.accent)
                } label: {
                    RowLabel("连续打卡", summary: "累计练习 \(stats.totalDays) 天")
                }
                LabeledContent("累计命中音符", value: "\(stats.totalHits) 个")
            }
            Section("关于") {
                LabeledContent("版本", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")
                Button { showFeedback = true } label: { RowLabel("意见反馈", summary: "遇到问题或有建议，告诉我们，可以附上截图") }
                    .tint(.primary)
                    .accessibilityIdentifier("settings_feedback")
            }
        }
        .sheet(isPresented: $showFeedback) { FeedbackView() }
    }
}
