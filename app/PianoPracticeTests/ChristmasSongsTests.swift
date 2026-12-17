import Foundation
import Testing
@testable import PianoPractice

/// Pins both hands of the two carols (tools/gen_scores.py in the Android repo) note by note:
/// "midi:quarters", "|" between measures.
struct ChristmasSongsTests {
    @Test func jingleBells() throws {
        try check(
            "jingle-bells.musicxml", "铃儿响叮当", TimeSignature(beats: 4, beatType: 4),
            right: "64:1 64:1 64:2 | 64:1 64:1 64:2 | 64:1 67:1 60:1.5 62:0.5 | 64:4 | "
                + "65:1 65:1 65:1.5 65:0.5 | 65:1 64:1 64:1 64:0.5 64:0.5 | 64:1 62:1 62:1 64:1 | 62:2 67:2 | "
                + "64:1 64:1 64:2 | 64:1 64:1 64:2 | 64:1 67:1 60:1.5 62:0.5 | 64:4 | "
                + "65:1 65:1 65:1.5 65:0.5 | 65:1 64:1 64:1 64:0.5 64:0.5 | 67:1 67:1 65:1 62:1 | 60:4",
            left: "48:2 55:2 | 48:2 55:2 | 48:2 55:2 | 48:4 | 53:4 | 48:4 | 50:4 | 55:4 | "
                + "48:2 55:2 | 48:2 55:2 | 48:2 55:2 | 48:4 | 53:4 | 48:4 | 55:4 | 48:4 55:4"
        )
    }

    @Test func weWishYouAMerryChristmas() throws {
        try check(
            "we-wish-you-a-merry-christmas.musicxml", "祝你圣诞快乐", TimeSignature(beats: 3, beatType: 4),
            right: "62:1 | 67:1 67:0.5 69:0.5 67:0.5 66:0.5 | 64:1 64:1 64:1 | 69:1 69:0.5 71:0.5 69:0.5 67:0.5 | 66:1 62:1 62:1 | "
                + "71:1 71:0.5 72:0.5 71:0.5 69:0.5 | 67:1 64:1 62:0.5 62:0.5 | 64:1 69:1 66:1 | 67:2 62:1 | "
                + "67:1 67:1 67:1 | 66:2 66:1 | 67:1 66:1 64:1 | 62:2 69:1 | "
                + "71:1 69:1 67:1 | 74:1 62:1 62:0.5 62:0.5 | 64:1 69:1 66:1 | 67:2",
            left: " | 43:3 | 48:3 | 45:3 | 50:3 | 47:3 | 52:3 | 48:2 50:1 | 43:3 | "
                + "43:3 | 50:3 | 45:3 | 50:3 | 43:3 | 47:3 | 48:2 50:1 | 43:2 50:2"
        )
    }

    @Test func santaClausIsCominToTown() throws {
        try check(
            "santa-claus-is-comin-to-town.musicxml", "圣诞老人进城", TimeSignature(beats: 4, beatType: 4),
            right: "67:1 | 64:0.5 65:0.5 67:1 67:1.5 67:0.5 | 69:0.5 71:0.5 72:1 72:2 | 64:0.5 65:0.5 67:1 67:1 67:1 | "
                + "69:0.5 67:0.5 65:1 65:2 | 64:1 67:1 60:1 64:1 | 62:1 65:2 59:1 | 60:4 | 60:3 67:0.5 | "
                + "64:0.5 65:0.5 67:1 67:1.5 67:0.5 | 69:0.5 71:0.5 72:1 72:2 | 64:0.5 65:0.5 67:1 67:1 67:1 | "
                + "69:0.5 67:0.5 65:1 65:2 | 64:1 67:1 60:1 64:1 | 62:1 65:2 59:1 | 60:4 | 60:3",
            left: " | 48:4 | 53:4 | 48:4 | 53:4 | 48:2 45:2 | 50:2 43:2 | 48:4 | 48:3 | "
                + "48:4 | 53:4 | 48:4 | 53:4 | 48:2 45:2 | 50:2 43:2 | 48:4 | 48:3 55:3"
        )
    }

    @Test func rudolphTheRedNosedReindeer() throws {
        try check(
            "rudolph-the-red-nosed-reindeer.musicxml", "红鼻子驯鹿鲁道夫", TimeSignature(beats: 4, beatType: 4),
            right: "67:0.5 69:1 67:0.5 64:1 72:1 | 69:1 67:3 | 67:0.5 69:0.5 67:0.5 69:0.5 67:1 72:1 | 71:4 | "
                + "65:0.5 67:1 65:0.5 62:1 71:1 | 69:1 67:3 | 67:0.5 69:0.5 67:0.5 69:0.5 67:1 69:1 | 64:4 | "
                + "69:1 69:1 72:1 69:1 | 67:1 64:0.5 67:0.5 67:2 | 65:1 69:1 67:1 65:1 | 64:4 | "
                + "62:1 64:1 67:1 69:1 | 71:1 71:1 71:2 | 72:1 72:1 71:1 69:1 | 67:1 65:0.5 62:0.5 62:2 | "
                + "67:0.5 69:1 67:0.5 64:1 72:1 | 69:1 67:3 | 67:0.5 69:0.5 67:0.5 69:0.5 67:1 72:1 | 71:4 | "
                + "65:0.5 67:1 65:0.5 62:1 71:1 | 69:1 67:3 | 67:0.5 69:0.5 67:0.5 69:0.5 67:1 74:1 | 72:4",
            left: "48:2 55:2 | 48:4 | 43:2 50:2 | 43:4 | 43:2 50:2 | 43:4 | 48:2 55:2 | 48:4 | "
                + "53:4 | 48:4 | 50:2 43:2 | 48:4 | 43:2 50:2 | 43:4 | 50:4 | 43:4 | "
                + "48:2 55:2 | 48:4 | 43:2 50:2 | 43:4 | 43:2 50:2 | 43:4 | 43:2 50:2 | 48:4 55:4"
        )
    }

    private func check(_ file: String, _ title: String, _ time: TimeSignature, right: String, left: String) throws {
        let index = try JSONSerialization.jsonObject(with: AppState.bundled("scores/index.json")!) as! [[String: Any]]
        #expect(index.filter { $0["file"] as? String == file }.map { $0["zh"] as? String } == [title])

        let xml = try MusicXml.decode(AppState.bundled("scores/\(file)")!)
        let score = try ScoreJSON.parse(CourseScoresTests.extractJson(xml)).score
        #expect(score.signatures.first == time)
        for (hand, want) in [(Hand.right, right), (.left, left)] {
            let measures = want.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
            #expect(score.measureCount == measures.count)
            let got = measures.indices.map { m in
                score.steps.filter { $0.measure == m }.flatMap(\.notes).filter { $0.hand == hand }
                    .map { "\($0.midi):\(($0.duration * 4).formatted(.number.grouping(.never).locale(Locale(identifier: "en_US_POSIX"))))" }
                    .joined(separator: " ")
            }
            #expect(got == measures, "\(file) \(hand)")
        }
    }
}
