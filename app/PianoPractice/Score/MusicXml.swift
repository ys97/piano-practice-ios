import Foundation
import ZIPFoundation

struct MusicXmlError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// Reads .musicxml/.xml text or a compressed .mxl into MusicXML text.
enum MusicXml {
    static func decode(_ data: Data) throws -> String {
        if data.count >= 2, data[data.startIndex] == UInt8(ascii: "P"), data[data.startIndex + 1] == UInt8(ascii: "K") { return try unzip(data) }
        var text = String(decoding: data, as: UTF8.self)
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        guard text.contains("<score-partwise") || text.contains("<score-timewise") else { throw MusicXmlError(message: "不是 MusicXML 文件") }
        return text
    }

    private static func unzip(_ data: Data) throws -> String {
        let archive = try Archive(data: data, accessMode: .read)
        var entries: [(String, Data)] = []
        for e in archive where e.type == .file {
            var d = Data()
            _ = try archive.extract(e) { d.append($0) }
            entries.append((e.path, d))
        }
        // META-INF/container.xml names the root score; fall back to the first score-looking file.
        let container = entries.first { $0.0 == "META-INF/container.xml" }.map { String(decoding: $0.1, as: UTF8.self) }
        let root = container.flatMap { c -> String? in
            guard let r = c.range(of: #"full-path="([^"]+)""#, options: .regularExpression) else { return nil }
            return String(c[r].dropFirst("full-path=\"".count).dropLast())
        }
        let found = root.flatMap { r in entries.first { $0.0 == r }?.1 }
            ?? entries.first { !$0.0.hasPrefix("META-INF/") && ($0.0.hasSuffix(".xml") || $0.0.hasSuffix(".musicxml")) }?.1
        guard let found else { throw MusicXmlError(message: "压缩包里没有 MusicXML") }
        return try decode(found)
    }
}

/// `quarterBpm` is the score's own tempo marking, 0 when it has none.
struct LoadedScore: Sendable {
    var title: String
    var score: Score
    var measures: Int
    var quarterBpm: Double
    /// The numbers the score prints over its measures.
    var numbers = MeasureNumbers()
}

/// Measure numbers as the score prints them, for everything the app shows the student. Measures are
/// indexed from 0 inside the app; a score without a pickup prints index + 1, so nothing changes there.
/// A pickup (anacrusis) bar is numbered 0 in MusicXML and prints no number, so it reads 弱起 and does not count:
/// Beyer 67 is 弱起 then 1…17, and the counter reads "第 3 / 17 小节" on the bar printed 3.
struct MeasureNumbers: Sendable, Equatable {
    /// The printed number of each measure index. Empty when the page reported none: then index + 1.
    var printed: [Int] = []

    /// The number printed over measure `index`; 0 or less is a pickup.
    func number(_ index: Int) -> Int {
        if printed.indices.contains(index) { return printed[index] }
        guard let last = printed.last else { return index + 1 }
        return last + index - (printed.count - 1)
    }

    func isPickup(_ index: Int) -> Bool { number(index) <= 0 }

    /// A measure on its own, as on the heat map: "3", or "弱起".
    func label(_ index: Int) -> String { isPickup(index) ? "弱起" : "\(number(index))" }

    /// A measure in a sentence: "第 3 小节", or "弱起小节".
    func phrase(_ index: Int) -> String { isPickup(index) ? "弱起小节" : "第 \(number(index)) 小节" }

    /// A span in a sentence: "第 2–5 小节", "弱起–第 3 小节", or "弱起小节" for the pickup alone.
    func span(_ lo: Int, _ hi: Int, dash: String = "–") -> String {
        if isPickup(lo) { return isPickup(hi) ? "弱起小节" : "弱起\(dash)第 \(number(hi)) 小节" }
        return "第 \(number(lo))\(dash)\(number(hi)) 小节"
    }

    /// How many measures a score of `count` measure indices counts: the last printed number, pickup left out.
    func total(_ count: Int) -> Int { count > 0 ? max(0, number(count - 1)) : 0 }

    /// The counter over the score: "第 3 / 17 小节", or "弱起 / 17 小节" on the pickup.
    func progress(_ index: Int, of count: Int) -> String {
        isPickup(index) ? "弱起 / \(total(count)) 小节" : "第 \(number(index)) / \(total(count)) 小节"
    }

    /// What VoiceOver reads for the counter: "第 3 小节，共 17 小节".
    func progressSpoken(_ index: Int, of count: Int) -> String { "\(phrase(index))，共 \(total(count)) 小节" }

    /// The loop pill: "循环 3–5 ×", "循环 弱起–3 ×", or "循环 弱起 ×".
    func loopPill(_ lo: Int, _ hi: Int) -> String {
        isPickup(lo) && isPickup(hi) ? "循环 弱起 ×" : "循环 \(label(lo))–\(label(hi)) ×"
    }
}

/// Parses what score.js reports once OpenSheetMusicDisplay has walked the cursor through a score.
enum ScoreJSON {
    static func parse(_ json: String) throws -> LoadedScore {
        guard let o = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any], let arr = o["steps"] as? [[String: Any]] else {
            throw MusicXmlError(message: "这份乐谱读不出来。")
        }
        let steps = arr.enumerated().map { i, s in
            ScoreStep(
                index: i,
                measure: (s["measure"] as? NSNumber)?.intValue ?? 0,
                time: (s["time"] as? NSNumber)?.doubleValue ?? 0,
                notes: (s["notes"] as? [[String: Any]] ?? []).compactMap { n in
                    guard let midi = (n["midi"] as? NSNumber)?.intValue else { return nil }
                    let hand: Hand = switch n["hand"] as? String {
                    case "L": .left
                    case "T": .teacher
                    default: .right
                    }
                    return ScoreNote(
                        midi: midi, hand: hand, tieContinuation: n["tie"] as? Bool ?? false,
                        duration: (n["dur"] as? NSNumber)?.doubleValue ?? 0.25, finger: (n["fing"] as? NSNumber)?.intValue ?? 0,
                        slur: n["slur"] as? Bool ?? false, grace: n["grace"] as? Bool ?? false,
                        staccato: n["stac"] as? Bool ?? false,
                    )
                },
            )
        }
        let signatures: [TimeSignature]
        if let sigs = o["sigs"] as? [[NSNumber]], !sigs.isEmpty {
            signatures = sigs.map { TimeSignature(beats: $0[0].intValue, beatType: $0[1].intValue) }
        } else {
            signatures = [TimeSignature(beats: (o["beats"] as? NSNumber)?.intValue ?? 4, beatType: (o["beatType"] as? NSNumber)?.intValue ?? 4)]
        }
        guard let end = (o["end"] as? NSNumber)?.doubleValue else { throw MusicXmlError(message: "这份乐谱读不出来。") }
        let score = Score(steps: steps, endTime: end, signatures: signatures)
        return LoadedScore(
            title: o["title"] as? String ?? "", score: score,
            measures: (o["measures"] as? NSNumber)?.intValue ?? score.measureCount, quarterBpm: (o["bpm"] as? NSNumber)?.doubleValue ?? 0,
            numbers: MeasureNumbers(printed: (o["nums"] as? [NSNumber])?.map(\.intValue) ?? []),
        )
    }
}

/// The piece as the robot-hands page takes it: every student note with its hand, start and length in whole notes, and printed finger.
func handsPieceJSON(_ score: Score, secPerWhole: Double) -> String {
    var notes: [[String: Any]] = []
    for s in score.steps {
        for n in s.notes where n.hand != .teacher && !n.tieContinuation && !n.grace {
            var o: [String: Any] = ["midi": n.midi, "start": s.time, "dur": n.duration, "hand": n.hand == .left ? "L" : "R"]
            if (1...5).contains(n.finger) { o["finger"] = n.finger }
            notes.append(o)
        }
    }
    let data = try! JSONSerialization.data(withJSONObject: ["secPerWhole": secPerWhole, "notes": notes])
    return String(decoding: data, as: UTF8.self)
}
