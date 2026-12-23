import Foundation
import Testing
@testable import PianoPractice

private final class BundleToken {}

func resource(_ path: String) -> Data {
    try! Data(contentsOf: Bundle(for: BundleToken.self).bundleURL.appending(path: "Resources/\(path)"))
}

func zipFiles(_ files: [(String, Data)]) throws -> Data {
    try zipData(files.map { ($0.0, String(decoding: $0.1, as: UTF8.self)) })
}

struct CourseTests {
    let entries = CourseIndex.parse(.beyer, String(decoding: resource("beyer/index.json"), as: UTF8.self))

    @Test func parsesTheSampleIndex() {
        #expect(entries.map(\.id) == ["prep-01", "beyer-001-theme", "beyer-001-v01", "beyer-003"])
        #expect(entries[0].number == nil)
        #expect(entries[0].studentHand == .right)
        let theme = entries[1]
        #expect(theme.number == 1)
        #expect(theme.label == "第1条 主题")
        #expect(theme.bpm == 96)
        #expect(theme.teacherPart)
        #expect(theme.studentHand == nil)
        #expect(entries[2].focus == nil)
        #expect(entries[3].key == "a")
        #expect(entries[3].storeKey == "beyer:beyer-003")
    }

    @Test func everySampleFileIsMusicXmlWithTheContractedParts() throws {
        for e in entries {
            let xml = try MusicXml.decode(resource(e.file))
            #expect(xml.contains("<part-name>Piano</part-name>"), "\(e.file)")
            #expect(xml.contains("<part-name>Teacher</part-name>") == e.teacherPart, "\(e.file)")
        }
    }

    @Test func missingEmptyOrBrokenIndexIsEmpty() {
        #expect(CourseIndex.parse(.beyer, nil).isEmpty)
        #expect(CourseIndex.parse(.beyer, "").isEmpty)
        #expect(CourseIndex.parse(.beyer, "[]").isEmpty)
        #expect(CourseIndex.parse(.beyer, "{not json").isEmpty)
        #expect(CourseIndex.parse(.beyer, #"[{"label": "no id"}]"#).isEmpty)
    }

    @Test func themeAndVariationsGroupUnderOneNumber() {
        let g = CourseIndex.groups(entries)
        #expect(g.map(\.number) == [nil, 1, 3])
        #expect(g.map(\.kind) == [.prep, .numbered, .numbered])
        #expect(g[1].members.map(\.index) == [1, 2])
        #expect(g.map(\.headed) == [true, true, false])
    }

    @Test func preparatoryAndScaleEntriesGroupByIdPrefix() {
        let g = CourseIndex.groups(CourseIndex.parse(.beyer, String(decoding: resource("beyer/index-scales.json"), as: UTF8.self)))
        #expect(g.map(\.title) == ["预备练习", "第 1 条", "第 109 条", "音阶练习"])
        #expect(g[0].members.map(\.entry.id) == ["prep-01", "prep-02"])
        #expect(g[3].members.map(\.entry.id) == ["scale-01", "scale-02"])
        #expect(g[3].members.map(\.index) == [4, 5])
    }

    @Test func namedGroupsHeadConsecutiveEntriesAndKeepTheBookInTheStoreKey() {
        func entry(_ id: String, _ group: String?) -> String {
            #"{"id": "\#(id)", "number": null, "label": "\#(id)", "file": "x/\#(id).musicxml", "group": \#(group.map { "\"\($0)\"" } ?? "null")}"#
        }
        let json = "[" + [entry("th1-01", "中央 C"), entry("th1-02", "中央 C"), entry("th1-03", "新音 D、B"), entry("th1-04", "中央 C")].joined(separator: ",") + "]"
        let th = CourseIndex.parse(.thompson1, json)
        #expect(th[0].storeKey == "thompson1:th1-01")
        let g = CourseIndex.groups(th)
        #expect(g.map(\.title) == ["中央 C", "新音 D、B", "中央 C"])
        #expect(g.map { $0.members.map(\.index) } == [[0, 1], [2], [3]])
        #expect(g.allSatisfy { $0.kind == .section })
    }

    // Marked tempo 88: percent is derived from bpm and floored, as 跟弹 records it.
    private func attempt(_ bpm: Int, _ overall: Int, hands: HandSelection = .both, loop: Measures? = nil, tempo: Bool = true, target: Int = 88) -> Attempt {
        Attempt(at: 0, tempoMode: tempo, hands: hands, loop: loop, percent: bpm * 100 / target, bpm: bpm,
                result: PassResult(expected: 10, hits: 10, misses: 0, wrongs: 0, pitch: overall, rhythm: tempo ? overall : nil, meanAbsDeviationMs: nil, measureErrors: []))
    }

    @Test func passCriteriaNeedBothHandsFullSpeedScoreAndAWholePass() {
        let c = PassCriteria()
        #expect(c.passes(attempt(88, 90)))
        #expect(c.passes(attempt(92, 90)))
        #expect(!c.passes(attempt(87, 99)))
        #expect(!c.passes(attempt(88, 89)))
        #expect(!c.passes(attempt(88, 95, hands: .right)))
        #expect(!c.passes(attempt(88, 95, loop: 0...1)))
        #expect(!c.passes(attempt(88, 95, tempo: false)))
        #expect(PassCriteria(requireBothHands: false, percent: 80, score: 85).passes(attempt(71, 85, hands: .left)))
        #expect(c.neededBpm(88) == 88)
        #expect(PassCriteria(percent: 80).neededBpm(88) == 71)
    }

    private let c = PassCriteria()
    private func progress(_ attempts: Attempt..., tempoPercent: Double? = 60, criteria: PassCriteria = PassCriteria()) -> PianoPractice.Progress {
        progressOf(0, PieceRecord(tempoPercent: tempoPercent, attempts: attempts), CourseState(), criteria, 88)
    }

    @Test func progressStatuses() {
        #expect(progressOf(0, PieceRecord(), CourseState(), c, 88) == PianoPractice.Progress(status: .notStarted, target: 88))
        let chosen = progress()
        #expect(chosen.status == .practicing)
        #expect(chosen.missingLine == "还差：按速度模式完整弹一遍")
        #expect(chosen.resultLine == nil)
        let manual = progressOf(2, PieceRecord(), CourseState(learnedThrough: 2), c, 88)
        #expect(manual == PianoPractice.Progress(status: .passed, target: 88, manual: true))
        #expect(manual.missingLine == nil)
        #expect(progressOf(3, PieceRecord(), CourseState(learnedThrough: 2), c, 88).status == .notStarted)
    }

    @Test func waitModeHundredsDoNotCount() {
        let p = progress(attempt(88, 100, tempo: false), attempt(60, 100, tempo: false), attempt(88, 98, loop: 0...3))
        #expect(p.status == .practicing)
        #expect(p.resultLine == nil)
        #expect(p.practiceLine == "等待模式最高 100 分")
        #expect(p.missingLine == "还差：按速度模式完整弹一遍")
    }

    @Test func belowTempoAsksForTempo() {
        let p = progress(attempt(84, 93), attempt(72, 96, tempo: false), tempoPercent: 100)
        #expect(p.resultLine == "按速度最高 93 分 · ♩=84")
        #expect(p.missingLine == "还差：原速（最快 ♩=84 / 88）")
        #expect(progress(attempt(80, 93), criteria: PassCriteria(percent: 95)).missingLine == "还差：速度 ♩=84（最快 ♩=80）")
    }

    @Test func atTempoAsksForScore() {
        let p = progress(attempt(88, 85), attempt(84, 93))
        #expect(p.resultLine == "按速度最高 93 分 · ♩=84")
        #expect(p.missingLine == "还差：90 分（原速最高 85）")
        #expect(progress(attempt(88, 85)).resultLine == "按速度最高 85 分 · 原速")
    }

    @Test func oneHandRunsOfATwoHandPieceAskForBothHands() {
        let p = progress(attempt(88, 95, hands: .right))
        #expect(p.missingLine == "还差：双手")
        #expect(p.practiceLine == "单手最高 95 分")
        #expect(progress(attempt(88, 95, hands: .right), criteria: PassCriteria(requireBothHands: false)).status == .passed)
    }

    @Test func passingAttemptPasses() {
        let p = progress(attempt(88, 91), attempt(84, 99), attempt(88, 100, tempo: false))
        #expect(p.status == .passed)
        #expect(!p.manual)
        #expect(p.missingLine == nil)
        #expect(p.resultLine == "过关 91 分 · 原速")
        #expect(!progressOf(0, PieceRecord(tempoPercent: nil, attempts: [attempt(88, 91)]), CourseState(learnedThrough: 0), c, 88).manual)
    }

    @Test func targetBpmCountsTheTimeSignatureBeat() {
        var e = entries[1]
        e.time = "3/4"
        #expect(e.targetBpm == e.bpm)
        e.time = "6/8"
        #expect(e.targetBpm == e.bpm * 2)
    }

    @Test func continueGoesToTheLastOpenedUnlessItIsPassed() {
        func progress(_ passed: Set<Int>) -> (Int) -> PianoPractice.Progress { { PianoPractice.Progress(status: passed.contains($0) ? .passed : .notStarted, target: 88) } }
        #expect(currentEntry(entries, CourseState(), progress([])) == 0)
        #expect(currentEntry(entries, CourseState(lastOpened: "beyer-001-v01"), progress([0, 1])) == 2)
        #expect(currentEntry(entries, CourseState(lastOpened: "beyer-001-v01"), progress([0, 1, 2])) == 3)
        #expect(currentEntry(entries, CourseState(lastOpened: "beyer-003"), progress([0, 2, 3])) == 1)
        #expect(currentEntry(entries, CourseState(), progress([0, 1, 2, 3])) == nil)
        #expect(currentEntry([], CourseState(), progress([])) == nil)
    }

    private func attemptAt(_ at: Int64, _ overall: Int, tempo: Bool = true) -> Attempt {
        Attempt(at: at, tempoMode: tempo, hands: .both, loop: nil, percent: 100, bpm: 88,
                result: PassResult(expected: 10, hits: 10, misses: 0, wrongs: 0, pitch: overall, rhythm: tempo ? overall : nil, meanAbsDeviationMs: nil, measureErrors: []))
    }

    @Test func reviewEntryPicksLowestCountingScoreAndBreaksTiesByOldestAttempt() {
        #expect(reviewEntry([], { _ in PieceRecord() }) == nil)
        var records = [
            entries[0].storeKey: PieceRecord(attempts: [attemptAt(300, 95)]),
            entries[1].storeKey: PieceRecord(attempts: [attemptAt(500, 82), attemptAt(600, 88)]),
            entries[2].storeKey: PieceRecord(attempts: [attemptAt(100, 88)]),
            entries[3].storeKey: PieceRecord(attempts: [attemptAt(200, 92)]),
        ]
        #expect(reviewEntry(entries, { records[$0.storeKey] ?? PieceRecord() }) == 2)
        records[entries[3].storeKey] = PieceRecord(attempts: [attemptAt(999, 100, tempo: false)])
        #expect(reviewEntry(entries, { records[$0.storeKey] ?? PieceRecord() }) == 3)
    }

    @Test func parseCustomBookIdSupportsObjectAndArrayAndSetsStoreKey() {
        let json = """
        {"id": "czerny599", "zh": "车尔尼599", "title": "车尔尼钢琴初步教程 Op.599", "unit": "条练习",
         "entries": [{"id": "op599-01", "number": 1, "label": "第1条", "file": "01.musicxml", "bpm": 84}]}
        """
        let parsed = CourseIndex.parse(bookId: "czerny599", json)
        #expect(parsed.count == 1)
        #expect(parsed[0].bookId == "czerny599")
        #expect(parsed[0].storeKey == "czerny599:op599-01")
        #expect(parsed[0].bpm == 84)
    }

    @Test func coursePacksImportListReadAndDelete() throws {
        let packs = CoursePacks(dir: tempDir())
        #expect(packs.list().map(\.id) == ["beyer", "thompson1", "thompson2"])
        #expect(packs.list()[0].builtin == .beyer)
        let builtin = Book.beyer.courseBook
        let beyerEntries = packs.entries(builtin) { path in
            #expect(path == "scores/beyer/index.json")
            return String(decoding: resource("beyer/index.json"), as: UTF8.self)
        }
        #expect(beyerEntries.count == 4)
        let bytes = packs.readScoreData(builtin, "beyer/prep-01.musicxml") { path in
            #expect(path == "scores/beyer/prep-01.musicxml")
            return Data("xml-bytes".utf8)
        }
        #expect(bytes == Data("xml-bytes".utf8))

        let xml1 = "<score-partwise>czerny-1</score-partwise>"
        let objIndex = """
        {"id": "czerny599", "zh": "车尔尼599", "title": "车尔尼 Op.599", "unit": "条练习",
         "entries": [{"id": "c01", "number": 1, "label": "第1条", "file": "01.musicxml", "bpm": 90}]}
        """
        let pack1 = try packs.importZip(fileName: "ignored.zip", zipData: zipData([("index.json", objIndex), ("01.musicxml", xml1)]))
        #expect(pack1.id == "czerny599")
        #expect(pack1.zh == "车尔尼599")
        #expect(pack1.builtin == nil)

        let arrIndex = #"[{"id": "a01", "number": 1, "label": "曲1", "file": "scores/a01.musicxml"}]"#
        let xml2 = "<score-partwise>album-1</score-partwise>"
        let pack2 = try packs.importZip(fileName: "AlbumPack.zip", zipData: zipData([("AlbumPack/index.json", arrIndex), ("AlbumPack/scores/a01.musicxml", xml2)]))
        #expect(pack2.id == "albumpack")
        #expect(pack2.zh == "AlbumPack")
        #expect(packs.list().map(\.id) == ["beyer", "thompson1", "thompson2", "albumpack", "czerny599"])

        let loaded1 = packs.entries(pack1) { _ in nil }
        #expect(loaded1.count == 1)
        #expect(loaded1[0].storeKey == "czerny599:c01")
        #expect(packs.readScoreData(pack1, loaded1[0].file) { _ in nil } == Data(xml1.utf8))
        #expect(packs.readScoreData(pack1, "../escape.xml") { _ in nil } == nil)
        let loaded2 = packs.entries(pack2) { _ in nil }
        #expect(loaded2[0].storeKey == "albumpack:a01")
        #expect(packs.readScoreData(pack2, loaded2[0].file) { _ in nil } == Data(xml2.utf8))

        packs.delete("beyer")
        packs.delete("czerny599")
        #expect(packs.list().map(\.id) == ["beyer", "thompson1", "thompson2", "albumpack"])
    }

    @Test func aThompson2PackImportedBeforeTheBuiltInBookYieldsToIt() throws {
        let dir = tempDir()
        let pack = dir.appending(path: "thompson2")
        try FileManager.default.createDirectory(at: pack, withIntermediateDirectories: true)
        try #"{"id":"thompson2","zh":"小汤2","title":"约翰·汤普森简易钢琴教程 第二册","unit":"首曲子"}"#
            .write(to: pack.appending(path: "pack.json"), atomically: true, encoding: .utf8)
        try #"[{"id":"th2-01","label":"上学的日子","file":"01.musicxml"}]"#
            .write(to: pack.appending(path: "index.json"), atomically: true, encoding: .utf8)
        let packs = CoursePacks(dir: dir)
        #expect(packs.list().map(\.id) == ["beyer", "thompson1", "thompson2"])
        #expect(packs.list().first { $0.id == "thompson2" }?.builtin == .thompson2)
        packs.delete("thompson2")
        #expect(FileManager.default.fileExists(atPath: pack.path))

        let zipIndex = #"{"id":"thompson2","zh":"小汤2","title":"约翰·汤普森简易钢琴教程 第二册","unit":"首曲子","entries":[{"id":"th2-01","label":"上学的日子","file":"01.musicxml"}]}"#
        let imported = try packs.importZip(fileName: "thompson2.zip", zipData: zipData([("index.json", zipIndex), ("01.musicxml", "<score-partwise/>")]))
        #expect(imported.id == "pack-thompson2")
        #expect(packs.list().map(\.id) == ["beyer", "thompson1", "thompson2", "pack-thompson2"])
    }

    @Test func coursePacksRejectsZipSlipAndInvalidPacks() throws {
        let packs = CoursePacks(dir: tempDir())
        let valid = #"[{"id": "x1", "number": 1, "label": "X", "file": "x.musicxml"}]"#
        for files in [
            [("index.json", valid), ("../evil.txt", "nope")],
            [("index.json", valid), ("sub/../../evil.txt", "nope")],
            [("index.json", valid), ("/etc/passwd", "nope")],
            [("01.musicxml", "<score/>")],
            [("index.json", "[]")],
        ] {
            let zip = try zipData(files)
            #expect(throws: (any Error).self, "\(files.map(\.0))") { try packs.importZip(fileName: "bad.zip", zipData: zip) }
        }
        #expect(packs.list().map(\.id) == ["beyer", "thompson1", "thompson2"])
    }
}
