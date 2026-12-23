import CryptoKit
import Foundation
import ZIPFoundation

/// A course book: its scores and `index.json` live in `scores/<id>/` of the bundle. `unit` counts its entries (12 条练习).
enum Book: String, CaseIterable, Sendable {
    case beyer, thompson1, thompson2

    var id: String { rawValue }

    var zh: String {
        switch self {
        case .beyer: "拜厄"
        case .thompson1: "小汤1"
        case .thompson2: "小汤2"
        }
    }

    var title: String {
        switch self {
        case .beyer: "拜厄钢琴基本教程 Op.101"
        case .thompson1: "约翰·汤普森简易钢琴教程 第一册"
        case .thompson2: "约翰·汤普森简易钢琴教程 第二册"
        }
    }

    var unit: String {
        switch self {
        case .beyer: "条练习"
        case .thompson1, .thompson2: "首曲子"
        }
    }

    var indexPath: String { "scores/\(id)/index.json" }

    static func of(_ id: String?) -> Book? { id.flatMap(Book.init(rawValue:)) }
}

/// A built-in or externally imported course book.
struct CourseBook: Equatable, Sendable {
    let id: String
    let zh: String
    let title: String
    let unit: String
    var builtin: Book? = nil
}

extension Book {
    var courseBook: CourseBook { CourseBook(id: id, zh: zh, title: title, unit: unit, builtin: self) }
}

/// One row of a book's `index.json`. `number` is the printed number (Beyer Op. 101), nil when there is none;
/// a theme and its variations share one. `title` is the printed title, `group` the heading it is listed under.
struct CourseEntry: Equatable, Sendable {
    var book: Book
    var id: String
    var number: Int?
    var label: String
    var file: String
    var key: String
    var time: String
    var bpm: Int
    var teacherPart: Bool
    var focus: String?
    var source: String?
    var license: String?
    /// "left" / "right" when the piece is for one hand on one staff; nil takes the hand from the staff.
    var hand: String? = nil
    var title: String? = nil
    var group: String? = nil
    var bookId: String

    var storeKey: String { "\(bookId):\(id)" }

    /// `bpm` is per quarter; 跟弹 counts (and attempts record) beats of the time signature's unit, e.g. eighths in 6/8.
    var targetBpm: Int {
        let unit = time.split(separator: "/", maxSplits: 1).dropFirst().first.flatMap { Int($0) } ?? 4
        return bpm * unit / 4
    }

    var studentHand: Hand? {
        switch hand {
        case "left": .left
        case "right": .right
        default: nil
        }
    }
}

enum CourseIndex {
    /// Entries in course order; empty when the text is blank or not a valid index.
    static func parse(_ book: Book, _ json: String?) -> [CourseEntry] { parse(bookId: book.id, json, fallback: book) }

    /// Entries in course order for `bookId`, accepting either a JSON array or `{"entries":[...]}`.
    static func parse(bookId: String, _ json: String?, fallback: Book = .beyer) -> [CourseEntry] {
        guard let json, !json.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let root = try? JSONSerialization.jsonObject(with: Data(json.utf8)) else { return [] }
        let arr: [Any]
        if let o = root as? [String: Any] {
            guard let e = o["entries"] as? [Any] else { return [] }
            arr = e
        } else if let a = root as? [Any] {
            arr = a
        } else {
            return []
        }
        let book = Book.of(bookId) ?? fallback
        func opt(_ o: [String: Any], _ k: String) -> String? {
            guard let s = o[k] as? String, !s.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
            return s
        }
        var out: [CourseEntry] = []
        for item in arr {
            // Like org.json's getX: one malformed row rejects the whole index.
            guard let o = item as? [String: Any], let id = o["id"] as? String, let label = o["label"] as? String, let file = o["file"] as? String else { return [] }
            out.append(CourseEntry(
                book: book, id: id, number: (o["number"] as? NSNumber)?.intValue, label: label, file: file,
                key: o["key"] as? String ?? "", time: o["time"] as? String ?? "", bpm: (o["bpm"] as? NSNumber)?.intValue ?? 80,
                teacherPart: o["teacherPart"] as? Bool ?? false, focus: opt(o, "focus"), source: opt(o, "source"), license: opt(o, "license"),
                hand: opt(o, "hand"), title: opt(o, "title"), group: opt(o, "group"), bookId: bookId,
            ))
        }
        return out
    }

    /// The headings of the course page. Consecutive entries with the same `group` share it. Without one, by id prefix
    /// (Beyer): `prep-*` under 预备练习, consecutive entries that share a number (a theme and its variations) under
    /// 第 N 条, and every `scale-*` entry in one 音阶练习 group at the end.
    static func groups(_ entries: [CourseEntry]) -> [CourseGroup] {
        var out: [CourseGroup] = []
        var scales: [(index: Int, entry: CourseEntry)] = []
        for (i, e) in entries.enumerated() {
            let kind: CourseGroup.Kind = e.group != nil ? .section : e.id.hasPrefix("scale-") ? .scale
                : (e.id.hasPrefix("prep-") || e.number == nil) ? .prep : .numbered
            if kind == .scale {
                scales.append((i, e))
                continue
            }
            let number = kind == .numbered ? e.number : nil
            if let last = out.last, last.kind == kind, last.number == number, last.name == e.group {
                out[out.count - 1].members.append((i, e))
            } else {
                out.append(CourseGroup(kind: kind, number: number, members: [(i, e)], name: e.group))
            }
        }
        if !scales.isEmpty { out.append(CourseGroup(kind: .scale, number: nil, members: scales)) }
        return out
    }
}

/// One heading on the course page and the entries under it, with their positions in the index. `name` titles a section.
struct CourseGroup {
    enum Kind { case section, prep, numbered, scale }

    let kind: Kind
    let number: Int?
    var members: [(index: Int, entry: CourseEntry)]
    var name: String? = nil

    /// A lone numbered exercise needs no heading; preparatory, scale and named groups always get one.
    var headed: Bool { members.count > 1 || kind != .numbered }

    var title: String {
        switch kind {
        case .section: name ?? ""
        case .prep: "预备练习"
        case .numbered: "第 \(number ?? 0) 条"
        case .scale: "音阶练习"
        }
    }
}

/// 过关标准: hands, tempo and score a full pass must reach.
struct PassCriteria: Equatable, Sendable {
    var requireBothHands = true
    var percent = 100
    var score = 90

    func passes(_ a: Attempt) -> Bool { counts(a) && a.percent >= percent && a.result.overall >= score }

    /// Meets everything but tempo and score: 按速度, the whole piece, the right hands. Only these attempts show on the cards.
    func counts(_ a: Attempt) -> Bool { a.tempoMode && a.loop == nil && (!requireBothHands || a.hands == .both) }

    /// The slowest bpm that meets `percent` of `target`. Attempt percent is floored, so this matches `passes`.
    func neededBpm(_ target: Int) -> Int { (percent * target + 99) / 100 }
}

enum Status: Sendable {
    case notStarted, practicing, passed

    var zh: String {
        switch self {
        case .notStarted: "未开始"
        case .practicing: "练习中"
        case .passed: "已过关"
        }
    }

    /// Shape first, colour second: ✓ passed, ◐ practising, ○ not started.
    var glyph: String {
        switch self {
        case .passed: "✓"
        case .practicing: "◐"
        case .notStarted: "○"
        }
    }
}

/// What a piece that is not passed still lacks, judged from the attempts that count.
enum Missing: Equatable, Sendable {
    /// No 按速度 run of the whole piece yet.
    case tempoRun
    /// Only one-hand 按速度 runs of a two-hand piece.
    case bothHands
    /// No counting run at `needed` bpm yet; `fastest` is the fastest one.
    case tempo(fastest: Int, needed: Int)
    /// Runs at `tempo` bpm or faster, none at `needed` points; `best` is the best of them.
    case score(needed: Int, best: Int, tempo: Int)
}

/// One course entry's progress. `best` is the best counting attempt (highest score, then fastest), `passing` the best
/// passing one. `practice` is the best attempt that cannot count (等待模式, a loop, one hand of a two-hand piece).
/// `manual` when the entry counts as passed only because of 已学到第 N 条. `target` is the marked tempo in attempt bpm.
struct Progress: Equatable, Sendable {
    var status: Status
    var target: Int
    var best: Attempt?
    var passing: Attempt?
    var practice: Attempt?
    var missing: Missing?
    var manual = false

    private func tempoLabel(_ bpm: Int) -> String { bpm >= target ? "原速" : "♩=\(bpm)" }

    /// The card's result line: the passing attempt, else the best counting one; nil when nothing counts yet.
    var resultLine: String? {
        if let p = passing { return "过关 \(p.result.overall) 分 · \(tempoLabel(p.bpm))" }
        if let b = best { return "按速度最高 \(b.result.overall) 分 · \(tempoLabel(b.bpm))" }
        return nil
    }

    /// Practice that cannot count, for a card with no counting attempt yet.
    var practiceLine: String? {
        guard let p = practice else { return nil }
        let kind = !p.tempoMode ? "等待模式" : p.loop != nil ? "分段练习" : "单手"
        return "\(kind)最高 \(p.result.overall) 分"
    }

    /// One line: the first thing still missing for a pass.
    var missingLine: String? {
        switch missing {
        case nil: nil
        case .tempoRun: "还差：按速度模式完整弹一遍"
        case .bothHands: "还差：双手"
        case let .tempo(fastest, needed):
            needed == target ? "还差：原速（最快 ♩=\(fastest) / \(target)）" : "还差：速度 ♩=\(needed)（最快 ♩=\(fastest)）"
        case let .score(needed, best, tempo):
            "还差：\(needed) 分（\(tempo == target ? "原速" : "♩=\(tempo) 以上")最高 \(best)）"
        }
    }
}

private func byScoreThenTempo(_ a: Attempt, _ b: Attempt) -> Bool {
    (a.result.overall, a.bpm) < (b.result.overall, b.bpm)
}

/// Kotlin's maxWithOrNull: the first of equal maxima wins.
private func maxAttempt(_ list: [Attempt]) -> Attempt? {
    list.reduce(nil) { best, a in best.map { byScoreThenTempo($0, a) ? a : $0 } ?? a }
}

func progressOf(_ index: Int, _ record: PieceRecord, _ course: CourseState, _ criteria: PassCriteria, _ target: Int) -> Progress {
    let counting = record.attempts.filter(criteria.counts)
    let passing = maxAttempt(counting.filter(criteria.passes))
    let manual = index <= course.learnedThrough
    let status: Status = passing != nil || manual ? .passed
        : (!record.attempts.isEmpty || record.tempoPercent != nil) ? .practicing : .notStarted
    var missing: Missing?
    if status == .practicing {
        let fast = counting.filter { $0.percent >= criteria.percent }
        if !fast.isEmpty {
            missing = .score(needed: criteria.score, best: fast.map(\.result.overall).max()!, tempo: criteria.neededBpm(target))
        } else if !counting.isEmpty {
            missing = .tempo(fastest: counting.map(\.bpm).max()!, needed: criteria.neededBpm(target))
        } else if record.attempts.contains(where: { $0.tempoMode && $0.loop == nil }) {
            missing = .bothHands
        } else {
            missing = .tempoRun
        }
    }
    return Progress(
        status: status, target: target, best: maxAttempt(counting), passing: passing,
        practice: maxAttempt(record.attempts.filter { !criteria.counts($0) }), missing: missing, manual: manual && passing == nil,
    )
}

/// 继续上次: the entry last opened if it is not passed yet, otherwise the first entry after it
/// (or from the start) that is not passed. Nil when everything is passed or there are no entries.
func currentEntry(_ entries: [CourseEntry], _ course: CourseState, _ progress: (Int) -> Progress) -> Int? {
    if entries.isEmpty { return nil }
    let last = entries.firstIndex { $0.id == course.lastOpened } ?? -1
    if last >= 0, progress(last).status != .passed { return last }
    let from = last >= 0 ? last + 1 : 0
    return (from..<entries.count).first { progress($0).status != .passed }
        ?? (0..<from).first { progress($0).status != .passed }
}

/// Picks the entry most in need of review: the one with the lowest best counting score
/// (-1 when it has no counting attempts yet), tie-breaking by oldest last-attempt timestamp.
func reviewEntry(_ entries: [CourseEntry], _ recordOf: (CourseEntry) -> PieceRecord, _ criteria: PassCriteria = PassCriteria()) -> Int? {
    if entries.isEmpty { return nil }
    var bestIdx = 0
    var bestScore = Int.max
    var bestLastAt = Int64.max
    for (i, entry) in entries.enumerated() {
        let attempts = recordOf(entry).attempts
        let score = attempts.filter(criteria.counts).map(\.result.overall).max() ?? -1
        let lastAt = attempts.map(\.at).max() ?? 0
        if score < bestScore || (score == bestScore && lastAt < bestLastAt) {
            bestIdx = i
            bestScore = score
            bestLastAt = lastAt
        }
    }
    return bestIdx
}

struct CoursePackError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// Manages built-in books alongside externally imported `.zip` course packs stored under `dir`.
struct CoursePacks {
    private static let packMetaFile = "pack.json"
    private static let maxUnpackedBytes = 64 * 1024 * 1024

    let dir: URL

    func importZip(fileName: String, zipData: Data) throws -> CourseBook {
        let archive: Archive
        do { archive = try Archive(data: zipData, accessMode: .read) } catch { throw CoursePackError(message: "Not a zip file") }
        var raw: [(String, Data)] = []
        var total = 0
        for entry in archive {
            let clean = try validateZipPath(entry.path)
            guard entry.type == .file, !clean.isEmpty, !clean.hasPrefix("__MACOSX/") else { continue }
            var data = Data()
            _ = try archive.extract(entry, skipCRC32: false) { chunk in
                total += chunk.count
                if total > Self.maxUnpackedBytes { throw CoursePackError(message: "Course pack exceeds maximum unpacked size") }
                data.append(chunk)
            }
            raw.append((clean, data))
        }
        let files = normalizeTopFolder(raw)
        guard let indexData = files.first(where: { $0.0 == "index.json" })?.1 else { throw CoursePackError(message: "Course pack is missing index.json") }
        let indexJson = String(decoding: indexData, as: UTF8.self)

        var baseName = (fileName.split(separator: "/").last.map(String.init) ?? fileName)
        baseName = baseName.split(separator: "\\").last.map(String.init) ?? baseName
        for suffix in [".zip", ".ZIP"] where baseName.hasSuffix(suffix) { baseName.removeLast(suffix.count) }
        baseName = baseName.trimmingCharacters(in: .whitespaces)

        var meta: [String: String] = [:]
        if indexJson.drop(while: \.isWhitespace).hasPrefix("{"),
           let o = try? JSONSerialization.jsonObject(with: indexData) as? [String: Any] {
            for k in ["id", "zh", "title", "unit"] {
                if let v = o[k] as? String, !v.trimmingCharacters(in: .whitespaces).isEmpty { meta[k] = v }
            }
        }
        let sanitized = sanitizeId(meta["id"] ?? baseName)
        let packId = sanitized.isEmpty ? "pack-\(shortHash(indexJson))" : Book.of(sanitized) != nil ? "pack-\(sanitized)" : sanitized
        if CourseIndex.parse(bookId: packId, indexJson).isEmpty {
            throw CoursePackError(message: "Course pack index.json contains no valid entries")
        }
        let zh = meta["zh"] ?? meta["title"] ?? (baseName.isEmpty ? packId : baseName)
        let book = CourseBook(id: packId, zh: zh, title: meta["title"] ?? zh, unit: meta["unit"] ?? "首曲子")

        let fm = FileManager.default
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let staging = dir.appending(path: ".tmp-\(packId)-\(UUID().uuidString)")
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        do {
            let root = staging.standardizedFileURL.path + "/"
            for (rel, data) in files {
                let out = staging.appending(path: rel).standardizedFileURL
                guard out.path.hasPrefix(root) else { throw CoursePackError(message: "Unsafe zip entry path: \(rel)") }
                try fm.createDirectory(at: out.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: out)
            }
            let metaData = try JSONSerialization.data(withJSONObject: ["id": book.id, "zh": book.zh, "title": book.title, "unit": book.unit])
            try metaData.write(to: staging.appending(path: Self.packMetaFile))
            let target = dir.appending(path: packId)
            if fm.fileExists(atPath: target.path) { try fm.removeItem(at: target) }
            try fm.moveItem(at: staging, to: target)
        } catch {
            try? fm.removeItem(at: staging)
            throw error
        }
        return book
    }

    func list() -> [CourseBook] {
        let builtins = Book.allCases.map(\.courseBook)
        let fm = FileManager.default
        let names = (try? fm.contentsOfDirectory(atPath: dir.path)) ?? []
        let imported = names.filter { !$0.hasPrefix(".") }.compactMap { name -> CourseBook? in
            let metaURL = dir.appending(path: name).appending(path: Self.packMetaFile)
            guard let data = try? Data(contentsOf: metaURL), let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
            func s(_ k: String) -> String? { (o[k] as? String).flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 } }
            let id = s("id") ?? name
            // A pack imported before this id became a built-in book stays on disk, but the built-in book wins.
            if Book.of(id) != nil || Book.of(name) != nil { return nil }
            let zh = s("zh") ?? id
            return CourseBook(id: id, zh: zh, title: s("title") ?? zh, unit: s("unit") ?? "首曲子")
        }.sorted { ($0.id, $0.zh) < ($1.id, $1.zh) }
        return builtins + imported
    }

    func entries(_ book: CourseBook, readBundled: (String) -> String?) -> [CourseEntry] {
        if let b = book.builtin { return CourseIndex.parse(b, readBundled(b.indexPath)) }
        guard let packDir = safePackDir(book.id) else { return [] }
        return CourseIndex.parse(bookId: book.id, try? String(contentsOf: packDir.appending(path: "index.json"), encoding: .utf8))
    }

    func readScoreData(_ book: CourseBook, _ file: String, openBundled: (String) -> Data?) -> Data? {
        if book.builtin != nil { return openBundled("scores/\(file)") }
        guard let packDir = safePackDir(book.id) else { return nil }
        for rel in [file, "scores/\(file)"] {
            if let url = safeChild(packDir, rel), let d = try? Data(contentsOf: url) { return d }
        }
        return nil
    }

    func delete(_ id: String) {
        guard Book.of(id) == nil, let packDir = safePackDir(id) else { return }
        try? FileManager.default.removeItem(at: packDir)
    }

    private func safePackDir(_ id: String) -> URL? {
        if id.trimmingCharacters(in: .whitespaces).isEmpty || id.contains("/") || id.contains("\\") || id == "." || id == ".." { return nil }
        let target = dir.appending(path: id).standardizedFileURL
        return target.deletingLastPathComponent().path == dir.standardizedFileURL.path ? target : nil
    }

    private func safeChild(_ parent: URL, _ rel: String) -> URL? {
        if rel.isEmpty || rel.hasPrefix("/") || rel.hasPrefix("\\") || rel.contains("\\") || rel.contains("\0") { return nil }
        let target = parent.appending(path: rel).standardizedFileURL
        return target.path.hasPrefix(parent.standardizedFileURL.path + "/") ? target : nil
    }

    private func validateZipPath(_ raw: String) throws -> String {
        if raw.trimmingCharacters(in: .whitespaces).isEmpty || raw.hasPrefix("/") || raw.hasPrefix("\\") || raw.contains("\\") || raw.contains("\0") {
            throw CoursePackError(message: "Invalid zip entry path: \(raw)")
        }
        let parts = raw.split(separator: "/", omittingEmptySubsequences: false)
        if parts.contains(where: { $0 == ".." || $0.contains(":") }) { throw CoursePackError(message: "Zip-slip path rejected: \(raw)") }
        return parts.filter { !$0.isEmpty && $0 != "." }.joined(separator: "/")
    }

    private func normalizeTopFolder(_ files: [(String, Data)]) -> [(String, Data)] {
        if files.isEmpty || files.contains(where: { $0.0 == "index.json" }) { return files }
        let firsts = Set(files.map { $0.0.contains("/") ? String($0.0.split(separator: "/")[0]) : "" })
        guard firsts.count == 1, let prefix = firsts.first, !prefix.isEmpty, files.contains(where: { $0.0 == "\(prefix)/index.json" }) else { return files }
        return files.compactMap { $0.0.hasPrefix(prefix + "/") ? (String($0.0.dropFirst(prefix.count + 1)), $0.1) : nil }
    }

    private func sanitizeId(_ raw: String) -> String {
        let lowered = raw.lowercased()
        var out = ""
        var inRun = false
        for ch in lowered {
            if ch.isASCII && (ch.isLetter || ch.isNumber || ch == "_" || ch == "-") {
                out.append(ch)
                inRun = false
            } else if !inRun {
                out.append("-")
                inRun = true
            }
        }
        return out.trimmingCharacters(in: CharacterSet(charactersIn: "-_"))
    }

    private func shortHash(_ text: String) -> String {
        String(SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined().prefix(8))
    }
}
