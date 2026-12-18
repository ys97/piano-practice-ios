import Combine
import CryptoKit
import Foundation

/// One scored pass of a piece. `percent` is the tempo in percent of the target, rounded down; `loop` the measures, nil for the whole piece.
struct Attempt: Equatable, Sendable {
    var at: Int64
    var tempoMode: Bool
    var hands: HandSelection
    var loop: Measures?
    var percent: Int
    var bpm: Int
    var result: PassResult
    var recording: [RecEvent]? = nil
}

/// Everything saved for one piece. `tempoPercent` is the chosen tempo in exact percent of the
/// marked tempo (so any bpm round-trips), nil until the piece is first practised.
struct PieceRecord: Equatable, Sendable {
    var tempoPercent: Double?
    var attempts: [Attempt] = []
}

/// Course state: `learnedThrough` marks every entry up to that index (inclusive) as passed.
struct CourseState: Equatable, Sendable {
    var learnedThrough = -1
    var lastOpened: String?
}

/// Aggregate practice metrics across all pieces.
struct PracticeStats: Equatable, Sendable {
    let todayAttempts: Int
    let todayMinutes: Int
    let streakDays: Int
    let totalDays: Int
    let totalHits: Int
}

/// One user-imported MusicXML score stored under `imports/`.
struct ImportedScore: Equatable, Sendable {
    let key: String
    var name: String
    let addedAt: Int64
    var quarterBpm: Int?
}

func nowMillis() -> Int64 { Int64(Date().timeIntervalSince1970 * 1000) }

/// Per-piece practice records as one JSON file per piece under `dir`. Keys look like
/// `builtin:twinkle.musicxml`, `beyer:beyer-001`, `import:a1b2c3d4e5f6`. Only the newest
/// `keepRecordings` attempts keep their recording. In-memory caches and `version` update
/// synchronously while disk writes run atomically on a serial queue.
@MainActor
final class PracticeStore: ObservableObject {
    static let maxAttempts = 200
    static let keepRecordings = 10
    private static let importPrefix = "import:"
    private static let importsDir = "imports"
    private static let importsFile = "imports.json"
    private static let sessionFile = "session.json"

    /// Bumped on every write so screens can re-read.
    @Published private(set) var version = 0

    private let dir: URL
    private var cache: [String: PieceRecord] = [:]
    private var courseCache: [String: CourseState] = [:]
    private var importsCache: [ImportedScore]?
    private var pendingXml: [String: String] = [:]
    private var sessionLoaded = false
    private var lastOpened: String?
    private let writer = DispatchQueue(label: "practice-store-writer")
    /// The last `stats`, for the `version` and day it was worked out for: it reads every record file.
    private var statsCache: (version: Int, day: Date, stats: PracticeStats)?

    init(dir: URL) { self.dir = dir }

    func piece(_ key: String) -> PieceRecord {
        if let r = cache[key] { return r }
        let r = (try? Data(contentsOf: file(key))).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }.map(Self.decodePiece) ?? PieceRecord()
        cache[key] = r
        return r
    }

    @discardableResult
    func addAttempt(_ key: String, _ attempt: Attempt) -> PieceRecord {
        let all = Array((piece(key).attempts + [attempt]).suffix(Self.maxAttempts))
        let trimmed = all.enumerated().map { i, a in
            var a = a
            if i < all.count - Self.keepRecordings { a.recording = nil }
            return a
        }
        var r = piece(key)
        r.attempts = trimmed
        return put(key, r)
    }

    @discardableResult
    func setTempoPercent(_ key: String, _ percent: Double) -> PieceRecord {
        var r = piece(key)
        r.tempoPercent = percent
        return put(key, r)
    }

    func course(_ name: String) -> CourseState {
        if let c = courseCache[name] { return c }
        var c = CourseState()
        if let o = readJSON(dir.appending(path: "course-\(name).json")) as? [String: Any] {
            c.learnedThrough = (o["learnedThrough"] as? NSNumber)?.intValue ?? -1
            c.lastOpened = (o["lastOpened"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        }
        courseCache[name] = c
        return c
    }

    func saveCourse(_ name: String, _ state: CourseState) {
        courseCache[name] = state
        var o: [String: Any] = ["learnedThrough": state.learnedThrough]
        if let l = state.lastOpened { o["lastOpened"] = l }
        write(dir.appending(path: "course-\(name).json"), o)
        version += 1
    }

    /// Blocks until all queued disk writes have completed.
    func flush() { writer.sync {} }

    /// Global practice stats across all cached and stored piece records.
    func stats(now: Int64 = nowMillis()) -> PracticeStats {
        let today = Calendar.current.startOfDay(for: Date(timeIntervalSince1970: Double(now) / 1000))
        if let c = statsCache, c.version == version, c.day == today { return c.stats }
        let stats = computeStats(now: now)
        statsCache = (version, today, stats)
        return stats
    }

    private func computeStats(now: Int64) -> PracticeStats {
        var byFile: [String: PieceRecord] = [:]
        for (key, record) in cache { byFile[file(key).lastPathComponent] = record }
        let files = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        for name in files where name.hasSuffix(".json") && !name.hasPrefix("course-") && name != Self.importsFile && name != Self.sessionFile && byFile[name] == nil {
            if let o = readJSON(dir.appending(path: name)) as? [String: Any] { byFile[name] = Self.decodePiece(o) }
        }
        let cal = Calendar.current
        func day(_ ms: Int64) -> Date { cal.startOfDay(for: Date(timeIntervalSince1970: Double(ms) / 1000)) }
        let today = day(now)
        var todayAttempts = 0
        var todayDurationMs: Int64 = 0
        var totalHits = 0
        var active = Set<Date>()
        for record in byFile.values {
            for a in record.attempts {
                totalHits += a.result.hits
                let d = day(a.at)
                active.insert(d)
                if d == today {
                    todayAttempts += 1
                    let recorded = a.recording?.last?.timeMs ?? 0
                    todayDurationMs += recorded > 0 ? recorded : max(15_000, Int64(a.result.expected) * 1000)
                }
            }
        }
        let todayMinutes = todayAttempts == 0 ? 0 : max(1, Int((todayDurationMs + 59_999) / 60_000))
        let yesterday = cal.date(byAdding: .day, value: -1, to: today)!
        var cursor: Date? = active.contains(today) ? today : active.contains(yesterday) ? yesterday : nil
        var streak = 0
        while let c = cursor, active.contains(c) {
            streak += 1
            cursor = cal.date(byAdding: .day, value: -1, to: c)
        }
        return PracticeStats(todayAttempts: todayAttempts, todayMinutes: todayMinutes, streakDays: streak, totalDays: active.count, totalHits: totalHits)
    }

    // MARK: - Imported MusicXML library

    @discardableResult
    func importScore(name: String, xml: String, quarterBpm: Int? = nil) -> ImportedScore {
        let hash = String(sha256Hex(xml).prefix(12))
        let key = Self.importPrefix + hash
        let entry = ImportedScore(key: key, name: name, addedAt: nowMillis(), quarterBpm: quarterBpm)
        var list = loadImports()
        list.removeAll { $0.key == key }
        list.insert(entry, at: 0)
        importsCache = list
        pendingXml[key] = xml
        let xmlTarget = dir.appending(path: Self.importsDir).appending(path: "\(hash).musicxml")
        let index = encodeImports(list)
        let indexTarget = dir.appending(path: Self.importsFile)
        writer.async { [weak self] in
            Self.writeAtomic(xmlTarget, Data(xml.utf8))
            Task { @MainActor in if self?.pendingXml[key] == xml { self?.pendingXml[key] = nil } }
            Self.writeAtomic(indexTarget, index)
        }
        version += 1
        return entry
    }

    func loadImportedXml(_ key: String) -> String? {
        guard loadImports().contains(where: { $0.key == key }) else { return nil }
        if let x = pendingXml[key] { return x }
        guard let url = importXmlFile(key) else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
    }

    func listImports() -> [ImportedScore] { loadImports().sorted { $0.addedAt > $1.addedAt } }

    func renameImport(_ key: String, _ newName: String) {
        var list = loadImports()
        guard let i = list.firstIndex(where: { $0.key == key }) else { return }
        list[i].name = newName
        importsCache = list
        let payload = encodeImports(list)
        let target = dir.appending(path: Self.importsFile)
        writer.async { Self.writeAtomic(target, payload) }
        version += 1
    }

    func deleteImport(_ key: String) {
        var list = loadImports()
        let before = list.count
        list.removeAll { $0.key == key }
        guard list.count != before else { return }
        importsCache = list
        pendingXml[key] = nil
        let xmlTarget = importXmlFile(key)
        let payload = encodeImports(list)
        let target = dir.appending(path: Self.importsFile)
        writer.async {
            if let xmlTarget { try? FileManager.default.removeItem(at: xmlTarget) }
            Self.writeAtomic(target, payload)
        }
        version += 1
    }

    // MARK: - Session state

    var lastOpenedPieceKey: String? {
        get {
            if !sessionLoaded {
                lastOpened = (readJSON(dir.appending(path: Self.sessionFile)) as? [String: Any])?["lastOpenedPieceKey"] as? String
                if lastOpened?.isEmpty == true { lastOpened = nil }
                sessionLoaded = true
            }
            return lastOpened
        }
        set {
            lastOpened = newValue
            sessionLoaded = true
            var o: [String: Any] = [:]
            if let newValue { o["lastOpenedPieceKey"] = newValue }
            write(dir.appending(path: Self.sessionFile), o)
            version += 1
        }
    }

    // MARK: - Internals

    private func put(_ key: String, _ record: PieceRecord) -> PieceRecord {
        cache[key] = record
        write(file(key), Self.encodePiece(record))
        version += 1
        return record
    }

    private func loadImports() -> [ImportedScore] {
        if let c = importsCache { return c }
        let arr = readJSON(dir.appending(path: Self.importsFile)) as? [[String: Any]] ?? []
        let list = arr.compactMap { o -> ImportedScore? in
            guard let key = o["key"] as? String, let name = o["name"] as? String, let at = (o["addedAt"] as? NSNumber)?.int64Value else { return nil }
            return ImportedScore(key: key, name: name, addedAt: at, quarterBpm: (o["quarterBpm"] as? NSNumber)?.intValue)
        }
        importsCache = list
        return list
    }

    private func encodeImports(_ list: [ImportedScore]) -> Data {
        let arr: [[String: Any]] = list.map { s in
            var o: [String: Any] = ["key": s.key, "name": s.name, "addedAt": s.addedAt]
            if let b = s.quarterBpm { o["quarterBpm"] = b }
            return o
        }
        return (try? JSONSerialization.data(withJSONObject: arr)) ?? Data("[]".utf8)
    }

    private func importXmlFile(_ key: String) -> URL? {
        guard key.hasPrefix(Self.importPrefix) else { return nil }
        let id = String(key.dropFirst(Self.importPrefix.count))
        guard !id.isEmpty, id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }) else { return nil }
        return dir.appending(path: Self.importsDir).appending(path: "\(id).musicxml")
    }

    private func readJSON(_ url: URL) -> Any? {
        (try? Data(contentsOf: url)).flatMap { try? JSONSerialization.jsonObject(with: $0) }
    }

    private func write(_ url: URL, _ object: Any) {
        guard let data = try? JSONSerialization.data(withJSONObject: object) else { return }
        writer.async { Self.writeAtomic(url, data) }
    }

    nonisolated private static func writeAtomic(_ url: URL, _ data: Data) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }

    private func sha256Hex(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    func file(_ key: String) -> URL {
        let safe = String(key.unicodeScalars.map { s -> Character in
            s.isASCII && (CharacterSet.alphanumerics.contains(s) || "._-".unicodeScalars.contains(s)) ? Character(s) : "_"
        })
        return dir.appending(path: safe + ".json")
    }

    // MARK: - Coding

    nonisolated static func encodePiece(_ r: PieceRecord) -> [String: Any] {
        var o: [String: Any] = ["attempts": r.attempts.map(encodeAttempt)]
        if let t = r.tempoPercent { o["tempoPercent"] = t }
        return o
    }

    nonisolated static func decodePiece(_ o: [String: Any]) -> PieceRecord {
        let arr = o["attempts"] as? [[String: Any]] ?? []
        return PieceRecord(tempoPercent: (o["tempoPercent"] as? NSNumber)?.doubleValue, attempts: arr.compactMap(decodeAttempt))
    }

    nonisolated private static func encodeAttempt(_ a: Attempt) -> [String: Any] {
        let r = a.result
        var o: [String: Any] = [
            "at": a.at, "mode": a.tempoMode ? "tempo" : "wait", "hands": a.hands.rawValue, "percent": a.percent, "bpm": a.bpm,
            "expected": r.expected, "hits": r.hits, "misses": r.misses, "wrongs": r.wrongs, "pitch": r.pitch, "measureErrors": r.measureErrors,
        ]
        if let l = a.loop { o["loop"] = [l.lowerBound, l.upperBound] }
        if let x = r.rhythm { o["rhythm"] = x }
        if let x = r.meanAbsDeviationMs { o["meanDevMs"] = x }
        if let rec = a.recording { o["recording"] = rec.map(encodeEvent) }
        return o
    }

    nonisolated private static func decodeAttempt(_ o: [String: Any]) -> Attempt? {
        func int(_ k: String) -> Int? { (o[k] as? NSNumber)?.intValue }
        guard let at = (o["at"] as? NSNumber)?.int64Value, let mode = o["mode"] as? String,
              let handsRaw = o["hands"] as? String, let hands = HandSelection(rawValue: handsRaw),
              let percent = int("percent"), let bpm = int("bpm"), let expected = int("expected"), let hits = int("hits"),
              let misses = int("misses"), let wrongs = int("wrongs"), let pitch = int("pitch"),
              let errs = o["measureErrors"] as? [NSNumber] else { return nil }
        let loop = (o["loop"] as? [NSNumber]).flatMap { $0.count == 2 ? $0[0].intValue...$0[1].intValue : nil }
        let recording = (o["recording"] as? [[Any]]).map { $0.compactMap(decodeEvent) }
        return Attempt(
            at: at, tempoMode: mode == "tempo", hands: hands, loop: loop, percent: percent, bpm: bpm,
            result: PassResult(expected: expected, hits: hits, misses: misses, wrongs: wrongs, pitch: pitch, rhythm: int("rhythm"),
                               meanAbsDeviationMs: int("meanDevMs"), measureErrors: errs.map(\.intValue)),
            recording: recording,
        )
    }

    // Compact: [t, "n", midi, velocity, channel] / [t, "f", midi, channel] / [t, "c", step].
    nonisolated private static func encodeEvent(_ e: RecEvent) -> [Any] {
        switch e {
        case let .on(t, m, v, c): [t, "n", m, v, c.rawValue]
        case let .off(t, m, c): [t, "f", m, c.rawValue]
        case let .cursor(t, s): [t, "c", s]
        }
    }

    nonisolated private static func decodeEvent(_ a: [Any]) -> RecEvent? {
        guard a.count >= 3, let t = (a[0] as? NSNumber)?.int64Value, let kind = a[1] as? String, let x = (a[2] as? NSNumber)?.intValue else { return nil }
        func n(_ i: Int) -> Int? { a.count > i ? (a[i] as? NSNumber)?.intValue : nil }
        switch kind {
        case "n":
            guard let v = n(3), let c = n(4).flatMap(Channel.init(rawValue:)) else { return nil }
            return .on(timeMs: t, midi: x, velocity: v, channel: c)
        case "f":
            guard let c = n(3).flatMap(Channel.init(rawValue:)) else { return nil }
            return .off(timeMs: t, midi: x, channel: c)
        default:
            return .cursor(timeMs: t, step: x)
        }
    }
}
