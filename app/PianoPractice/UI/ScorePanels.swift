import SwiftUI
import UniformTypeIdentifiers
import WebKit
import os

/// One line of a pass result: the two scores and how far off the beat.
func resultLine(_ r: PassResult) -> String {
    var s = "音准 \(r.pitch)"
    if let v = r.rhythm { s += " · 节奏 \(v)" }
    if let v = r.holdAccuracy { s += " · 保持 \(v)%" }
    s += " · 总分 \(r.overall)（漏弹 \(r.misses) 错 \(r.wrongs)"
    if let v = r.meanAbsDeviationMs { s += "，平均偏差 \(v) ms" }
    return s + "）"
}

/// Errors per measure; tapping one loops that measure. The ramp runs from paper to the wrong colour in one hue,
/// and every cell prints its count, so it reads without telling colours apart.
struct Heatmap: View {
    let errors: [Int]
    let loop: Measures?
    var numbers = MeasureNumbers()
    let onPick: (Int) -> Void
    @Environment(\.tokens) private var t

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 3) {
                ForEach(errors.indices, id: \.self) { m in
                    let e = errors[m]
                    let level = heatLevel(e)
                    let ink = level >= 2 ? Color.white : t.ink
                    Button { onPick(m) } label: {
                        VStack(spacing: 0) {
                            Text(numbers.label(m)).font(size: 11).foregroundStyle(ink.opacity(0.75))
                            Text(e > 0 ? "\(e)" : "·").font(size: 16, weight: .bold).foregroundStyle(ink)
                        }
                        .frame(width: 44, height: 44)
                        .background(t.chip.blend(with: t.wrong, by: [0, 0.3, 0.6, 0.95][level]), in: .rect(cornerRadius: 6))
                        .overlay { if let loop, loop.contains(m) { RoundedRectangle(cornerRadius: 6).stroke(t.accent, lineWidth: 2.5) } }
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("heatmap_cell_\(m)")
                }
            }
        }
        .accessibilityIdentifier("heatmap")
    }
}

/// Volume and mute for one accompaniment part.
struct VolumeRow: View {
    let title: String
    let volume: Int
    let on: Bool
    let onVolume: (Int) -> Void
    let onToggle: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading) {
            Toggle(isOn: Binding(get: { on }, set: { onToggle($0) })) {
                HStack {
                    Text(title)
                    Spacer()
                    Text(on ? "\(volume)" : "静音").foregroundStyle(.secondary).monospacedDigit()
                }
            }
            Slider(value: Binding(get: { Double(volume) }, set: { onVolume(Int($0.rounded())) }), in: 0...100)
                .disabled(!on)
        }
    }
}

/// A standard MIDI file for the share sheet's "save to Files".
struct MidiFile: FileDocument {
    static let readableContentTypes = [UTType.midi]
    let data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}

/// Every saved pass of the piece, newest first, with replay and .mid export.
struct HistorySheet: View {
    let attempts: [Attempt]
    let measures: Int
    var numbers = MeasureNumbers()
    let pieceName: String
    let onReplay: (Attempt) -> Void
    @State private var exporting: MidiFile?
    @State private var exportName = ""
    @State private var exportStatus: String?
    @Environment(\.tokens) private var t

    var body: some View {
        SheetForm(title: "练习记录（\(attempts.count) 遍）") {
            if let exportStatus { Text(exportStatus).foregroundStyle(.secondary) }
            if attempts.isEmpty {
                Text("还没有记录。弹完一遍后会自动保存。").foregroundStyle(t.secondary)
            }
            ForEach(Array(attempts.reversed().prefix(60).enumerated()), id: \.offset) { _, a in
                Section {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            let mode = a.tempoMode ? "按速度 \(a.percent)%" : a.result.rhythm != nil ? "弹性 \(a.percent)%" : "等待模式"
                            let date = Date(timeIntervalSince1970: Double(a.at) / 1000).formatted(.dateTime.month(.defaultDigits).day().hour().minute())
                            Text("\(date) · \(mode) · \(a.hands.zh)" + (a.loop.map { " · " + numbers.span($0.lowerBound, $0.upperBound) } ?? ""))
                                .font(size: 13).foregroundStyle(t.secondary)
                            Text(resultLine(a.result)).font(size: 16, weight: .semibold).foregroundStyle(t.ink)
                        }
                        Spacer()
                        if let rec = a.recording {
                            Button("回放") { onReplay(a) }.glassButtonStyle()
                            Button("导出 MIDI") {
                                exportName = "\(pieceName)-\(a.at).mid"
                                exporting = MidiFile(data: SmfWriter.write(rec))
                            }
                            .glassButtonStyle()
                        }
                    }
                    Heatmap(errors: Array(a.result.measureErrors.prefix(measures)), loop: a.loop, numbers: numbers) { _ in }
                }
            }
        }
        .fileExporter(isPresented: Binding(get: { exporting != nil }, set: { if !$0 { exporting = nil } }), document: exporting,
                      contentType: .midi, defaultFilename: exportName) { r in
            switch r {
            case .success: exportStatus = "已导出 MIDI 文件"
            case let .failure(e):
                // The system's message is for the log; the sheet says it in words.
                Logger(subsystem: "com.nimrc.piano", category: "Score").error("MIDI export failed: \(e.localizedDescription, privacy: .public)")
                exportStatus = "没能导出，请再试一次。"
            }
        }
    }
}

/// Puts a retained web view into the hierarchy; it moves to whichever host is on screen.
struct WebViewHost: UIViewRepresentable {
    let view: WKWebView
    var hidden = false

    func makeUIView(context: Context) -> WebHostView {
        let host = WebHostView()
        host.clipsToBounds = true
        return host
    }

    func updateUIView(_ host: WebHostView, context: Context) {
        if view.superview !== host {
            view.removeFromSuperview()
            // A new host is not laid out yet. The web view keeps its size until the host has one: a page laid out
            // at zero width even for a moment, as when it is shown again, draws the score zero wide.
            view.frame.origin = .zero
            view.autoresizingMask = []
            host.addSubview(view)
            host.setNeedsLayout()
        }
        view.isHidden = hidden
    }
}

/// Sizes its web view to its own bounds once it has any.
final class WebHostView: UIView {
    override func layoutSubviews() {
        super.layoutSubviews()
        guard !bounds.isEmpty else { return }
        for v in subviews where v.frame != bounds { v.frame = bounds }
    }
}

/// The robot hands over the score during the demo: a window dragged anywhere over it, and tucked into the
/// left or right edge (with the ‹ › button, or by dragging it mostly past the edge), where only a tab is left
/// to bring it back. A hidden window takes no touches, so it never steals a tap or a scroll from the score.
struct RobotHandsWindow: View {
    @ObservedObject var robot: HandsWeb
    let shown: Bool
    let place: HandsPlace
    let area: CGSize
    let onPlace: (HandsPlace) -> Void
    @State private var drag: CGSize = .zero
    @State private var tabDrag: CGFloat = 0
    @Environment(\.compact) private var compact
    @Environment(\.tokens) private var t

    private let margin: CGFloat = 12

    var body: some View {
        let w = min(area.width * 0.45, compact ? 300 : 480)
        let h = w / 2.1
        let freeX = max(1, area.width - w - 2 * margin)
        let freeY = max(1, area.height - h - 2 * margin)
        let base = CGPoint(x: margin + CGFloat(place.x) * freeX, y: margin + CGFloat(place.y) * freeY)
        let pos = CGPoint(x: min(area.width - 0.4 * w, max(-0.6 * w, base.x + drag.width)), y: min(margin + freeY, max(margin, base.y + drag.height)))
        let floating = shown && place.dock == 0

        ZStack(alignment: .topLeading) {
            ZStack {
                WebViewHost(view: robot.view, hidden: !floating)
                if floating {
                    Color.clear.contentShape(.rect)
                        .gesture(DragGesture()
                            .onChanged { drag = $0.translation }
                            .onEnded { _ in
                                let dock = pos.x < -0.35 * w ? -1 : pos.x + w > area.width + 0.35 * w ? 1 : 0
                                onPlace(HandsPlace(x: Float(min(1, max(0, (pos.x - margin) / freeX))), y: Float(min(1, max(0, (pos.y - margin) / freeY))), dock: dock))
                                drag = .zero
                            })
                    if robot.planState == .planning {
                        Text("指法规划中…").font(size: 12).foregroundStyle(.white)
                            .padding(.horizontal, 10).padding(.vertical, 4)
                            .background(.black.opacity(0.65), in: .rect(cornerRadius: 10))
                            .padding(8)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                    }
                    // Tuck into the nearer edge.
                    let toLeft = pos.x + w / 2 < area.width / 2
                    Button { onPlace(HandsPlace(x: place.x, y: place.y, dock: toLeft ? -1 : 1)) } label: {
                        Image(systemName: toLeft ? "chevron.backward" : "chevron.forward").frame(width: 22, height: 22)
                    }
                    .glassButtonStyle()
                    .accessibilityLabel("收起机器手")
                    .padding(6)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: toLeft ? .topLeading : .topTrailing)
                }
            }
            .frame(width: w, height: h)
            .background(floating ? Color(hex: "15110E") : .clear, in: .rect(cornerRadius: 14))
            .clipShape(.rect(cornerRadius: 14))
            .offset(x: pos.x, y: pos.y)
            .allowsHitTesting(floating)
            .accessibilityIdentifier("robot_hands")

            if shown && place.dock != 0 {
                let left = place.dock < 0
                let tabH: CGFloat = 76
                let tabY = min(margin + freeY + h - tabH, max(0, margin + CGFloat(place.y) * freeY + (h - tabH) / 2 + tabDrag))
                Button { onPlace(HandsPlace(x: place.x, y: place.y, dock: 0)) } label: {
                    Image(systemName: left ? "chevron.forward" : "chevron.backward").frame(width: 20, height: tabH - 16)
                }
                .glassButtonStyle()
                .accessibilityLabel("展开机器手")
                .simultaneousGesture(DragGesture()
                    .onChanged { tabDrag = $0.translation.height }
                    .onEnded { _ in
                        onPlace(HandsPlace(x: place.x, y: Float(min(1, max(0, (tabY - (h - tabH) / 2 - margin) / freeY))), dock: place.dock))
                        tabDrag = 0
                    })
                .offset(x: left ? 0 : area.width - 44, y: tabY)
            }
        }
        .frame(width: area.width, height: area.height, alignment: .topLeading)
    }
}
