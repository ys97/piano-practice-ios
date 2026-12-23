import Foundation
import Testing
import ZIPFoundation
@testable import PianoPractice

func tempDir() -> URL {
    let d = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try! FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
    return d
}

@MainActor
struct PracticeStoreTests {
    let result = PassResult(expected: 10, hits: 9, misses: 1, wrongs: 0, pitch: 90, rhythm: 80, meanAbsDeviationMs: 45, measureErrors: [0, 1, 0])

    func attempt(_ at: Int64, rec: Bool = true) -> Attempt {
        Attempt(at: at, tempoMode: true, hands: .left, loop: 1...2, percent: 65, bpm: 52, result: result, recording: rec ? [
            .cursor(timeMs: 0, step: 0), .on(timeMs: 10, midi: 60, velocity: 90, channel: .student),
            .off(timeMs: 300, midi: 60, channel: .student), .on(timeMs: 0, midi: 48, velocity: 40, channel: .teacher),
        ] : nil)
    }

    @Test func recordsSurviveARestart() throws {
        let dir = tempDir()
        let a = PracticeStore(dir: dir)
        a.setTempoPercent("beyer:beyer-001-theme", 100.0 * 63 / 88)
        _ = a.addAttempt("beyer:beyer-001-theme", attempt(1))
        a.flush()
        let b = PracticeStore(dir: dir).piece("beyer:beyer-001-theme")
        #expect(b.tempoPercent == 100.0 * 63 / 88)
        #expect(b.attempts == [attempt(1)])
        #expect(PracticeStore(dir: dir).piece("builtin:other").tempoPercent == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).allSatisfy { !$0.hasSuffix(".tmp") })
    }

    @Test func wholePercentsSavedBeforeBpmStepsStillLoad() {
        #expect(PracticeStore.decodePiece(["tempoPercent": 68]).tempoPercent == 68)
    }

    @Test func onlyTheNewestPassesKeepTheirRecording() {
        let s = PracticeStore(dir: tempDir())
        for i in 0..<(PracticeStore.keepRecordings + 3) { _ = s.addAttempt("k", attempt(Int64(i))) }
        let all = s.piece("k").attempts
        #expect(all.count == PracticeStore.keepRecordings + 3)
        #expect(all.count { $0.recording == nil } == 3)
        #expect(all.first?.recording == nil)
        #expect(all.last?.recording?.count == 4)
    }

    @Test func courseStateRoundTrips() {
        let dir = tempDir()
        #expect(PracticeStore(dir: dir).course("beyer") == CourseState())
        let w = PracticeStore(dir: dir)
        w.saveCourse("beyer", CourseState(learnedThrough: 5, lastOpened: "beyer-003"))
        #expect(w.course("beyer") == CourseState(learnedThrough: 5, lastOpened: "beyer-003"))
        w.flush()
        #expect(PracticeStore(dir: dir).course("beyer") == CourseState(learnedThrough: 5, lastOpened: "beyer-003"))
    }

    @Test func versionBumpsOnWrite() {
        let s = PracticeStore(dir: tempDir())
        let v = s.version
        s.setTempoPercent("k", 60)
        #expect(s.version == v + 1)
    }

    private func dayMillis(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 10) -> Int64 {
        let d = Calendar.current.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
        return Int64(d.timeIntervalSince1970 * 1000)
    }

    private func timedAttempt(_ at: Int64, hits: Int = 10, expected: Int = 10, recordingEndMs: Int64? = nil) -> Attempt {
        Attempt(at: at, tempoMode: true, hands: .both, loop: nil, percent: 100, bpm: 80,
                result: PassResult(expected: expected, hits: hits, misses: expected - hits, wrongs: 0, pitch: 95, rhythm: 90, meanAbsDeviationMs: 20, measureErrors: []),
                recording: recordingEndMs.map { [.on(timeMs: 0, midi: 60, velocity: 90, channel: .student), .off(timeMs: $0, midi: 60, channel: .student)] })
    }

    @Test func statsAggregatesTodayStreakTotalDaysAndHitsWithoutDoubleCounting() {
        let dir = tempDir()
        let store = PracticeStore(dir: dir)
        let now = dayMillis(2026, 6, 15, 18)
        #expect(store.stats(now: now) == PracticeStats(todayAttempts: 0, todayMinutes: 0, streakDays: 0, totalDays: 0, totalHits: 0))
        _ = store.addAttempt("beyer:01", timedAttempt(dayMillis(2026, 6, 13), hits: 12))
        _ = store.addAttempt("beyer:01", timedAttempt(dayMillis(2026, 6, 14), hits: 8))
        _ = store.addAttempt("beyer:01", timedAttempt(dayMillis(2026, 6, 15, 9), hits: 15, recordingEndMs: 45_000))
        store.saveCourse("beyer", CourseState(learnedThrough: 1))
        store.lastOpenedPieceKey = "beyer:01"
        _ = store.importScore(name: "Demo", xml: "<score-partwise/>")
        store.flush()
        let reopened = PracticeStore(dir: dir)
        _ = reopened.addAttempt("beyer:02", timedAttempt(dayMillis(2026, 6, 15, 14), hits: 20, expected: 20))
        _ = reopened.piece("beyer:01")
        let st = reopened.stats(now: now)
        #expect(st.todayAttempts == 2)
        #expect(st.todayMinutes == 2)
        #expect(st.streakDays == 3)
        #expect(st.totalDays == 3)
        #expect(st.totalHits == 12 + 8 + 15 + 20)
    }

    @Test func statsStreakCountsEndingYesterdayAndBreaksOnGap() {
        let store = PracticeStore(dir: tempDir())
        for d in [10, 13, 14] { _ = store.addAttempt("k", timedAttempt(dayMillis(2026, 6, d), hits: 5)) }
        let y = store.stats(now: dayMillis(2026, 6, 15, 12))
        #expect(y.todayAttempts == 0)
        #expect(y.todayMinutes == 0)
        #expect(y.streakDays == 2)
        #expect(y.totalDays == 3)
        #expect(y.totalHits == 15)
        let gap = store.stats(now: dayMillis(2026, 6, 16, 12))
        #expect(gap.streakDays == 0)
        #expect(gap.totalDays == 3)
    }

    @Test func importedScoreLifecycleSurvivesRestart() async throws {
        let dir = tempDir()
        let store = PracticeStore(dir: dir)
        let xmlA = "<score-partwise><work><work-title>Alpha</work-title></work></score-partwise>"
        let xmlB = "<score-partwise><work><work-title>Beta</work-title></work></score-partwise>"
        let v0 = store.version
        let a = store.importScore(name: "Alpha", xml: xmlA, quarterBpm: 96)
        #expect(a.key.hasPrefix("import:"))
        #expect(a.key.count == "import:".count + 12)
        #expect(a.quarterBpm == 96)
        #expect(store.version == v0 + 1)
        #expect(store.loadImportedXml(a.key) == xmlA)
        try await Task.sleep(for: .milliseconds(5))
        let b = store.importScore(name: "Beta", xml: xmlB)
        #expect(store.listImports().map(\.key) == [b.key, a.key])
        store.renameImport(a.key, "Alpha Renamed")
        store.flush()
        let file = dir.appending(path: "imports/\(a.key.dropFirst("import:".count)).musicxml")
        #expect(FileManager.default.fileExists(atPath: file.path))
        let reopened = PracticeStore(dir: dir)
        let listed = reopened.listImports()
        #expect(listed.map(\.key) == [b.key, a.key])
        #expect(listed.first { $0.key == a.key }?.name == "Alpha Renamed")
        #expect(listed.first { $0.key == a.key }?.quarterBpm == 96)
        #expect(reopened.loadImportedXml(a.key) == xmlA)
        #expect(reopened.loadImportedXml(b.key) == xmlB)
        #expect(reopened.loadImportedXml("import:../escape") == nil)
        reopened.deleteImport(a.key)
        #expect(reopened.loadImportedXml(a.key) == nil)
        #expect(reopened.listImports().map(\.key) == [b.key])
        reopened.flush()
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(PracticeStore(dir: dir).listImports().map(\.key) == [b.key])
    }

    @Test func lastOpenedPieceKeyPersistsInSessionJson() {
        let dir = tempDir()
        let store = PracticeStore(dir: dir)
        #expect(store.lastOpenedPieceKey == nil)
        store.lastOpenedPieceKey = "beyer:beyer-003"
        #expect(store.lastOpenedPieceKey == "beyer:beyer-003")
        store.flush()
        #expect(FileManager.default.fileExists(atPath: dir.appending(path: "session.json").path))
        #expect(PracticeStore(dir: dir).lastOpenedPieceKey == "beyer:beyer-003")
        let reopened = PracticeStore(dir: dir)
        reopened.lastOpenedPieceKey = nil
        reopened.flush()
        #expect(PracticeStore(dir: dir).lastOpenedPieceKey == nil)
    }
}

func zipData(_ entries: [(String, String)]) throws -> Data {
    let archive = try Archive(accessMode: .create)
    for (name, text) in entries {
        let data = Data(text.utf8)
        try archive.addEntry(with: name, type: .file, uncompressedSize: Int64(data.count)) { pos, size in
            data.subdata(in: Int(pos)..<Int(pos) + size)
        }
    }
    return archive.data!
}

struct MusicXmlTests {
    let xml = "<?xml version=\"1.0\"?><score-partwise version=\"3.1\"></score-partwise>"

    @Test func plainXml() throws {
        #expect(try MusicXml.decode(Data(("\u{FEFF}" + xml).utf8)) == xml)
    }

    @Test func mxlFollowsContainer() throws {
        let container = "<container><rootfiles><rootfile full-path=\"score/piece.xml\"/></rootfiles></container>"
        let bytes = try zipData([("mimetype", "application/vnd.recordare.musicxml"), ("META-INF/container.xml", container), ("other.xml", "<x/>"), ("score/piece.xml", xml)])
        #expect(try MusicXml.decode(bytes) == xml)
    }

    @Test func mxlWithoutContainer() throws {
        #expect(try MusicXml.decode(zipData([("piece.musicxml", xml)])) == xml)
    }

    @Test func rejectsOtherFiles() {
        #expect(throws: MusicXmlError.self) { try MusicXml.decode(Data("hello".utf8)) }
    }
}

struct ScoreWebParseTests {
    @Test func teacherNotesDurationsAndTimeSignatures() throws {
        let json = """
        {"title": "t", "end": 2.0, "measures": 2, "bpm": 96, "parts": 2,
         "sigs": [[4, 4], [3, 4]],
         "steps": [
           {"measure": 0, "time": 0, "notes": [
             {"midi": 72, "hand": "R", "tie": false, "dur": 0.25},
             {"midi": 60, "hand": "L", "tie": false, "dur": 0.5},
             {"midi": 48, "hand": "T", "tie": false, "dur": 1.0},
             {"midi": null, "hand": "R"}]},
           {"measure": 1, "time": 1.0, "notes": [{"midi": 72, "hand": "R", "tie": true, "dur": 0.25}]}
         ]}
        """
        let l = try ScoreJSON.parse(json)
        let notes = l.score.steps[0].notes
        #expect(notes.map(\.hand) == [.right, .left, .teacher])
        #expect(notes.map(\.duration) == [0.25, 0.5, 1.0])
        #expect(l.score.hasTeacher)
        #expect(l.score.steps[1].notes.count == 1 && l.score.steps[1].notes[0].tieContinuation)
        #expect(l.score.signatures == [TimeSignature(beats: 4, beatType: 4), TimeSignature(beats: 3, beatType: 4)])
        #expect(l.quarterBpm == 96)
    }

    @Test func withoutSignaturesFallsBackToBeats() throws {
        let l = try ScoreJSON.parse(#"{"end": 1.0, "beats": 3, "beatType": 8, "steps": []}"#)
        #expect(l.score.signatures == [TimeSignature(beats: 3, beatType: 8)])
        #expect(l.score.beatUnit == 8)
    }

    @Test func parsesSlurFlagWithFalseDefault() throws {
        let json = """
        {"title": "slurs", "end": 1.0, "measures": 1, "steps": [
          {"measure": 0, "time": 0, "notes": [
            {"midi": 60, "hand": "R", "dur": 0.25, "slur": true},
            {"midi": 64, "hand": "R", "dur": 0.25, "slur": false},
            {"midi": 67, "hand": "R", "dur": 0.25}
          ]}
        ]}
        """
        #expect(try ScoreJSON.parse(json).score.steps[0].notes.map(\.slur) == [true, false, false])
    }

    @Test func parsesStaccatoFlagWithFalseDefault() throws {
        let json = """
        {"title": "stac", "end": 1.0, "measures": 1, "steps": [
          {"measure": 0, "time": 0, "notes": [
            {"midi": 60, "hand": "R", "dur": 0.25, "stac": true},
            {"midi": 64, "hand": "R", "dur": 0.25}
          ]}
        ]}
        """
        #expect(try ScoreJSON.parse(json).score.steps[0].notes.map(\.staccato) == [true, false])
    }

    @Test func handsPlanStateHasExpectedLifecycleEntries() {
        #expect(PlanState.allCases == [.idle, .planning, .ready, .failed])
    }
}

struct HandsWebTests {
    @Test func pieceKeepsStudentNotesWithHandsAndPrintedFingers() throws {
        let score = Score(steps: [
            step(0, 0, 0.0, [ScoreNote(midi: 60, hand: .right, duration: 0.5, finger: 1), ScoreNote(midi: 48, hand: .left, duration: 0.5), ScoreNote(midi: 36, hand: .teacher)]),
            step(1, 0, 0.5, [ScoreNote(midi: 60, hand: .right, tieContinuation: true), ScoreNote(midi: 62, hand: .right, finger: 2)]),
        ], endTime: 1.0, signatures: [TimeSignature(beats: 4, beatType: 4)])
        let o = try JSONSerialization.jsonObject(with: Data(handsPieceJSON(score, secPerWhole: 2.0).utf8)) as! [String: Any]
        #expect(o["secPerWhole"] as? Double == 2.0)
        let notes = o["notes"] as! [[String: Any]]
        #expect(notes.count == 3)
        #expect(notes[0]["midi"] as? Int == 60)
        #expect(notes[0]["hand"] as? String == "R")
        #expect(notes[0]["finger"] as? Int == 1)
        #expect(notes[0]["dur"] as? Double == 0.5)
        #expect(notes[1]["hand"] as? String == "L")
        #expect(notes[1]["finger"] == nil)
        #expect(notes[2]["midi"] as? Int == 62)
        #expect(notes[2]["start"] as? Double == 0.5)
    }
}

/// Pins the shape of the generated arrangement (tools/entertainer/convert.py in the Android repo).
struct EntertainerTests {
    let xml = try! MusicXml.decode(AppState.bundled("scores/the-entertainer.musicxml")!)

    private func count(_ s: String) -> Int { xml.components(separatedBy: s).count - 1 }

    @Test func oneTwoStaffPianoPartInTwoFourCMajor() {
        #expect(count("<score-part ") == 1)
        #expect(xml.contains("<part-name>Piano</part-name>"))
        #expect(xml.contains("<staves>2</staves>"))
        #expect(xml.contains("<beats>2</beats>") && xml.contains("<beat-type>4</beat-type>"))
        #expect(xml.contains("<fifths>0</fifths>"))
        #expect(xml.contains("<per-minute>100</per-minute>"))
        #expect(count("<measure ") == 40)
    }

    @Test func readsCleanlyForABeginner() {
        #expect(!xml.contains("<time-modification>"))
        #expect(!xml.contains("<type>16th</type>"))
    }

    @Test func endsOnE5AndC6OverC2() throws {
        let score = try ScoreJSON.parse(CourseScoresTests.extractJson(xml)).score
        let last = try #require(score.steps.last)
        #expect(last.measure == 39)
        #expect(score.expected(last, .right) == [76, 84])
        #expect(score.expected(last, .left) == [36])
    }
}
