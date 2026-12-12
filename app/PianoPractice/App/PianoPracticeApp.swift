import SwiftUI

@main
struct PianoPracticeApp: App {
    @State private var state = AppState()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            RootView(state: state, initialTab: AppTab.fromLaunchArguments())
                .onChange(of: phase, initial: true) { _, p in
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
@Observable
final class Chrome {
    // `-sheet settings` / `-sheet devices` opens one at launch (used for screenshots).
    var showDevices = Chrome.launchSheet == "devices"
    var showSettings = Chrome.launchSheet == "settings"
    var toast: String?
    @ObservationIgnored private var toastTask: Task<Void, Never>?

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

struct RootView: View {
    let state: AppState
    @State var tab: AppTab
    @State private var chrome = Chrome()
    @Environment(\.colorScheme) private var systemScheme
    @Environment(\.verticalSizeClass) private var vertical

    init(state: AppState, initialTab: AppTab = .live) {
        self.state = state
        _tab = State(initialValue: initialTab)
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
        // A rail of system glass buttons rather than a tab bar: the iPhone tab bar holds five tabs (two would go
        // to 更多 behind a second navigation bar), and the iPad's top tab bar or sidebar crowds out the toolbar.
        HStack(spacing: 0) {
            Rail(tab: $tab)
            NavigationStack { pageChrome(tab, dark: dark) }
                .id(tab)
        }
        .background(dark ? Tokens.dark.canvas : Tokens.light.canvas)
        // Inside the environment modifiers below, so the sheets get the accent and tokens too.
        .sheet(isPresented: $chrome.showDevices) { DevicesSheet(state: state) }
        .sheet(isPresented: $chrome.showSettings) { SettingsSheet(state: state) }
        .tint(dark ? Tokens.dark.accent : Tokens.light.accent)
        .environment(chrome)
        .environment(\.tokens, dark ? .dark : .light)
        .environment(\.compact, vertical == .compact)
        .preferredColorScheme(scheme)
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .overlay(alignment: .bottom) {
            if let toast = chrome.toast {
                Text(toast)
                    .font(.system(size: 16, weight: .medium))
                    .padding(.horizontal, 20)
                    .padding(.vertical, 12)
                    .glassEffect(.regular, in: .capsule)
                    .padding(.bottom, 72)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.snappy, value: chrome.toast)
        .onChange(of: state.midi.state.status) { _, s in
            switch s {
            case .lost: chrome.show("\(state.midi.state.lost ?? "MIDI 设备") 已断开，插回后会自动重连")
            case .connected: chrome.show("已连接 \(state.midi.state.connected?.name ?? "MIDI")")
            default: break
            }
        }
    }

    private func pageChrome(_ t: AppTab, dark: Bool) -> some View {
        page(t)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(dark ? Tokens.dark.canvas : Tokens.light.canvas)
            // The rail names the page; the bar's room goes to the page's own controls.
            .navigationTitle(t == .live ? t.zh : "")
            .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder
    private func page(_ t: AppTab) -> some View {
        switch t {
        case .live: LiveScreen(state: state)
        case .sight: SightReadingScreen(state: state)
        case .score: ScoreScreen(state: state)
        case .course: CourseScreen(state: state) { tab = .score }
        case .interval: IntervalScreen(state: state)
        case .metronome: MetronomeScreen(state: state)
        }
    }
}

/// The six pages as a rail of system glass buttons; icons only on a phone, as on Android.
private struct Rail: View {
    @Binding var tab: AppTab
    @Environment(\.compact) private var compact

    var body: some View {
        GlassEffectContainer(spacing: 8) {
            VStack(spacing: 8) {
                ForEach(AppTab.allCases) { t in
                    let button = Button { tab = t } label: {
                        VStack(spacing: 2) {
                            Image(systemName: t.systemImage).font(.system(size: 20))
                            if !compact { Text(t.zh).font(.system(size: 12, weight: .medium)) }
                        }
                        .frame(width: compact ? 44 : 56, height: compact ? 36 : 52)
                    }
                    .accessibilityLabel(t.zh)
                    .accessibilityIdentifier("rail_\(t.rawValue)")
                    if tab == t { button.buttonStyle(.glassProminent) } else { button.buttonStyle(.glass) }
                }
            }
        }
        .padding(.horizontal, 8)
        .frame(maxHeight: .infinity)
    }
}

/// MIDI status and settings, on every page's toolbar.
struct SharedToolbar: ToolbarContent {
    let state: AppState
    @Environment(Chrome.self) private var chrome
    @Environment(\.compact) private var compact
    @Environment(\.tokens) private var t

    var body: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Button { chrome.showDevices = true } label: { status }
                .accessibilityIdentifier("midi_status")
        }
        ToolbarSpacer(.fixed, placement: .topBarTrailing)
        ToolbarItem(placement: .topBarTrailing) {
            Button("设置", systemImage: "gearshape") { chrome.showSettings = true }
                .accessibilityIdentifier("settings")
        }
    }

    /// A filled dot when connected, a ring when waiting, a cross when lost — never colour alone.
    private var status: some View {
        let midi = state.midi.state
        let (mark, color, text): (String, Color, String) =
            if !midi.supported { ("○", t.tertiary, "屏幕键盘") }
            else if midi.status == .connected { ("●", t.correct, midi.connected?.short ?? "MIDI") }
            else if midi.status == .connecting { ("◌", t.missed, "正在连接…") }
            else if midi.status == .lost { ("✗", t.wrong, "已断开") }
            else { ("○", t.secondary, "未连接 MIDI") }
        return HStack(spacing: 8) {
            Text(mark).font(.system(size: 18, weight: .bold)).foregroundStyle(color)
            // On a phone the glyph alone says it; the name is one tap away.
            if !compact { Text(text).font(.system(size: 15)).lineLimit(1).frame(maxWidth: 140) }
        }
        .padding(.horizontal, 4)
    }
}
