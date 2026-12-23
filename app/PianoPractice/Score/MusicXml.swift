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
