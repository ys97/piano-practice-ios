import SwiftUI

@main
struct PianoPracticeApp: App {
    // Kept, not observed: the scene does not depend on the state's values, so a change to them does not rebuild
    // the scene's root. RootView observes the state.
    @State private var state = AppState()
    @Environment(\.scenePhase) private var phase

    init() {
        // UI tests assert on what is on screen, not on how it got there.
        if TestMode.isOn { UIView.setAnimationsEnabled(false) }
        // Sends crashes earlier launches left; not in tests.
        CrashReporting.start()
    }

    var body: some Scene {
        WindowGroup {
            RootView(state: state, initialTab: AppTab.fromLaunchArguments())
                .onChangeCompat(of: phase, initial: true) { p in
                    switch p {
                    case .active:
                        // A practice instrument: the screen must not dim mid-piece.
                        UIApplication.shared.isIdleTimerDisabled = true
                        state.onForeground()
                    case .background:
                        UIApplication.shared.isIdleTimerDisabled = false
                        state.onBackground()
                    default: break
                    }
                }
        }
    }
}

enum AppTab: String, CaseIterable, Identifiable {
    case live, sight, score, course, interval, metronome
    var id: Self { self }

    var zh: String {
        switch self {
        case .live: "实时"
        case .sight: "识谱"
        case .score: "跟弹"
        case .course: "教程"
        case .interval: "音程"
        case .metronome: "节拍器"
        }
    }

    var systemImage: String {
        switch self {
        case .live: "music.note"
        case .sight: "music.quarternote.3"
        case .score: "music.note.list"
        case .course: "books.vertical"
        case .interval: "tuningfork"
        case .metronome: "metronome"
        }
    }

    /// `-tab score` opens a tab directly (used for screenshots).
    static func fromLaunchArguments() -> AppTab {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-tab"), i + 1 < args.count else { return .live }
        return AppTab(rawValue: args[i + 1]) ?? .live
    }
}

/// Sheets the shared toolbar opens.
@MainActor
final class Chrome: ObservableObject {
    // `-sheet settings` / `-sheet devices` opens one at launch (used for screenshots).
    @Published var showDevices = Chrome.launchSheet == "devices"
    @Published var showSettings = Chrome.launchSheet == "settings"
    @Published var toast: String?
    private var toastTask: Task<Void, Never>?

    private static var launchSheet: String? {
        let args = ProcessInfo.processInfo.arguments
        return args.firstIndex(of: "-sheet").flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil }
    }

    func show(_ message: String) {
        toast = message
        toastTask?.cancel()
        toastTask = Task {
            try? await Task.sleep(for: .seconds(3))
            if !Task.isCancelled { toast = nil }
        }
    }
}

/// The pages' models, kept for the life of the app, so a page is as you left it when you come back to it.
@MainActor
final class Pages: ObservableObject {
    let sight = SightModel()
    let interval = IntervalModel()
    let metronome = MetronomeModel()
    let score: ScoreModel
    let course = CourseModel()

    init(state: AppState) {
        score = ScoreModel(state: state)
    }
}

struct RootView: View {
    @ObservedObject var state: AppState
    @State var tab: AppTab
    @StateObject private var chrome = Chrome()
    @StateObject private var pages: Pages
    @Environment(\.colorScheme) private var systemScheme
    @Environment(\.verticalSizeClass) private var vertical

    init(state: AppState, initialTab: AppTab = .live) {
        _state = ObservedObject(wrappedValue: state)
        _tab = State(initialValue: initialTab)
        // Built once, when the view first appears; a later init of RootView does not build the models again.
        _pages = StateObject(wrappedValue: Pages(state: state))
    }

    private var scheme: ColorScheme? {
        switch state.settings.appearance {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }

    var body: some View {
        let dark = (scheme ?? systemScheme) == .dark
        // A rail on the leading edge, not the system tab bar: in landscape the tab bar and the navigation bar
        // together take 142 pt of an iPhone's 402 pt, and the tab bar holds five of the six pages. The rail
        // spends width instead, and sits under the left thumb.
        HStack(spacing: 0) {
            Rail(tab: $tab)
            NavigationStack { pageChrome(tab, dark: dark) }
                .id(tab)
        }
        .background(dark ? Tokens.dark.canvas : Tokens.light.canvas)
        // The landscape layout holds text up to this size. The sheets, attached below, are not limited.
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        // Inside the environment modifiers below, so the sheets get the accent and tokens too.
        .sheet(isPresented: $chrome.showDevices) { DevicesSheet(state: state) }
        .sheet(isPresented: $chrome.showSettings) { SettingsSheet(state: state) }
        .tint(dark ? Tokens.dark.accent : Tokens.light.accent)
        .environmentObject(chrome)
        .environment(\.tokens, dark ? .dark : .light)
        .environment(\.compact, vertical == .compact)
        .preferredColorScheme(scheme)
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        // The on-screen keys reach the bottom edge: a swipe there should not leave the app at once.
        .defersSystemGestures(on: .bottom)
        .overlay(alignment: .bottom) {
            if let toast = chrome.toast {
                Text(toast)
                    .font(.callout.weight(.medium))
                    .padding(.horizontal, 20)
                    .padding(.vertical, 12)
                    .glassBackground(in: .capsule)
                    .padding(.bottom, 72)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .accessibilityIdentifier("toast")
            }
        }
        .animation(.snappy, value: chrome.toast)
        .onChangeCompat(of: state.midi.state.status) { s in
            switch s {
            case .lost: chrome.show("\(state.midi.state.lost ?? "MIDI 键盘") 已断开，插回后会自动重连")
            case .connected: chrome.show("已连接 \(state.midi.state.connected?.name ?? "MIDI 键盘")")
            default: break
            }
        }
    }

    private func pageChrome(_ t: AppTab, dark: Bool) -> some View {
        page(t)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(dark ? Tokens.dark.canvas : Tokens.light.canvas)
            // The rail names the page; the bar keeps its width for the page's controls.
            .navigationTitle(t.zh)
            .barTitleRemoved()
    }

    @ViewBuilder
    private func page(_ t: AppTab) -> some View {
        switch t {
        case .live: LiveScreen(state: state)
        case .sight: SightReadingScreen(state: state, model: pages.sight)
        case .score: ScoreScreen(state: state, model: pages.score)
        case .course: CourseScreen(state: state, model: pages.course) { tab = .score }
        case .interval: IntervalScreen(state: state, model: pages.interval)
        case .metronome: MetronomeScreen(state: state, model: pages.metronome)
        }
    }
}

/// The six pages on the leading edge: one glass panel, each page an icon with its name, the current one filled.
private struct Rail: View {
    @Binding var tab: AppTab
    @Environment(\.tokens) private var t

    var body: some View {
        GeometryReader { geo in
            let item = min(64, max(44, (geo.size.height - 28) / CGFloat(AppTab.allCases.count) - 2))
            VStack(spacing: 2) {
                ForEach(AppTab.allCases) { page in
                    let selected = tab == page
                    Button { tab = page } label: {
                        VStack(spacing: 3) {
                            Image(systemName: page.systemImage).font(.system(size: 19)).frame(height: 22)
                            Text(page.zh).font(.caption2.weight(.medium)).lineLimit(1).minimumScaleFactor(0.8)
                        }
                        .foregroundStyle(selected ? t.accent : t.text)
                        .frame(width: 60, height: item)
                        .background(selected ? t.accent.opacity(0.18) : .clear, in: .rect(cornerRadius: 18))
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(page.zh)
                    .accessibilityAddTraits(selected ? [.isSelected] : [])
                    .accessibilityIdentifier("tab_\(page.rawValue)")
                }
            }
            .padding(4)
            .glassBackground(in: .rect(cornerRadius: 22))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 68)
        .padding(.leading, 4)
        .padding(.trailing, 8)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("页面")
        .accessibilityIdentifier("rail")
    }
}

/// MIDI status and settings, at the trailing end of every page's toolbar.
/// Pages pick it on iOS 26 and later, and `SharedToolbarItems` alone before.
@available(iOS 26, *)
struct SharedToolbar: ToolbarContent {
    let state: AppState

    var body: some ToolbarContent {
        ToolbarSpacer(.fixed, placement: .topBarTrailing)
        SharedToolbarItems(state: state)
    }
}

/// The MIDI status and settings buttons, sharing one glass capsule on iOS 26 and later.
///
/// A toolbar's content cannot branch on the system version before iOS 17.5 (`if #available` in a toolbar builder
/// may crash on older systems), so pages branch where they attach the toolbar, and every version shares the items.
struct SharedToolbarItems: ToolbarContent {
    @ObservedObject var state: AppState
    @EnvironmentObject private var chrome: Chrome
    @Environment(\.compact) private var compact
    @Environment(\.tokens) private var t

    var body: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            let (mark, color, text) = status
            Button { chrome.showDevices = true } label: {
                HStack(spacing: 6) {
                    // A filled dot when connected, a ring when waiting, a cross when lost — never colour alone.
                    Text(mark).font(.body.weight(.bold)).foregroundStyle(color)
                    // A phone has no room for the device's name; it is one tap away.
                    Text(compact ? "MIDI" : text).font(.subheadline).lineLimit(1).frame(maxWidth: 140)
                }
            }
            .accessibilityLabel("MIDI 键盘")
            .accessibilityValue(text)
            .accessibilityIdentifier("midi_status")
            Button("设置", systemImage: "gearshape") { chrome.showSettings = true }
                .accessibilityIdentifier("settings")
        }
    }

    private var status: (String, Color, String) {
        let midi = state.midi.state
        if !midi.supported { return ("○", t.tertiary, "屏幕琴键") }
        switch midi.status {
        case .connected: return ("●", t.correct, midi.connected?.short ?? "MIDI")
        case .connecting: return ("◌", t.missed, "正在连接…")
        case .lost: return ("✗", t.wrong, "已断开")
        case .noDevice: return ("○", t.secondary, "未连接 MIDI 键盘")
        }
    }
}
