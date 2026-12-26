import Combine
import Foundation
import os

enum Appearance: String, CaseIterable, Sendable {
    case system = "SYSTEM", light = "LIGHT", dark = "DARK"
    var zh: String {
        switch self {
        case .system: "跟随系统"
        case .light: "浅色"
        case .dark: "深色"
        }
    }
}

/// Where the demo's robot-hands window sits over the score: `x` and `y` across the free space
/// (0 = left / top, 1 = right / bottom); `dock` -1 or 1 when it is tucked into the left or right edge.
struct HandsPlace: Equatable, Sendable {
    var x: Float = 1
    var y: Float = 1
    var dock = 0
}

struct Settings: Equatable, Sendable {
    var naming = NoteNaming.letter
    var appearance = Appearance.dark
    var preferFlat = false
    /// Play MIDI input through the app's synth, for keyboards without speakers.
    var monitorInput = false
    var showLandmarks = true
    var autoSpeedUp = true
    var ladder = Ladder()
    /// Volumes 0–100 for the hand the student is not practising and for the teacher part.
    var otherHandVolume = 80
    var otherHandMuted = false
    var teacherVolume = 70
    var teacherSound = false
    var teacherShown = false
    var showHands = true
    var handsPlace = HandsPlace()
    var pass = PassCriteria()
    var scoreZoom = 100
    var timingTolerance = TimingTolerance.standard
    var checkDuration = true

    var mix: Mix {
        Mix(student: 1, otherHand: otherHandMuted ? 0 : Float(otherHandVolume) / 100, teacher: teacherSound ? Float(teacherVolume) / 100 : 0)
    }

    /// The line under 谱面大小 when the score page draws smaller than `scoreZoom` because a whole system of
    /// the piece would not fit this screen at that size; nil when it draws at `scoreZoom`.
    static func zoomNote(asked: Int, shown: Int?) -> String? {
        guard let shown, shown < asked else { return nil }
        return "屏幕放不下 \(asked)% 的一整行谱，已自动缩小到 \(shown)%"
    }
}

/// Entry `index` of `book`'s index.
struct CourseRef: Equatable, Sendable {
    let book: Book
    let index: Int
}

/// A score open in 跟弹. `key` identifies it in the practice store; `quarterBpm` is its target
/// tempo if known; `hand` when every student note is for that hand. `course` is its place in a course book.
struct Piece: Equatable, Sendable {
    let key: String
    let name: String
    let xml: String
    var quarterBpm: Int? = nil
    var hand: Hand? = nil
    var course: CourseRef? = nil
}

struct BuiltInScore: Sendable {
    let file: String
    let title: String
    let zh: String
    let bpm: Int
}

/// What the app shares across pages. A change to `midi` or `store` also counts as a change to the state, so a view
/// that observes the state sees the MIDI status and the practice records; `input` changes with every key and is
/// observed on its own, by the views that show it.
@MainActor
final class AppState: ObservableObject {
    @Published private(set) var settings: Settings
    /// The score open in 跟弹; the 教程 page sets it before switching tabs.
    @Published private(set) var piece: Piece?
    /// The book shown on the 教程 page.
    @Published private(set) var book: Book
    /// The score size (%) the score page last drew at: `settings.scoreZoom`, or less where a whole system of
    /// the piece would not fit the page's height (a landscape phone). Nil until a score is drawn.
    @Published private(set) var scoreZoomShown: Int?

    let input = InputHub()
    let audio = AudioEngine()
    let midi: MidiController
    let player: Player
    let store: PracticeStore
    let coursePacks: CoursePacks
    let builtIns: [BuiltInScore]
    private let prefs: UserDefaults
    private var courses: [Book: [CourseEntry]] = [:]
    private let log = Logger(subsystem: "com.nimrc.piano", category: "AppState")

    // Retained across tab switches so OSMD does not reload on tab re-entry.
    private(set) lazy var scoreWeb: ScoreWeb = {
        let w = ScoreWeb()
        w.setTeacherVisible(settings.teacherShown)
        w.setZoom(Double(settings.scoreZoom) / 100)
        w.onShownZoom = { [weak self] z in self?.scoreZoomShown = Int((z * 100).rounded()) }
        return w
    }()
    private(set) var lastLoadedXml: String?
    private(set) var lastLoadedScore: LoadedScore?
    private var forwards: Set<AnyCancellable> = []

    init(defaults: UserDefaults = TestMode.defaults("settings"), dataDir: URL? = nil, loadSamples: Bool = true) {
        prefs = defaults
        let base = dataDir ?? TestMode.dataDir
        store = PracticeStore(dir: base.appending(path: "practice"))
        coursePacks = CoursePacks(dir: base.appending(path: "courses"))
        settings = Self.loadSettings(defaults)
        book = Book.of(defaults.string(forKey: "book")) ?? .beyer
        builtIns = Self.readBuiltIns()
        let sink = WeakBox<AppState>()
        // CoreMIDI calls back on its own thread; the main queue keeps events in order.
        midi = MidiController { m, t in
            DispatchQueue.main.async { MainActor.assumeIsolated { sink.value?.onMidi(m, t) } }
        }
        player = Player(audio: audio, midi: midi)
        sink.value = self
        for child in [midi.objectWillChange, store.objectWillChange] {
            child.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &forwards)
        }
        if loadSamples {
            let audio = audio
            let log = log
            Task.detached(priority: .userInitiated) {
                let t0 = HostClock.now()
                do {
                    let p = try PianoSamples.load()
                    audio.samples = p
                    log.info("piano samples decoded in \((HostClock.now() - t0) / 1_000_000) ms")
                } catch {
                    log.warning("piano samples unavailable, using the synth: \(error.localizedDescription)")
                }
            }
        }
    }

    // MARK: - Pieces

    func setPiece(_ p: Piece) {
        piece = p
        store.lastOpenedPieceKey = p.key
    }

    func builtInPiece(_ p: BuiltInScore) -> Piece? {
        guard let data = Self.bundled("scores/\(p.file)"), let xml = String(data: data, encoding: .utf8) else { return nil }
        return Piece(key: "builtin:\(p.file)", name: p.zh, xml: xml, quarterBpm: p.bpm)
    }

    /// Restores the last opened piece, or nil if it is gone.
    func loadSavedPiece() -> Piece? {
        guard let key = store.lastOpenedPieceKey else { return nil }
        if key.hasPrefix("import:") {
            guard let xml = store.loadImportedXml(key) else { return nil }
            let meta = store.listImports().first { $0.key == key }
            return Piece(key: key, name: meta?.name ?? "导入的乐谱", xml: xml, quarterBpm: meta?.quarterBpm)
        }
        if key.hasPrefix("builtin:") {
            let file = String(key.dropFirst("builtin:".count))
            return builtIns.first { $0.file == file }.flatMap(builtInPiece)
        }
        guard let sep = key.firstIndex(of: ":"), sep > key.startIndex else { return nil }
        let bookId = String(key[..<sep])
        let entryId = String(key[key.index(after: sep)...])
        if let b = Book.of(bookId) {
            let entries = course(b)
            if let idx = entries.firstIndex(where: { $0.id == entryId }) {
                let e = entries[idx]
                guard let data = Self.bundled("scores/\(e.file)"), let xml = try? MusicXml.decode(data) else { return nil }
                return Piece(key: e.storeKey, name: e.label, xml: xml, quarterBpm: e.bpm, hand: e.studentHand, course: CourseRef(book: b, index: idx))
            }
        }
        guard let custom = coursePacks.list().first(where: { $0.id == bookId && $0.builtin == nil }),
              let entry = coursePacks.entries(custom, readBundled: { _ in nil }).first(where: { $0.id == entryId }),
              let data = coursePacks.readScoreData(custom, entry.file, openBundled: { _ in nil }),
              let xml = try? MusicXml.decode(data) else { return nil }
        return Piece(key: entry.storeKey, name: entry.label, xml: xml, quarterBpm: entry.bpm, hand: entry.studentHand)
    }

    /// Returns the cached score when `xml` is already rendered, otherwise starts loading it.
    func loadScoreIfNeeded(_ xml: String) -> LoadedScore? {
        if xml == lastLoadedXml, let l = lastLoadedScore { return l }
        lastLoadedXml = xml
        lastLoadedScore = nil
        scoreWeb.load(xml)
        return nil
    }

    func scoreLoaded(_ l: LoadedScore) { lastLoadedScore = l }

    func scoreFailed() {
        lastLoadedXml = nil
        lastLoadedScore = nil
    }

    // MARK: - Courses

    func selectBook(_ b: Book) {
        book = b
        prefs.set(b.id, forKey: "book")
    }

    /// `book`'s `index.json`, empty while its scores are missing.
    func course(_ book: Book) -> [CourseEntry] {
        if let c = courses[book] { return c }
        let c = CourseIndex.parse(book, Self.bundled(book.indexPath).flatMap { String(data: $0, encoding: .utf8) })
        courses[book] = c
        return c
    }

    /// Opens entry `index` of `book` in 跟弹; false when its file is missing.
    @discardableResult
    func openCourse(_ book: Book, _ index: Int) -> Bool {
        let entries = course(book)
        guard entries.indices.contains(index) else { return false }
        let e = entries[index]
        guard let data = Self.bundled("scores/\(e.file)"), let xml = try? MusicXml.decode(data) else { return false }
        setPiece(Piece(key: e.storeKey, name: e.label, xml: xml, quarterBpm: e.bpm, hand: e.studentHand, course: CourseRef(book: book, index: index)))
        var c = store.course(book.id)
        c.lastOpened = e.id
        store.saveCourse(book.id, c)
        return true
    }

    nonisolated static func bundled(_ path: String) -> Data? {
        guard let url = Bundle.main.resourceURL?.appending(path: path) else { return nil }
        return try? Data(contentsOf: url)
    }

    private static func readBuiltIns() -> [BuiltInScore] {
        guard let data = bundled("scores/index.json"), let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        return arr.compactMap { o in
            guard let file = o["file"] as? String, let title = o["title"] as? String, let zh = o["zh"] as? String, let bpm = (o["bpm"] as? NSNumber)?.intValue else { return nil }
            return BuiltInScore(file: file, title: title, zh: zh, bpm: bpm)
        }
    }

    // MARK: - Lifecycle

    func onForeground() {
        // The unit-test host loads XCTest into the app; starting AVAudioSession then deadlocks on a machine with no output.
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil { audio.start() }
        // UI tests play the on-screen keys; a keyboard plugged into the test machine would hide them on a phone.
        if !TestMode.isOn { midi.start() }
    }

    func onBackground() {
        player.stopAll()
        midi.stop()
        audio.stop()
        input.reset()
        store.flush()
    }

    // MARK: - Input

    func onMidi(_ m: MidiMessage, _ timestamp: Int64) {
        let t = timestamp > 0 ? timestamp : HostClock.now()
        switch m {
        case let .noteOn(channel, note, velocity):
            if player.isLoopbackEcho(channel: channel, midi: note, timeNanos: t) { return }
            input.emit(.noteOn(midi: note, velocity: velocity, timeNanos: t, source: .midi))
            if settings.monitorInput { audio.noteOn(note, velocity: velocity) }
        case let .noteOff(channel, note):
            if player.isLoopbackEcho(channel: channel, midi: note, timeNanos: t) { return }
            input.emit(.noteOff(midi: note, timeNanos: t, source: .midi))
            if settings.monitorInput { audio.noteOff(note) }
        case let .controlChange(_, controller, value):
            if controller == ccSustain { input.emit(.pedal(down: value >= 64, timeNanos: t)) }
        }
    }

    func screenKeyDown(_ midi: Int) {
        input.emit(.noteOn(midi: midi, velocity: 90, timeNanos: HostClock.now(), source: .screen))
        audio.noteOn(midi, velocity: 90)
    }

    func screenKeyUp(_ midi: Int) {
        input.emit(.noteOff(midi: midi, timeNanos: HostClock.now(), source: .screen))
        audio.noteOff(midi)
    }

    /// Reference notes: on the keyboard itself when it has MIDI in, else on the app synth.
    func playReference(_ midis: [Int], durationMs: Double = 900, stepMs: Double = 0) {
        player.sendReference(midis, durationMs: durationMs, stepMs: stepMs)
    }

    // MARK: - Settings

    func updateSettings(_ f: (inout Settings) -> Void) {
        var s = settings
        f(&s)
        s.scoreZoom = min(180, max(80, s.scoreZoom))
        guard s != settings else { return }
        settings = s
        let p = prefs
        p.set(s.naming == .letter ? "LETTER" : "SOLFEGE", forKey: "naming")
        p.set(s.appearance.rawValue, forKey: "appearance")
        p.set(s.preferFlat, forKey: "preferFlat")
        p.set(s.monitorInput, forKey: "monitorInput")
        p.set(s.showLandmarks, forKey: "showLandmarks")
        p.set(s.autoSpeedUp, forKey: "autoSpeedUp")
        p.set(s.ladder.startBpm, forKey: "ladderStartBpm")
        p.set(s.ladder.passScore, forKey: "ladderPassScore")
        p.set(s.otherHandVolume, forKey: "otherHandVolume")
        p.set(s.otherHandMuted, forKey: "otherHandMuted")
        p.set(s.teacherVolume, forKey: "teacherVolume")
        p.set(s.teacherSound, forKey: "teacherSound")
        p.set(s.teacherShown, forKey: "teacherShown")
        p.set(s.showHands, forKey: "showHands")
        p.set(s.handsPlace.x, forKey: "handsX")
        p.set(s.handsPlace.y, forKey: "handsY")
        p.set(s.handsPlace.dock, forKey: "handsDock")
        p.set(s.pass.requireBothHands, forKey: "passBothHands")
        p.set(s.pass.percent, forKey: "passPercent")
        p.set(s.pass.score, forKey: "passScore")
        p.set(s.scoreZoom, forKey: "scoreZoom")
        p.set(s.timingTolerance.rawValue, forKey: "timingTolerance")
        p.set(s.checkDuration, forKey: "holdFullBeats")
    }

    private static func loadSettings(_ p: UserDefaults) -> Settings {
        let d = Settings()
        func bool(_ k: String, _ v: Bool) -> Bool { p.object(forKey: k) == nil ? v : p.bool(forKey: k) }
        func int(_ k: String, _ v: Int) -> Int { p.object(forKey: k) == nil ? v : p.integer(forKey: k) }
        func float(_ k: String, _ v: Float) -> Float { p.object(forKey: k) == nil ? v : p.float(forKey: k) }
        var s = Settings()
        s.naming = p.string(forKey: "naming") == "SOLFEGE" ? .solfege : .letter
        s.appearance = p.string(forKey: "appearance").flatMap(Appearance.init(rawValue:)) ?? d.appearance
        s.preferFlat = bool("preferFlat", d.preferFlat)
        s.monitorInput = bool("monitorInput", d.monitorInput)
        s.showLandmarks = bool("showLandmarks", d.showLandmarks)
        s.autoSpeedUp = bool("autoSpeedUp", d.autoSpeedUp)
        s.ladder = Ladder(startBpm: int("ladderStartBpm", d.ladder.startBpm), passScore: int("ladderPassScore", d.ladder.passScore))
        s.otherHandVolume = int("otherHandVolume", d.otherHandVolume)
        s.otherHandMuted = bool("otherHandMuted", d.otherHandMuted)
        s.teacherVolume = int("teacherVolume", d.teacherVolume)
        s.teacherSound = bool("teacherSound", d.teacherSound)
        s.teacherShown = bool("teacherShown", d.teacherShown)
        s.showHands = bool("showHands", d.showHands)
        s.handsPlace = HandsPlace(x: float("handsX", d.handsPlace.x), y: float("handsY", d.handsPlace.y), dock: int("handsDock", d.handsPlace.dock))
        s.pass = PassCriteria(requireBothHands: bool("passBothHands", d.pass.requireBothHands), percent: int("passPercent", d.pass.percent), score: int("passScore", d.pass.score))
        s.scoreZoom = min(180, max(80, int("scoreZoom", d.scoreZoom)))
        s.timingTolerance = p.string(forKey: "timingTolerance").flatMap(TimingTolerance.init(rawValue:)) ?? d.timingTolerance
        s.checkDuration = bool("holdFullBeats", d.checkDuration)
        return s
    }
}

/// Lets a CoreMIDI callback created in `init` reach the state once it exists.
private final class WeakBox<T: AnyObject>: @unchecked Sendable {
    weak var value: T?
}
