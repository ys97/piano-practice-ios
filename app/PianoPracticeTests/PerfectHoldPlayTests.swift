import Foundation
import Testing
@testable import PianoPractice

/// Perfect wait-mode play of every bundled score: together, full beats, no mistakes.
struct PerfectHoldPlayTests {
    @Test func everyBundledScorePlaysCleanlyWithFullBeats() throws {
        for (name, score) in try bundledScores() {
            try play(score, name: name, overlapMs: 0)
            try play(score, name: name, overlapMs: 50)
        }
    }

    /// Stall on every step, then strike that step together 10 ms apart.
    @Test func everyBundledScoreStallsThenPlaysTogether() throws {
        for (name, score) in try bundledScores() {
            try stallTogether(score, name: name, lowestFirst: true)
            try stallTogether(score, name: name, lowestFirst: false)
        }
    }

    private func bundledScores() throws -> [(String, Score)] {
        var out: [(String, Score)] = []
        let builtIns = try JSONSerialization.jsonObject(with: AppState.bundled("scores/index.json")!) as! [[String: Any]]
        for row in builtIns {
            let file = row["file"] as! String
            out.append((file, try load(file)))
        }
        for book in Book.allCases {
            let index = String(data: AppState.bundled(book.indexPath)!, encoding: .utf8)!
            for e in CourseIndex.parse(book, index) {
                var score = try load(e.file)
                if let h = e.studentHand { score = score.withStudentHand(h) }
                out.append((e.storeKey, score))
            }
        }
        return out
    }

    private func load(_ file: String) throws -> Score {
        let xml = try MusicXml.decode(AppState.bundled("scores/\(file)")!)
        return try ScoreJSON.parse(CourseScoresTests.extractJson(xml)).score
    }

    private func play(_ score: Score, name: String, overlapMs: Double) throws {
        let mpw = 2000.0
        let f = WaitFollower(score, .both, toleranceMs: 180, holdFullBeats: true, msPerWhole: mpw)
        var t = 0.0
        var sounding: [Int: Double] = [:]
        var steps = 0
        let expected = score.steps.reduce(0) { $0 + score.expected($1, .both).count }
        var struck = 0
        while !f.finished {
            steps += 1
            try #require(steps < score.steps.count + 5, "\(name) did not finish")
            let pos = f.position
            try #require(pos >= 0 && score.steps.indices.contains(pos), "\(name) position \(pos)")
            for midi in f.remaining.sorted() {
                if sounding[midi] != nil {
                    _ = f.onNoteOff(midi, at: t)
                    sounding.removeValue(forKey: midi)
                }
                let events = f.onNoteOn(midi, at: t)
                #expect(!events.contains { if case .wrong = $0 { true } else if case .apart = $0 { true } else if case .short = $0 { true } else { false } },
                        "\(name) step \(pos) midi \(midi) overlap \(overlapMs): \(events)")
                sounding[midi] = score.steps[pos].time + holdDuration(score, pos, midi)
                struck += 1
            }
            if f.holding {
                let gate = gateMs(score, pos, mpw)
                let window = max(gate / 2, gate - 180)
                let next = f.nextStudentStep()
                if overlapMs > 0, let next, gate - overlapMs + 1e-9 >= window {
                    t += gate - overlapMs
                    _ = f.tick(at: t)
                    for midi in score.expected(score.steps[next], .both).sorted() {
                        if sounding[midi] != nil {
                            _ = f.onNoteOff(midi, at: t)
                            sounding.removeValue(forKey: midi)
                        }
                        let events = f.onNoteOn(midi, at: t)
                        #expect(!events.contains { if case .wrong = $0 { true } else if case .short = $0 { true } else if case .spanShort = $0 { true } else { false } },
                                "\(name) legato step \(pos): \(events)")
                        let np = f.position
                        sounding[midi] = score.steps[np].time + holdDuration(score, np, midi)
                        struck += 1
                    }
                    t += overlapMs
                    _ = f.tick(at: t)
                } else {
                    t += gate
                    _ = f.tick(at: t)
                }
                let nowTime = f.finished ? score.endTime : (score.steps.indices.contains(f.position) ? score.steps[f.position].time : score.endTime)
                for (midi, end) in sounding where end <= nowTime + 1e-9 {
                    let events = f.onNoteOff(midi, at: t)
                    #expect(!events.contains { if case .short = $0 { true } else if case .spanShort = $0 { true } else { false } },
                            "\(name) release \(midi) at \(nowTime): \(events)")
                    sounding.removeValue(forKey: midi)
                }
            } else if !f.finished {
                Issue.record("\(name) step \(pos) did not hold or advance: remaining \(f.remaining)")
                break
            }
        }
        #expect(f.finished, "\(name) overlap \(overlapMs)")
        #expect(f.mistakes.isEmpty, "\(name) overlap \(overlapMs) mistakes \(f.mistakes)")
        #expect(struck == expected, "\(name) overlap \(overlapMs) struck \(struck) expected \(expected)")
    }

    private func gateMs(_ score: Score, _ pos: Int, _ mpw: Double) -> Double {
        let t0 = score.steps[pos].time
        if let next = score.steps.indices.first(where: { $0 > pos && !score.expected(score.steps[$0], .both).isEmpty }) {
            return max(1, max(0, score.steps[next].time - t0) * mpw)
        }
        let durs = score.steps[pos].notes.filter { $0.hand != .teacher && !$0.tieContinuation && !$0.grace }.map(\.duration)
        return max(1, (durs.max() ?? 0) * mpw)
    }

    private func holdDuration(_ score: Score, _ pos: Int, _ midi: Int) -> Double {
        score.steps[pos].notes.filter { $0.midi == midi && !$0.tieContinuation && !$0.grace }.map(\.duration).max() ?? 0.25
    }

    private func stallTogether(_ score: Score, name: String, lowestFirst: Bool) throws {
        let mpw = 2000.0
        let f = ElasticFollower(score, .both, msPerWhole: mpw, toleranceMs: 180)
        let expected = score.steps.reduce(0) { $0 + score.expected($1, .both).count }
        let student = score.steps.filter { !score.expected($0, .both).isEmpty }
        var t = 0.0
        var i = 0
        _ = f.advanceBy(0)
        while i < student.count {
            var spun = 0
            while !f.stalled && !f.finished {
                spun += 1
                try #require(spun < 20_000, "\(name) clock did not stall")
                _ = f.advanceBy(0.01)
                t += 0.01 * mpw
            }
            try #require(f.stalled, "\(name) finished before step \(student[i].index)")
            var keys = Array(score.expected(student[i], .both))
            keys.sort(by: lowestFirst ? (<) : (>))
            for midi in keys {
                let events = f.onNoteOn(midi, at: t)
                #expect(!events.contains(.wrong(step: student[i].index, midi: midi)), "\(name) wrong \(midi) at \(student[i].index)")
                if events.contains(where: { if case .apart = $0 { true } else { false } }) {
                    Issue.record("\(name) apart at step \(student[i].index) midi \(midi) lowestFirst \(lowestFirst)")
                }
                t += 10
            }
            t += 100
            for midi in keys { f.onNoteOff(midi) }
            i += 1
        }
        var spun = 0
        while !f.finished {
            spun += 1
            try #require(spun < 20_000, "\(name) did not finish")
            _ = f.advanceBy(0.01)
        }
        #expect(f.finished, "\(name) lowestFirst \(lowestFirst)")
        #expect(f.wrongs == 0, "\(name) lowestFirst \(lowestFirst) wrongs \(f.wrongs)")
        #expect(f.hits == expected, "\(name) lowestFirst \(lowestFirst) hits \(f.hits) expected \(expected)")
    }
}
