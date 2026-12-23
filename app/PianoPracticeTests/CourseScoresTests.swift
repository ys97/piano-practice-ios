import Foundation
import Testing
@testable import PianoPractice

/// A small DOM over `XMLParser` (iOS has no XMLDocument).
final class XNode {
    let tag: String
    let attrs: [String: String]
    var children: [XNode] = []
    var text = ""

    init(_ tag: String, _ attrs: [String: String]) {
        self.tag = tag
        self.attrs = attrs
    }

    func all(_ t: String) -> [XNode] { children.filter { $0.tag == t } }
    func child(_ t: String) -> XNode? { children.first { $0.tag == t } }
    var value: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    static func parse(_ xml: String) -> XNode {
        final class Builder: NSObject, XMLParserDelegate {
            var stack = [XNode("#doc", [:])]
            func parser(_ p: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
                let n = XNode(name, attributes)
                stack.last!.children.append(n)
                stack.append(n)
            }
            func parser(_ p: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) { stack.removeLast() }
            func parser(_ p: XMLParser, foundCharacters s: String) { stack.last!.text += s }
        }
        let b = Builder()
        let p = XMLParser(data: Data(xml.utf8))
        p.delegate = b
        p.parse()
        return b.stack[0].children[0]
    }
}

/// Every entry of every shipped course index parses with `CourseIndex`, decodes with `MusicXml.decode`
/// and yields follow steps that `WaitFollower` can play through. `extractJson` stands in for score.js
/// extract() (OSMD does not run in a unit test); its output goes through the app's own `ScoreJSON.parse`.
struct CourseScoresTests {
    private func indexText(_ b: Book) -> String { String(data: AppState.bundled(b.indexPath)!, encoding: .utf8)! }

    @Test func everyIndexRowParses() throws {
        for b in Book.allCases {
            let rows = (try JSONSerialization.jsonObject(with: Data(indexText(b).utf8)) as! [Any]).count
            #expect(rows > 0, "\(b.id)")
            #expect(CourseIndex.parse(b, indexText(b)).count == rows, "\(b.id)")
        }
    }

    @Test func thompson2IndexListsEveryScoreOnce() throws {
        let entries = CourseIndex.parse(.thompson2, indexText(.thompson2))
        #expect(entries.count == 91)
        #expect(Set(entries.map(\.id)).count == 91)
        let dir = try #require(Bundle.main.resourceURL?.appending(path: "scores/thompson2"))
        let files = Set(try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasSuffix(".musicxml") })
        var listed = Set<String>()
        for e in entries {
            #expect(AppState.bundled("scores/\(e.file)") != nil, "\(e.storeKey) missing \(e.file)")
            listed.insert((e.file as NSString).lastPathComponent)
        }
        #expect(files == listed)
    }

    @Test(arguments: Book.allCases)
    func everyEntryDecodesAndFollows(book: Book) throws {
        for e in CourseIndex.parse(book, indexText(book)) {
            let xml = try MusicXml.decode(AppState.bundled("scores/\(e.file)")!)
            let loaded = try ScoreJSON.parse(Self.extractJson(xml))
            let score = e.studentHand.map(loaded.score.withStudentHand) ?? loaded.score
            let ts = e.time.split(separator: "/").map { Int($0)! }
            #expect(score.signatures.first == TimeSignature(beats: ts[0], beatType: ts[1]), "\(e.storeKey) time")
            #expect(score.hasTeacher == e.teacherPart, "\(e.storeKey) teacher notes")
            let student = score.steps.flatMap { $0.notes.filter { $0.hand != .teacher } }
            #expect(!student.isEmpty, "\(e.storeKey) no student notes")
            for n in student {
                #expect((21...108).contains(n.midi), "\(e.storeKey) midi \(n.midi)")
                if let h = e.studentHand { #expect(n.hand == h, "\(e.storeKey) hand") }
            }
            #expect(playsThrough(score), "\(e.storeKey) does not play through")
        }
    }

    @Test func teacherPartIsNotFollowed() throws {
        let xml = """
        <score-partwise><part-list>
        <score-part id="P1"><part-name>Piano</part-name></score-part>
        <score-part id="P2"><part-name>Teacher</part-name></score-part></part-list>
        <part id="P1"><measure number="1"><attributes><divisions>1</divisions></attributes>
          <note><pitch><step>C</step><octave>5</octave></pitch><duration>4</duration><staff>1</staff></note></measure></part>
        <part id="P2"><measure number="1"><attributes><divisions>1</divisions></attributes>
          <note><pitch><step>C</step><octave>3</octave></pitch><duration>4</duration><staff>1</staff></note></measure></part>
        </score-partwise>
        """
        let score = try ScoreJSON.parse(Self.extractJson(xml)).score
        #expect(score.steps.map(\.notes) == [[ScoreNote(midi: 72, hand: .right, duration: 1.0), ScoreNote(midi: 48, hand: .teacher, duration: 1.0)]])
        #expect(score.expected(score.steps[0], .both) == [72])
    }

    private func playsThrough(_ score: Score) -> Bool {
        let f = WaitFollower(score, .both)
        var guardCount = 0
        while !f.finished {
            guardCount += 1
            guard guardCount < 100_000, let want = f.remaining.first else { return false }
            if f.onNoteOn(want).contains(where: { if case .wrong = $0 { true } else { false } }) { return false }
        }
        return true
    }

    /// MusicXML -> the JSON score.js extract() hands to the app: every part, repeats unrolled,
    /// hand R/L from the staff of the first part and T for later parts, one signature per measure.
    static func extractJson(_ xml: String) -> String {
        let doc = XNode.parse(xml)
        let parts = doc.all("part")
        let first = parts[0].all("measure")
        let order = unrollRepeats(first)
        var notesAt: [Double: [[String: Any]]] = [:]
        var measureAt: [Double: Int] = [:]
        var end = 0.0
        for (pi, part) in parts.enumerated() {
            let measures = part.all("measure")
            var divisions = 1.0
            var offset = 0.0
            for mi in order {
                var t = 0.0, longest = 0.0, lastOnset = 0.0
                func duration(_ n: XNode) -> Double { (Double(n.child("duration")?.value ?? "0") ?? 0) / divisions / 4 }
                for c in measures[mi].children {
                    switch c.tag {
                    case "attributes": if let d = c.child("divisions") { divisions = Double(d.value)! }
                    case "backup": t -= duration(c)
                    case "forward": t += duration(c)
                    case "note":
                        if c.child("grace") != nil { continue }
                        let len = duration(c)
                        let onset = c.child("chord") != nil ? lastOnset : t
                        if c.child("chord") == nil {
                            lastOnset = t
                            t += len
                        }
                        longest = max(longest, t)
                        guard let pitch = c.child("pitch") else { continue }
                        let stepName = pitch.child("step")!.value
                        let alter = Int(Double(pitch.child("alter")?.value ?? "0") ?? 0)
                        let octave = Int(pitch.child("octave")!.value)!
                        let staff = Int(c.child("staff")?.value ?? "1") ?? 1
                        let ties = c.all("tie").map { $0.attrs["type"] ?? "" }
                        let time = offset + onset
                        let semis = Array("C D EF G A B").firstIndex(of: Character(stepName))!
                        notesAt[time, default: []].append([
                            "midi": (octave + 1) * 12 + semis + alter, "hand": pi >= 1 ? "T" : staff >= 2 ? "L" : "R",
                            "tie": ties.contains("stop"), "dur": len,
                        ])
                        if measureAt[time] == nil { measureAt[time] = mi }
                    default: break
                    }
                }
                offset += longest
            }
            end = max(end, offset)
        }
        let steps = notesAt.keys.sorted().map { time in ["measure": measureAt[time]!, "time": time, "notes": notesAt[time]!] as [String: Any] }
        var sig = [4, 4]
        var sigs: [[Int]] = []
        for m in first {
            if let ts = m.child("attributes")?.child("time") { sig = [Int(ts.child("beats")!.value)!, Int(ts.child("beat-type")!.value)!] }
            sigs.append(sig)
        }
        let o: [String: Any] = ["end": end, "measures": first.count, "parts": parts.count, "sigs": sigs, "steps": steps]
        return String(decoding: try! JSONSerialization.data(withJSONObject: o), as: UTF8.self)
    }

    /// Measure indices in playing order: each backward repeat jumps once to the last forward
    /// repeat; on the second pass the bars of a first ending are skipped.
    private static func unrollRepeats(_ measures: [XNode]) -> [Int] {
        var out: [Int] = []
        var start = 0
        var done = Set<Int>()
        var secondPass = false
        var open: String?
        var i = 0
        while i < measures.count {
            let bars = measures[i].all("barline")
            let marks = bars.compactMap { $0.child("ending") }
            if let s = marks.first(where: { $0.attrs["type"] == "start" }) { open = s.attrs["number"] }
            let ending = open ?? marks.first?.attrs["number"]
            if marks.contains(where: { $0.attrs["type"] != "start" }) { open = nil }
            if secondPass && ending == "1" {
                i += 1
                continue
            }
            if let ending, ending != "1" { secondPass = false }
            if bars.contains(where: { $0.child("repeat")?.attrs["direction"] == "forward" }) { start = i }
            out.append(i)
            if bars.contains(where: { $0.child("repeat")?.attrs["direction"] == "backward" }) {
                if done.insert(i).inserted {
                    secondPass = true
                    i = start
                    continue
                }
                secondPass = false
            }
            i += 1
        }
        return out
    }
}
