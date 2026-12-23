import Foundation

/// One recorded event, `timeMs` since the pass started. A cursor event moves the score cursor on replay.
enum RecEvent: Equatable, Sendable {
    case on(timeMs: Int64, midi: Int, velocity: Int, channel: Channel)
    case off(timeMs: Int64, midi: Int, channel: Channel)
    case cursor(timeMs: Int64, step: Int)

    var timeMs: Int64 {
        switch self {
        case let .on(t, _, _, _), let .off(t, _, _), let .cursor(t, _): t
        }
    }
}

private func stableSorted(_ events: [RecEvent]) -> [RecEvent] {
    events.enumerated().sorted { ($0.element.timeMs, $0.offset) < ($1.element.timeMs, $1.offset) }.map(\.element)
}

private struct NoteKey: Hashable {
    let midi: Int
    let channel: Channel
}

/// Records one pass with host-clock timestamps. Events before `startNanos`
/// (a count-in) are clamped to 0.
final class Recorder {
    private let startNanos: Int64
    private var events: [RecEvent] = []
    private var down: [NoteKey: Int64] = [:]
    private var order: [NoteKey] = []

    init(_ startNanos: Int64) { self.startNanos = startNanos }

    private func ms(_ nanos: Int64) -> Int64 { max(0, (nanos - startNanos) / 1_000_000) }

    func on(_ nanos: Int64, _ midi: Int, _ velocity: Int, _ channel: Channel = .student) {
        events.append(.on(timeMs: ms(nanos), midi: midi, velocity: velocity, channel: channel))
        let k = NoteKey(midi: midi, channel: channel)
        if down.updateValue(nanos, forKey: k) == nil { order.append(k) }
    }

    func off(_ nanos: Int64, _ midi: Int, _ channel: Channel = .student) {
        let k = NoteKey(midi: midi, channel: channel)
        if down.removeValue(forKey: k) != nil {
            order.removeAll { $0 == k }
            events.append(.off(timeMs: ms(nanos), midi: midi, channel: channel))
        }
    }

    func cursor(_ nanos: Int64, _ step: Int) {
        events.append(.cursor(timeMs: ms(nanos), step: step))
    }

    /// Cuts the app's notes at `nanos`: drops later app events, ends notes sounding at the cut.
    func cutAppNotes(_ nanos: Int64) {
        let t = ms(nanos)
        var started: [NoteKey] = []
        var ended = Set<NoteKey>()
        for e in events {
            switch e {
            case let .on(time, midi, _, channel) where channel != .student && time <= t:
                started.append(NoteKey(midi: midi, channel: channel))
            case let .off(time, midi, channel) where channel != .student && time < t:
                ended.insert(NoteKey(midi: midi, channel: channel))
            default: break
            }
        }
        events.removeAll { e in
            switch e {
            case let .on(time, _, _, channel): return channel != .student && time > t
            case let .off(time, _, channel): return channel != .student && time >= t
            case .cursor: return false
            }
        }
        var seen = Set<NoteKey>()
        for k in started where !ended.contains(k) && seen.insert(k).inserted {
            events.append(.off(timeMs: t, midi: k.midi, channel: k.channel))
            down.removeValue(forKey: k)
        }
        for k in Array(down.keys) where k.channel != .student {
            down.removeValue(forKey: k)
        }
        order.removeAll { $0.channel != .student }
    }

    /// Closes notes still held at `nanos` and returns the events in time order.
    func finish(_ nanos: Int64) -> [RecEvent] {
        for k in order { off(nanos, k.midi, k.channel) }
        return stableSorted(events)
    }
}

/// Replays `events`: those due up to `elapsedMs` that were not handed out before.
final class Replay {
    private let sorted: [RecEvent]
    private var next = 0
    let durationMs: Int64

    init(_ events: [RecEvent]) {
        sorted = stableSorted(events)
        durationMs = sorted.last?.timeMs ?? 0
    }

    var done: Bool { next >= sorted.count }

    func due(_ elapsedMs: Int64) -> [RecEvent] {
        let from = next
        while next < sorted.count, sorted[next].timeMs <= elapsedMs { next += 1 }
        return Array(sorted[from..<next])
    }
}

/// Writes a Standard MIDI File (format 0, 480 ticks per quarter at 120 bpm, so one tick is
/// 500/480 ms). Each `Channel` goes to its own MIDI channel: student 1, other hand 2, teacher 3.
enum SmfWriter {
    private static let ppq = 480
    private static let usPerQuarter = 500_000

    static func write(_ events: [RecEvent]) -> Data {
        var track: [UInt8] = [0, 0xFF, 0x51, 3, UInt8(usPerQuarter >> 16 & 0xFF), UInt8(usPerQuarter >> 8 & 0xFF), UInt8(usPerQuarter & 0xFF)]
        var lastTick: Int64 = 0
        for e in stableSorted(events) {
            let status: Int, midi: Int, vel: Int
            switch e {
            case let .on(_, m, v, c): (status, midi, vel) = (0x90 | c.rawValue, m, v)
            case let .off(_, m, c): (status, midi, vel) = (0x80 | c.rawValue, m, 0)
            case .cursor: continue
            }
            let tick = ticks(e.timeMs)
            track += varLen(tick - lastTick)
            lastTick = tick
            track += [UInt8(status), UInt8(midi & 0x7F), UInt8(min(127, max(0, vel)))]
        }
        track += [0, 0xFF, 0x2F, 0]
        var out = Array("MThd".utf8) + int32(6) + [0, 0, 0, 1, UInt8(ppq >> 8), UInt8(ppq & 0xFF)]
        out += Array("MTrk".utf8) + int32(track.count) + track
        return Data(out)
    }

    static func ticks(_ ms: Int64) -> Int64 { Int64((Double(ms) * 1000 * Double(ppq) / Double(usPerQuarter)).rounded()) }

    private static func int32(_ v: Int) -> [UInt8] { [UInt8(v >> 24 & 0xFF), UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)] }

    static func varLen(_ value: Int64) -> [UInt8] {
        var v = value
        var bytes = [UInt8(v & 0x7F)]
        v >>= 7
        while v > 0 {
            bytes.insert(UInt8((v & 0x7F) | 0x80), at: 0)
            v >>= 7
        }
        return bytes
    }
}
