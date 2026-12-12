/// Who a note the app plays belongs to; each has its own volume.
enum Channel: Int, CaseIterable, Sendable { case student, otherHand, teacher }

/// Volume 0–1 per channel; 0 is muted.
struct Mix: Equatable, Sendable {
    var student: Float = 1
    var otherHand: Float = 0.8
    var teacher: Float = 0.7

    func volume(_ c: Channel) -> Float {
        switch c {
        case .student: student
        case .otherHand: otherHand
        case .teacher: teacher
        }
    }

    func velocity(_ c: Channel, base: Int = 80) -> Int? {
        let v = volume(c)
        return v <= 0 ? nil : min(127, max(1, Int(Float(base) * v)))
    }
}

/// A note the app plays, `time` and `duration` in whole notes; `time` is relative to the region start.
struct PlayNote: Equatable, Sendable {
    let time: Double
    let midi: Int
    let duration: Double
    let channel: Channel
    let step: Int
}

func channelOf(_ hand: Hand, _ hands: HandSelection) -> Channel {
    if hand == .teacher { return .teacher }
    return hands.includes(hand) ? .student : .otherHand
}

/// How long a grace note sounds, in whole notes.
let graceLength = 1.0 / 32

let autoChannels: Set<Channel> = [.otherHand, .teacher]

/// Everything in `region` as timed notes. `channels` filters what is returned: a demo wants
/// all three, score following only the parts the student does not play.
func playNotes(_ score: Score, _ hands: HandSelection, _ region: Measures?, _ channels: Set<Channel>) -> [PlayNote] {
    let start = score.span(region).start
    return score.stepsIn(region).flatMap { s in
        s.notes.filter { !$0.tieContinuation }.compactMap { n -> PlayNote? in
            let c = channelOf(n.hand, hands)
            guard channels.contains(c) else { return nil }
            // A grace note sounds just before its main note.
            if n.grace { return PlayNote(time: max(0, s.time - start - graceLength), midi: n.midi, duration: graceLength, channel: c, step: s.index) }
            return PlayNote(time: s.time - start, midi: n.midi, duration: n.duration, channel: c, step: s.index)
        }
    }
}

/// Hands out notes in time order for look-ahead scheduling: each call returns the notes due
/// up to `until` (whole notes since the region start) that were not handed out before.
final class NoteQueue {
    private let sorted: [PlayNote]
    private var next = 0

    init(_ notes: [PlayNote]) {
        // Stable, like Kotlin's sortedBy.
        sorted = notes.enumerated().sorted { ($0.element.time, $0.offset) < ($1.element.time, $1.offset) }.map(\.element)
    }

    var done: Bool { next >= sorted.count }

    func due(_ until: Double) -> [PlayNote] {
        let from = next
        while next < sorted.count, sorted[next].time <= until + 1e-9 { next += 1 }
        return Array(sorted[from..<next])
    }
}

/// A note the app plays `delayMs` after the student completed a step in wait mode.
struct TimedNote: Equatable, Sendable {
    let delayMs: Double
    let midi: Int
    let durationMs: Double
    let channel: Channel
}

/// 等待模式 accompaniment: when the student completes step `from` and the cursor moves to
/// `to`, the other hand's and the teacher's notes of `from` sound at once, and those of any
/// steps the cursor skipped (no notes for the student) follow at the current tempo.
/// `to` is nil at the end of the piece or when a loop wraps; the skipped steps then run to
/// the end of `region`.
func waitAccompaniment(_ score: Score, _ hands: HandSelection, _ region: Measures?, from: Int, to: Int?, msPerWhole: Double) -> [TimedNote] {
    let start = score.steps[from]
    let end = if let to, to > from { score.steps[to].time } else { score.span(region).end }
    var out: [TimedNote] = []
    for s in score.steps[from...] {
        guard s.index == from || s.time < end else { break }
        for n in s.notes where !n.tieContinuation && !n.grace {
            let c = channelOf(n.hand, hands)
            if c == .student { continue }
            out.append(TimedNote(delayMs: (s.time - start.time) * msPerWhole, midi: n.midi, durationMs: n.duration * msPerWhole, channel: c))
        }
    }
    return out
}
