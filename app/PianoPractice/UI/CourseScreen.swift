import SwiftUI
import UniformTypeIdentifiers
import os

private let courseLog = Logger(subsystem: "com.nimrc.piano", category: "Course")

/// Reads a file the user picked in the document picker.
func readPicked(_ url: URL) throws -> Data {
    let scoped = url.startAccessingSecurityScopedResource()
    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
    return try Data(contentsOf: url)
}

/// 教程 state that outlives the page: the chosen pack, the last error, where the list was.
@MainActor
final class CourseModel: ObservableObject {
    private let prefs = TestMode.defaults("course_prefs")
    @Published private(set) var selectedPackId: String?
    @Published var packVersion = 0
    @Published var error: String?
    @Published var topItem: String?

    init() {
        selectedPackId = prefs.string(forKey: "selected_pack_id")
    }

    func selectPack(_ id: String?) {
        selectedPackId = id
        if let id { prefs.set(id, forKey: "selected_pack_id") } else { prefs.removeObject(forKey: "selected_pack_id") }
    }
}

/// 教程: the chosen book's pieces from its index.json with their progress; tapping one opens it in 跟弹.
struct CourseScreen: View {
    @ObservedObject var state: AppState
    @ObservedObject var model: CourseModel
    let onOpen: () -> Void
    @State private var picking = false
    @State private var showPacks = false
    @State private var jumping = false
    @State private var importing = false
    @Environment(\.tokens) private var t
    @Environment(\.compact) private var compact
    @Environment(\.horizontalSizeClass) private var width

    private func select(_ cb: CourseBook) {
        model.error = nil
        if let b = cb.builtin {
            model.selectPack(nil)
            state.selectBook(b)
        } else {
            model.selectPack(cb.id)
        }
    }

    private func open(_ book: CourseBook, _ entries: [CourseEntry], _ i: Int) {
        if let b = book.builtin {
            if state.openCourse(b, i) { onOpen() } else { cannotOpen(book, entries[i]) }
            return
        }
        guard entries.indices.contains(i) else { return }
        let e = entries[i]
        guard let data = state.coursePacks.readScoreData(book, e.file, openBundled: AppState.bundled), let xml = try? MusicXml.decode(data) else {
            cannotOpen(book, e)
            return
        }
        state.setPiece(Piece(key: e.storeKey, name: e.label, xml: xml, quarterBpm: e.bpm, hand: e.studentHand))
        var c = state.store.course(book.id)
        c.lastOpened = e.id
        state.store.saveCourse(book.id, c)
        onOpen()
    }

    /// The file name is for the log; the page says it in words.
    private func cannotOpen(_ book: CourseBook, _ e: CourseEntry) {
        courseLog.error("cannot open \(book.id, privacy: .public)/\(e.file, privacy: .public)")
        model.error = "这首曲子打不开，先练下一首吧。"
    }

    var body: some View {
        let _ = model.packVersion
        let error = model.error
        let allBooks = state.coursePacks.list()
        // A stored selected_pack_id of a built-in id (an older import of 小汤2) opens the built-in book.
        let activeBook = model.selectedPackId.flatMap { id in Book.of(id)?.courseBook ?? allBooks.first { $0.id == id } } ?? state.book.courseBook
        let entries = activeBook.builtin.map(state.course) ?? state.coursePacks.entries(activeBook) { p in AppState.bundled(p).flatMap { String(data: $0, encoding: .utf8) } }
        let settings = state.settings
        let _ = state.store.version
        let course = state.store.course(activeBook.id)
        let stats = state.store.stats()
        let progress = entries.enumerated().map { i, e in progressOf(i, state.store.piece(e.storeKey), course, settings.pass, e.targetBpm) }
        let current = currentEntry(entries, course) { progress[$0] }
        let targetIndex = current ?? reviewEntry(entries, { state.store.piece($0.storeKey) }, settings.pass)
        let passed = progress.count { $0.status == .passed }
        let groups = CourseIndex.groups(entries)
        let inView = model.topItem.flatMap { id in groups.firstIndex { g in g.members.contains { $0.entry.id == id } || "h-" + (g.members.first?.entry.id ?? "") == id } }

        return Group {
            if entries.isEmpty {
                VStack(spacing: 8) {
                    Title("这本教程还没有曲子", size: 30)
                    Text("换一本教程，或导入你自己的教程。").foregroundStyle(t.secondary)
                    SoftButton("选择教程") { showPacks = true }
                }
            } else {
                GeometryReader { geo in
                    ScrollViewReader { proxy in
                        ScrollView {
                            let columns = Array(repeating: GridItem(.flexible(), spacing: 10), count: geo.size.width > 1000 ? 2 : 1)
                            LazyVGrid(columns: columns, spacing: 10) {
                                Section {
                                    ForEach(groups.indices, id: \.self) { gi in
                                        let g = groups[gi]
                                        if g.headed {
                                            Section {
                                                ForEach(g.members, id: \.entry.id) { m in
                                                    EntryCard(entry: m.entry, progress: progress[m.index], current: m.index == current) { open(activeBook, entries, m.index) }
                                                        .id(m.entry.id)
                                                        .reportsScrollPosition(m.entry.id)
                                                }
                                            } header: {
                                                Title(g.title, size: 22).frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 8).padding(.top, 10)
                                                    .id("h-" + g.members[0].entry.id)
                                                    .reportsScrollPosition("h-" + g.members[0].entry.id)
                                            }
                                        } else {
                                            ForEach(g.members, id: \.entry.id) { m in
                                                EntryCard(entry: m.entry, progress: progress[m.index], current: m.index == current) { open(activeBook, entries, m.index) }
                                                    .id(m.entry.id)
                                                    .reportsScrollPosition(m.entry.id)
                                            }
                                        }
                                    }
                                } header: {
                                    Hero(book: activeBook, entries: entries, progress: progress, current: current, targetIndex: targetIndex, passed: passed, stats: stats,
                                         criteria: criteriaText(settings.pass), error: error) { if let i = targetIndex { open(activeBook, entries, i) } }
                                }
                            }
                            .scrollTargetLayoutCompat()
                            .padding(.horizontal, 12)
                            .padding(.bottom, 24)
                        }
                        .scrollPositionCompat(id: $model.topItem, proxy: proxy)
                        .sheet(isPresented: $jumping) {
                            NavigationStack {
                                ScrollView {
                                    SectionGrid(groups: groups, progress: progress, inView: inView) { gi in
                                        jumping = false
                                        let g = groups[gi]
                                        proxy.scrollTo(g.headed ? "h-" + g.members[0].entry.id : g.members[0].entry.id, anchor: .top)
                                    }
                                    .padding()
                                }
                                .navigationTitle("跳到")
                                .navigationBarTitleDisplayMode(.inline)
                            }
                            .presentationDetents([.medium, .large])
                        }
                    }
                }
            }
        }
        .apply { withToolbar($0, BarInfo(book: activeBook, passed: passed, entries: entries.count, groups: groups, inView: inView)) }
        .sheet(isPresented: $picking) {
            SheetForm(title: "已学到哪一首？") {
                Text("选中的这一首和它前面的都会标成已过关。").foregroundStyle(.secondary)
                Section {
                    Button("清除标记") {
                        var c = course
                        c.learnedThrough = -1
                        state.store.saveCourse(activeBook.id, c)
                        picking = false
                    }
                    ForEach(entries.indices, id: \.self) { i in
                        Button {
                            var c = course
                            c.learnedThrough = i
                            state.store.saveCourse(activeBook.id, c)
                            picking = false
                        } label: {
                            HStack {
                                Text(entries[i].label)
                                Spacer()
                                if i <= course.learnedThrough { Text("✓").bold().foregroundStyle(t.correct) }
                            }
                        }
                        .tint(.primary)
                    }
                }
            }
        }
        .sheet(isPresented: $showPacks) {
            SheetForm(title: "教程") {
                if let error { FeedbackLine(text: error, mark: .wrong, size: 15, lines: 2) }
                Section("全部教程") {
                    ForEach(allBooks, id: \.id) { b in
                        HStack {
                            Button {
                                select(b)
                                showPacks = false
                            } label: { RowLabel(b.zh, summary: b.title) }
                                .tint(.primary)
                            Spacer()
                            if b.id == activeBook.id { Text("● 当前").font(size: 14, weight: .semibold).foregroundStyle(t.accent) }
                            if b.builtin == nil {
                                Button("删除", role: .destructive) {
                                    state.coursePacks.delete(b.id)
                                    if model.selectedPackId == b.id { model.selectPack(nil) }
                                    model.packVersion += 1
                                }
                                .glassButtonStyle()
                            }
                        }
                    }
                }
                Section("导入的教程") {
                    Button { importing = true } label: { RowLabel("导入教程", summary: "选一个 .zip 压缩包，里面是这本教程的乐谱和目录。") }
                        .tint(.primary)
                }
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.zip]) { result in
                do {
                    let url = try result.get()
                    let imported = try state.coursePacks.importZip(fileName: url.lastPathComponent, zipData: readPicked(url))
                    model.error = nil
                    model.packVersion += 1
                    model.selectPack(imported.id)
                    showPacks = false
                } catch {
                    courseLog.error("course import failed: \(error.localizedDescription, privacy: .public)")
                    model.error = "这个压缩包里没找到能用的教程。"
                }
            }
        }
    }

    /// What the bar shows, worked out with the page.
    private struct BarInfo {
        let book: CourseBook
        let passed: Int
        let entries: Int
        let groups: [CourseGroup]
        let inView: Int?
    }

    // The bar, by the system's version: the items are the same; iOS 26 and 27 add how the bar treats them.
    @ViewBuilder
    private func withToolbar(_ page: some View, _ bar: BarInfo) -> some View {
        if #available(iOS 27, *) {
            page.toolbar {
                bookItem(bar)
                    // The segments draw their own glass; the bar's shared glass is for the button (see MetronomeScreen).
                    .sharedBackgroundVisibility(bar.book.builtin != nil ? .hidden : .automatic)
                // A smaller phone's bar has no room for it; the card below counts the same.
                if width == .regular {
                    passedItem(bar)
                        .sharedBackgroundVisibility(.hidden)
                }
                // On a bar too narrow for everything, the system moves items into 更多, lowest priority first.
                jumpItem(bar)
#if compiler(>=6.4)
                    .visibilityPriority(.high)
#endif
                learnedItem(bar)
#if compiler(>=6.4)
                    .visibilityPriority(.low)
#endif
                packsItem
                SharedToolbar(state: state)
            }
        } else if #available(iOS 26, *) {
            page.toolbar {
                bookItem(bar)
                    .sharedBackgroundVisibility(bar.book.builtin != nil ? .hidden : .automatic)
                if width == .regular {
                    passedItem(bar)
                        .sharedBackgroundVisibility(.hidden)
                }
                jumpItem(bar)
                learnedItem(bar)
                packsItem
                SharedToolbar(state: state)
            }
        } else {
            page.toolbar {
                bookItem(bar)
                if width == .regular { passedItem(bar) }
                jumpItem(bar)
                learnedItem(bar)
                packsItem
                SharedToolbarItems(state: state)
            }
        }
    }

    private func bookItem(_ bar: BarInfo) -> some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            if let b = bar.book.builtin {
                Segments("教程", Book.allCases.map(\.zh), selected: Book.allCases.firstIndex(of: b)) { select(Book.allCases[$0].courseBook) }
                    .accessibilityIdentifier("course_book")
            } else {
                Button("\(bar.book.zh) ▾") { showPacks = true }
                    .accessibilityIdentifier("course_book")
            }
        }
    }

    private func passedItem(_ bar: BarInfo) -> some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Text("已过关 \(bar.passed) / \(bar.entries)").font(.subheadline).foregroundStyle(t.secondary).fixedSize().padding(.horizontal, 8)
        }
    }

    private func jumpItem(_ bar: BarInfo) -> some ToolbarContent {
        let groups = bar.groups, inView = bar.inView
        return ToolbarItem(placement: .topBarTrailing) {
            Button { jumping = true } label: {
                // The heading in view; a long one must not push the other items off the bar.
                Text((inView.map { groups[$0].title } ?? "目录") + " ▾").lineLimit(1).frame(maxWidth: compact ? 110 : 220)
            }
            .disabled(groups.isEmpty)
            .accessibilityLabel("目录")
            .accessibilityValue(inView.map { groups[$0].title } ?? "")
            .accessibilityIdentifier("course_jump")
        }
    }

    private func learnedItem(_ bar: BarInfo) -> some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Button("已学到…") { picking = true }
                .disabled(bar.entries == 0)
                .accessibilityIdentifier("course_learned")
        }
    }

    private var packsItem: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Button("教程", systemImage: "ellipsis") { showPacks = true }
                .accessibilityIdentifier("course_packs")
        }
    }

    private func criteriaText(_ p: PassCriteria) -> String {
        "过关标准：按速度模式\(p.requireBothHands ? "、双手" : "")、\(p.percent == 100 ? "原速" : "\(p.percent)% 速度")、总分 ≥ \(p.score)"
    }
}

// MARK: - Scroll position before iOS 17

/// True before iOS 17, which has no `scrollPosition(id:)`: the list then reports where its items are itself.
private let legacyScrollPosition: Bool = {
    if #available(iOS 17, *) { return false } else { return true }
}()

private let courseScrollSpace = "course_scroll"

/// Where each item with a scroll id sits in the scroll view, before iOS 17.
private struct ItemFrames: PreferenceKey {
    static let defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) { value.merge(nextValue()) { $1 } }
}

private extension View {
    /// `scrollTargetLayout()` from iOS 17.
    @ViewBuilder
    func scrollTargetLayoutCompat() -> some View {
        if #available(iOS 17, *) { scrollTargetLayout() } else { self }
    }

    /// Before iOS 17, reports this item's frame so `scrollPositionCompat` can tell which item is at the top. From
    /// iOS 17 the item is left as it is.
    @ViewBuilder
    func reportsScrollPosition(_ id: String) -> some View {
        if legacyScrollPosition {
            background(GeometryReader { g in Color.clear.preference(key: ItemFrames.self, value: [id: g.frame(in: .named(courseScrollSpace))]) })
        } else {
            self
        }
    }

    /// `scrollPosition(id:anchor: .top)` from iOS 17. Before, `id` follows the item crossing the top edge (nil at
    /// the very top), and the list scrolls back to it when it appears.
    @ViewBuilder
    func scrollPositionCompat(id: Binding<String?>, proxy: ScrollViewProxy) -> some View {
        if #available(iOS 17, *) {
            scrollPosition(id: id, anchor: .top)
        } else {
            modifier(LegacyScrollPosition(id: id, proxy: proxy))
        }
    }
}

/// `scrollPosition(id:)` before iOS 17, from the frames the items report.
private struct LegacyScrollPosition: ViewModifier {
    @Binding var id: String?
    let proxy: ScrollViewProxy
    /// Until the list is back at the saved item, its first layouts (at the very top) must not overwrite it.
    @State private var restored = false

    func body(content: Content) -> some View {
        let id = $id
        let restored = $restored
        return content
            .coordinateSpace(name: courseScrollSpace)
            .onPreferenceChange(ItemFrames.self) { frames in
                // Layouts from before the list is back at the saved item say nothing about where the student was.
                guard restored.wrappedValue else { return }
                // The first item not yet scrolled past, if it is at the top: not while the card above the list shows.
                let first = frames.filter { $0.value.maxY > 1 }.min { ($0.value.minY, $0.value.minX) < ($1.value.minY, $1.value.minX) }
                let top = first.flatMap { $0.value.minY <= 24 ? $0.key : nil }
                // After this update, not during it.
                DispatchQueue.main.async {
                    if id.wrappedValue != top { id.wrappedValue = top }
                }
            }
            .onAppear {
                let saved = id.wrappedValue
                restored.wrappedValue = false
                guard let saved else {
                    restored.wrappedValue = true
                    return
                }
                // Once the grid has been laid out; a lazy grid may need a second pass to reach a far item.
                DispatchQueue.main.async {
                    proxy.scrollTo(saved, anchor: .top)
                    DispatchQueue.main.async {
                        proxy.scrollTo(saved, anchor: .top)
                        restored.wrappedValue = true
                    }
                }
            }
    }
}

private func groupStatus(_ g: CourseGroup, _ progress: [Progress]) -> Status {
    if g.members.allSatisfy({ progress[$0.index].status == .passed }) { return .passed }
    if g.members.contains(where: { progress[$0.index].status != .notStarted }) { return .practicing }
    return .notStarted
}

/// Every heading of the book as a tile: numbered groups in rows of ten, named ones as wide tiles in order.
/// Status glyph per tile; the group in view has the accent ring.
private struct SectionGrid: View {
    let groups: [CourseGroup]
    let progress: [Progress]
    let inView: Int?
    let onPick: (Int) -> Void

    var body: some View {
        // Consecutive numbered groups form one grid; anything else breaks the run.
        var runs: [[Int]] = []
        for i in groups.indices {
            let numbered = groups[i].kind == .numbered
            if let last = runs.last, (groups[last.last!].kind == .numbered) == numbered { runs[runs.count - 1].append(i) } else { runs.append([i]) }
        }
        return PaperCard(padding: 12) {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(runs.indices, id: \.self) { r in
                    let run = runs[r]
                    if groups[run[0]].kind == .numbered {
                        ForEach(Array(stride(from: 0, to: run.count, by: 10)), id: \.self) { start in
                            HStack(spacing: 6) {
                                ForEach(0..<10, id: \.self) { k in
                                    if start + k < run.count {
                                        let i = run[start + k]
                                        SectionTile(label: "\(groups[i].number ?? 0)", status: groupStatus(groups[i], progress), here: i == inView) { onPick(i) }
                                            .accessibilityIdentifier("course_section_\(i)")
                                    } else {
                                        Color.clear.frame(maxWidth: .infinity, minHeight: 44)
                                    }
                                }
                            }
                        }
                    } else {
                        FlowLayout(spacing: 6) {
                            ForEach(run, id: \.self) { i in
                                SectionTile(label: groups[i].title, status: groupStatus(groups[i], progress), here: i == inView, wide: true) { onPick(i) }
                                    .accessibilityIdentifier("course_section_\(i)")
                            }
                        }
                    }
                }
            }
        }
    }
}

private struct SectionTile: View {
    let label: String
    let status: Status
    let here: Bool
    var wide = false
    let onClick: () -> Void
    @Environment(\.tokens) private var t

    var body: some View {
        let glyph: String? = status == .passed ? "✓" : status == .practicing ? "◐" : nil
        let glyphColor = status == .passed ? t.correct : t.missed
        Button(action: onClick) {
            ZStack(alignment: .topTrailing) {
                HStack(spacing: 6) {
                    if wide, let glyph { Text(glyph).font(size: 15, weight: .bold).foregroundStyle(glyphColor) }
                    Text(label).font(size: wide ? 16 : 17, weight: .medium).foregroundStyle(here ? t.accent : t.ink).lineLimit(1)
                }
                .frame(maxWidth: wide ? nil : .infinity, minHeight: 44)
                .padding(.horizontal, wide ? 16 : 0)
                if !wide, let glyph { Text(glyph).font(size: 11, weight: .bold).foregroundStyle(glyphColor).padding(.top, 2).padding(.trailing, 4) }
            }
            .background(t.chip, in: .rect(cornerRadius: 14))
            .overlay { if here { RoundedRectangle(cornerRadius: 14).stroke(t.accent, lineWidth: 2) } }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityValue((status == .passed ? "已过关" : status == .practicing ? "练习中" : "未开始") + (here ? "，当前位置" : ""))
    }
}

/// The one glowing object on the page: where you are in the course, and the way back in.
private struct Hero: View {
    let book: CourseBook
    let entries: [CourseEntry]
    let progress: [Progress]
    let current: Int?
    let targetIndex: Int?
    let passed: Int
    let stats: PracticeStats
    let criteria: String
    let error: String?
    let onContinue: () -> Void
    @Environment(\.tokens) private var t
    @Environment(\.compact) private var compact

    var body: some View {
        PaperCard(padding: compact ? 16 : 24) {
            HStack(spacing: 24) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(book.title).font(size: 15).foregroundStyle(t.secondary)
                    let e = current.map { entries[$0] }
                    Title(e.map { "接下来：\($0.label)" } ?? "全部过关", size: compact ? 26 : 34)
                    if let e, let current {
                        Text(["\(e.key) · \(e.time) · ♩=\(e.bpm)", e.focus].compactMap { $0 }.joined(separator: " · "))
                            .font(size: 16).foregroundStyle(t.text).lineLimit(2)
                        if let m = progress[current].missingLine { Text(m).font(size: 16, weight: .medium).foregroundStyle(t.missed).lineLimit(1) }
                    } else if let targetIndex {
                        Text("推荐复习：\(entries[targetIndex].label)").font(size: 16).foregroundStyle(t.text).lineLimit(1)
                    }
                    Text("今日 \(stats.todayAttempts) 遍 · 约 \(stats.todayMinutes) 分钟 · 连续 \(stats.streakDays) 天 · 累计命中 \(stats.totalHits) 音")
                        .font(size: 13).foregroundStyle(t.secondary).lineLimit(1)
                    if let error { FeedbackLine(text: error, mark: .wrong, size: 16) }
                }
                Spacer(minLength: 0)
                if !compact {
                    Figure(value: "\(passed)", label: "已过关", size: 40)
                    Figure(value: "\(entries.count)", label: book.unit, size: 40, color: t.secondary)
                }
                PrimaryButton(current != nil ? "继续练习" : "复习", systemImage: "play.fill", enabled: targetIndex != nil, action: onContinue)
                    .accessibilityIdentifier("course_continue")
            }
            Ruler(progress: progress, current: current).frame(height: compact ? 28 : 40).padding(.top, compact ? 4 : 10)
                .accessibilityLabel("全书进度")
                .accessibilityValue("已过关 \(passed) / \(entries.count)")
            // The key to the ruler, with how many pieces are in each state.
            let practicing = progress.count { $0.status == .practicing }
            let legend = Text("✓ 已过关 \(passed)  ◐ 练习中 \(practicing)  ○ 未开始 \(entries.count - passed - practicing)")
                .accessibilityIdentifier("course_counts")
            let rule = Text(criteria + "（设置里可改）")
            ViewThatFits(in: .horizontal) {
                HStack {
                    legend.fixedSize()
                    Spacer(minLength: 12)
                    rule.fixedSize()
                }
                VStack(alignment: .leading, spacing: 2) {
                    legend
                    rule
                }
            }
            .font(size: 13)
            .foregroundStyle(t.secondary)
        }
        .padding(.top, 4)
    }
}

/// One tick per exercise: passed ticks are tall, practising ones mid, the current one carries the accent caret.
private struct Ruler: View {
    let progress: [Progress]
    let current: Int?
    @Environment(\.tokens) private var t

    var body: some View {
        Canvas { ctx, size in
            let n = Double(max(1, progress.count))
            let pitch = size.width / n
            let w = min(6, max(1.5, pitch * 0.45))
            for (i, p) in progress.enumerated() {
                let (h, c): (Double, Color) = switch p.status {
                case .passed: (0.62, t.correct)
                case .practicing: (0.45, t.missed)
                case .notStarted: (0.28, t.tertiary.opacity(0.6))
                }
                let x = Double(i) * pitch + pitch / 2
                var l = Path()
                l.move(to: CGPoint(x: x, y: size.height))
                l.addLine(to: CGPoint(x: x, y: size.height * (1 - h)))
                ctx.stroke(l, with: .color(c), lineWidth: w)
            }
            if let i = current {
                let x = Double(i) * pitch + pitch / 2
                var l = Path()
                l.move(to: CGPoint(x: x, y: size.height))
                l.addLine(to: CGPoint(x: x, y: size.height * 0.2))
                ctx.stroke(l, with: .color(t.accent), lineWidth: max(3, w * 1.4))
                var caret = Path()
                caret.move(to: CGPoint(x: x - 9, y: 0))
                caret.addLine(to: CGPoint(x: x + 9, y: 0))
                caret.addLine(to: CGPoint(x: x, y: size.height * 0.2))
                caret.closeSubpath()
                ctx.fill(caret, with: .color(t.accent))
            }
        }
        .accessibilityIdentifier("ruler")
    }
}

private struct EntryCard: View {
    let entry: CourseEntry
    let progress: Progress
    let current: Bool
    let onClick: () -> Void
    @Environment(\.tokens) private var t

    var body: some View {
        let p = progress
        let e = entry
        let statusColor = p.status == .passed ? t.correct : p.status == .practicing ? t.missed : t.tertiary
        Button(action: onClick) {
            PaperCard(padding: 14) {
                HStack(spacing: 14) {
                    Text(current ? "▶" : p.status.glyph)
                        .font(size: 20, weight: .bold)
                        .foregroundStyle(current ? t.accent : statusColor)
                        .frame(width: 48, height: 48)
                        .background(t.chip, in: .capsule)
                        .overlay { if current { Capsule().stroke(t.accent, lineWidth: 2) } }
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 0) {
                            Title(e.label, size: 20)
                            Text("  \(e.key) · \(e.time) · ♩=\(e.bpm)").font(size: 14).foregroundStyle(t.secondary).lineLimit(1)
                        }
                        let tags = [e.title, e.focus, e.teacherPart ? "老师伴奏" : nil, e.studentHand == .left ? "左手曲" : e.studentHand == .right ? "右手曲" : nil].compactMap { $0 }
                        if !tags.isEmpty { Text(tags.joined(separator: " · ")).font(size: 14).foregroundStyle(t.text).lineLimit(1) }
                    }
                    Spacer(minLength: 0)
                    VStack(alignment: .trailing, spacing: 2) {
                        Text("\(p.status.glyph) \(p.status.zh)").font(size: 15, weight: .semibold).foregroundStyle(statusColor)
                        // Only attempts that could pass get the main line; practice that can't is muted.
                        if p.manual {
                            Text([p.resultLine, "手动标记"].compactMap { $0 }.joined(separator: " · ")).font(size: 13).foregroundStyle(t.secondary)
                        } else if let r = p.resultLine {
                            Text(r).font(size: 13).foregroundStyle(t.secondary)
                        } else if let pl = p.practiceLine {
                            Text(pl).font(size: 12).foregroundStyle(t.tertiary)
                        }
                        if let m = p.missingLine { Text(m).font(size: 13, weight: .medium).foregroundStyle(t.missed).lineLimit(1) }
                    }
                }
                .frame(minHeight: 44)
            }
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("course_entry_\(e.id)")
    }
}
