import SwiftUI

/// The content colours the Android app uses (DESIGN.md). Chrome — bars, sheets, buttons — is the
/// system's own Liquid Glass; these colour what sits on the page: staff, keys, feedback, cards.
/// Feedback sits on a blue / vermilion / amber axis and always travels with a shape: ✓ ✗ ○.
struct Tokens: Equatable {
    let dark: Bool
    let canvas: Color
    let card: Color
    let chip: Color
    let ink: Color
    let text: Color
    let secondary: Color
    let tertiary: Color
    /// The one "now" accent: score cursor, current lesson, selected tab.
    let accent: Color
    let paper: Color
    let music: Color
    let correct: Color
    let wrong: Color
    let missed: Color
    let hex: [String: String]
    /// Text on the accent: the dark theme's accent is light, so its text is dark.
    var onAccent: Color { dark ? canvas : .white }

    static let dark = Tokens(
        dark: true, canvas: "18171C", card: "212025", chip: "2C2B2F", ink: "F4F3F1", text: "D6D5D9", secondary: "A9A8AD",
        tertiary: "86858B", accent: "6FB4D4", paper: "1D1C21", music: "E8E7EA", correct: "62B9A1", wrong: "E8875F", missed: "D2B56B",
    )

    static let light = Tokens(
        dark: false, canvas: "F4F2ED", card: "FBFAF7", chip: "ECEAE5", ink: "1B1A1E", text: "3A393E", secondary: "6A696F",
        tertiary: "8A898F", accent: "2F7FA3", paper: "FBFAF7", music: "1B1A1E", correct: "2F8A71", wrong: "B4532A", missed: "9A7418",
    )

    private init(dark: Bool, canvas: String, card: String, chip: String, ink: String, text: String, secondary: String, tertiary: String,
                 accent: String, paper: String, music: String, correct: String, wrong: String, missed: String) {
        self.dark = dark
        self.canvas = Color(hex: canvas)
        self.card = Color(hex: card)
        self.chip = Color(hex: chip)
        self.ink = Color(hex: ink)
        self.text = Color(hex: text)
        self.secondary = Color(hex: secondary)
        self.tertiary = Color(hex: tertiary)
        self.accent = Color(hex: accent)
        self.paper = Color(hex: paper)
        self.music = Color(hex: music)
        self.correct = Color(hex: correct)
        self.wrong = Color(hex: wrong)
        self.missed = Color(hex: missed)
        hex = ["paper": "#" + paper, "music": "#" + music, "accent": "#" + accent, "correct": "#" + correct, "wrong": "#" + wrong, "missed": "#" + missed]
    }
}

extension Color {
    init(hex: String) {
        let v = UInt32(hex, radix: 16) ?? 0
        self.init(red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255)
    }
}

private struct TokensKey: EnvironmentKey { static let defaultValue = Tokens.dark }
private struct CompactKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    var tokens: Tokens {
        get { self[TokensKey.self] }
        set { self[TokensKey.self] = newValue }
    }

    /// A phone in landscape: little height, so pages drop secondary text.
    var compact: Bool {
        get { self[CompactKey.self] }
        set { self[CompactKey.self] = newValue }
    }
}

/// A design size that still follows Dynamic Type.
private struct ScaledFont: ViewModifier {
    let size: CGFloat
    let weight: Font.Weight
    let design: Font.Design
    @ScaledMetric(relativeTo: .body) private var unit: CGFloat = 100

    func body(content: Content) -> some View {
        content.font(.system(size: size * unit / 100, weight: weight, design: design))
    }
}

extension View {
    func font(size: CGFloat, weight: Font.Weight = .regular, design: Font.Design = .default) -> some View {
        modifier(ScaledFont(size: size, weight: weight, design: design))
    }
}

/// A secondary action in the bar: its name where the bar has room (a large phone, an iPad), its icon on a
/// smaller phone. VoiceOver reads the name either way.
struct BarButton: View {
    let title: String
    let systemImage: String
    let action: () -> Void
    @Environment(\.horizontalSizeClass) private var width

    init(_ title: String, systemImage: String, action: @escaping () -> Void) {
        self.title = title
        self.systemImage = systemImage
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            if width == .regular { Text(title) } else { Image(systemName: systemImage) }
        }
        .accessibilityLabel(title)
    }
}

/// Feedback states. Each one has a colour *and* a shape, so it never relies on red vs green.
enum Mark {
    case correct, wrong, missed, info
    var glyph: String {
        switch self {
        case .correct: "✓"
        case .wrong: "✗"
        case .missed: "○"
        case .info: ""
        }
    }

    var zh: String {
        switch self {
        case .correct: "正确"
        case .wrong: "错误"
        case .missed: "注意"
        case .info: ""
        }
    }

    func color(_ t: Tokens) -> Color {
        switch self {
        case .correct: t.correct
        case .wrong: t.wrong
        case .missed: t.missed
        case .info: t.ink
        }
    }
}

/// One line of feedback, big enough to read from the music stand.
struct FeedbackLine: View {
    let text: String
    let mark: Mark
    var size: CGFloat = 24
    var lines = 1
    @Environment(\.tokens) private var t

    var body: some View {
        HStack(spacing: 10) {
            if mark != .info { Text(mark.glyph).font(size: size * 1.15, weight: .bold) }
            Text(text).font(size: size, weight: .semibold).lineLimit(lines)
        }
        .foregroundStyle(mark.color(t))
        // One element: the sentence, with what the glyph says as its value.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text)
        .accessibilityValue(mark.zh)
    }
}

/// A serif figure over a small label: scores, counts, tempo.
struct Figure: View {
    let value: String
    let label: String
    var size: CGFloat = 34
    var color: Color?
    @Environment(\.tokens) private var t

    var body: some View {
        VStack(spacing: 0) {
            Text(value).font(size: size, weight: .light, design: .serif).foregroundStyle(color ?? t.ink).lineLimit(1)
            Text(label).font(size: 13).foregroundStyle(t.secondary).lineLimit(1)
        }
        .frame(minWidth: 56)
    }
}

/// Serif heading in the direction's title weight.
struct Title: View {
    let text: String
    var size: CGFloat = 26
    var color: Color?
    @Environment(\.tokens) private var t

    init(_ text: String, size: CGFloat = 26, color: Color? = nil) {
        self.text = text
        self.size = size
        self.color = color
    }

    var body: some View {
        Text(text).font(size: size, weight: .light, design: .serif).foregroundStyle(color ?? t.ink).lineLimit(1)
    }
}

/// A rounded card in the page's surface colour.
struct PaperCard<Content: View>: View {
    var padding: CGFloat = 16
    @ViewBuilder let content: Content
    @Environment(\.tokens) private var t

    var body: some View {
        VStack(alignment: .leading, spacing: 8) { content }
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(t.card, in: .rect(cornerRadius: 22))
    }
}

/// The one primary action of an area: a prominent glass capsule.
struct PrimaryButton: View {
    let title: String
    var systemImage: String?
    var enabled = true
    let action: () -> Void
    @Environment(\.tokens) private var t

    init(_ title: String, systemImage: String? = nil, enabled: Bool = true, action: @escaping () -> Void) {
        self.title = title
        self.systemImage = systemImage
        self.enabled = enabled
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Label { Text(title).font(size: 17, weight: .semibold).lineLimit(1) } icon: {
                if let systemImage { Image(systemName: systemImage) }
            }
            .foregroundStyle(enabled ? t.onAccent : t.secondary)
            .frame(minHeight: 32)
        }
        .glassProminentButtonStyle()
        .disabled(!enabled)
    }
}

/// The label of a page's main action in the bar.
struct MainActionLabel: View {
    let title: String
    @Environment(\.tokens) private var t
    @Environment(\.isEnabled) private var enabled

    init(_ title: String) {
        self.title = title
    }

    var body: some View {
        Text(title).fontWeight(.semibold).foregroundStyle(enabled ? t.onAccent : t.secondary)
    }
}

/// A secondary control: a regular glass capsule with an icon and/or text. `selected` makes it prominent.
struct SoftButton: View {
    let title: String?
    var systemImage: String?
    var enabled = true
    var selected = false
    let action: () -> Void
    @Environment(\.tokens) private var t

    init(_ title: String?, systemImage: String? = nil, enabled: Bool = true, selected: Bool = false, action: @escaping () -> Void) {
        self.title = title
        self.systemImage = systemImage
        self.enabled = enabled
        self.selected = selected
        self.action = action
    }

    var body: some View {
        let label = Group {
            if let title, let systemImage {
                Label(title, systemImage: systemImage)
            } else if let title {
                Text(title)
            } else if let systemImage {
                Image(systemName: systemImage)
            }
        }
        .font(size: 16, weight: .medium)
        .lineLimit(1)
        .frame(minHeight: 32)
        let button = Button(action: action) {
            if selected && enabled { label.foregroundStyle(t.onAccent) } else { label }
        }
        .disabled(!enabled)
        if selected { button.glassProminentButtonStyle() } else { button.glassButtonStyle() }
    }
}

/// A square ± button with a large glyph.
struct StepButton: View {
    let glyph: String
    var enabled = true
    let action: () -> Void

    init(_ glyph: String, enabled: Bool = true, action: @escaping () -> Void) {
        self.glyph = glyph
        self.enabled = enabled
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Text(glyph).font(size: 24, weight: .medium).frame(minWidth: 24, minHeight: 32)
        }
        .glassButtonStyle()
        .disabled(!enabled)
    }
}

/// A segmented control. `title` is what VoiceOver calls it.
struct Segments: View {
    let title: String
    let items: [String]
    let selected: Int?
    var enabled = true
    let onSelect: (Int) -> Void

    init(_ title: String, _ items: [String], selected: Int?, enabled: Bool = true, onSelect: @escaping (Int) -> Void) {
        self.title = title
        self.items = items
        self.selected = selected
        self.enabled = enabled
        self.onSelect = onSelect
    }

    var body: some View {
        Picker(title, selection: Binding(get: { selected ?? -1 }, set: { onSelect($0) })) {
            ForEach(items.indices, id: \.self) { Text(items[$0]).tag($0) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .disabled(!enabled)
        .fixedSize()
    }
}

/// A choice in the bar: side by side where the bar is wide (a large phone, an iPad), a menu on a smaller
/// phone, where the segments would push other items off the bar.
struct BarPicker: View {
    let title: String
    let items: [String]
    let selected: Int?
    let onSelect: (Int) -> Void
    @Environment(\.horizontalSizeClass) private var width

    init(_ title: String, _ items: [String], selected: Int?, onSelect: @escaping (Int) -> Void) {
        self.title = title
        self.items = items
        self.selected = selected
        self.onSelect = onSelect
    }

    var body: some View {
        if width == .regular {
            Segments(title, items, selected: selected, onSelect: onSelect)
        } else {
            Menu {
                Picker(title, selection: Binding(get: { selected ?? -1 }, set: { onSelect($0) })) {
                    ForEach(items.indices, id: \.self) { Text(items[$0]).tag($0) }
                }
            } label: {
                Text((selected.map { items[$0] } ?? title) + " ▾")
            }
            .accessibilityLabel(title)
            .accessibilityValue(selected.map { items[$0] } ?? "")
        }
    }
}

/// A chip that toggles.
struct ToggleChip: View {
    let label: String
    let selected: Bool
    var enabled = true
    let action: () -> Void

    init(_ label: String, selected: Bool, enabled: Bool = true, action: @escaping () -> Void) {
        self.label = label
        self.selected = selected
        self.enabled = enabled
        self.action = action
    }

    var body: some View {
        SoftButton((selected ? "✓ " : "") + label, enabled: enabled, selected: selected, action: action)
    }
}

/// A sheet with a title and a Done button, its body a grouped form.
struct SheetForm<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form { content }
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成", systemImage: "checkmark") { dismiss() }
                            .accessibilityIdentifier("sheet_done")
                    }
                }
        }
    }
}

/// A stepper row: title, value, − / +.
struct StepperRow: View {
    let title: String
    var summary: String? = nil
    @Binding var value: Int
    let range: ClosedRange<Int>
    let step: Int

    var body: some View {
        Stepper(value: $value, in: range, step: step) {
            HStack {
                RowLabel(title, summary: summary)
                Spacer()
                Text("\(value)").monospacedDigit().foregroundStyle(.secondary)
            }
        }
    }
}

/// Summary line under a form row's title.
struct RowLabel: View {
    let title: String
    var summary: String?

    init(_ title: String, summary: String? = nil) {
        self.title = title
        self.summary = summary
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
            if let summary { Text(summary).font(.footnote).foregroundStyle(.secondary) }
        }
    }
}

func percentText(_ v: Double?) -> String { v.map { "\(Int($0 * 100))%" } ?? "--" }
