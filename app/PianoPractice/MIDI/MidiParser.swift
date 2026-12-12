enum MidiMessage: Equatable, Sendable {
    case noteOn(channel: Int, note: Int, velocity: Int)
    case noteOff(channel: Int, note: Int)
    case controlChange(channel: Int, controller: Int, value: Int)
}

let ccSustain = 64

/// Turns a MIDI byte stream into messages. Handles running status, real-time bytes
/// interleaved anywhere, and skips SysEx. Note-on with velocity 0 is a note-off.
struct MidiParser {
    private var status = 0
    private var data = [0, 0]
    private var count = 0
    private var inSysex = false

    mutating func feed(_ bytes: some Sequence<UInt8>, _ out: (MidiMessage) -> Void) {
        for byte in bytes {
            let b = Int(byte)
            if b >= 0xF8 { continue } // real-time: clock, active sensing...
            if b == 0xF0 { inSysex = true; status = 0; continue }
            if b == 0xF7 { inSysex = false; continue }
            if b >= 0x80 {
                inSysex = false
                // System common messages cancel running status.
                status = b < 0xF0 ? b : 0
                count = 0
                continue
            }
            if inSysex || status == 0 { continue }
            data[count] = b
            count += 1
            if count == dataLength(status) {
                count = 0
                if let m = decode(status, data) { out(m) }
            }
        }
    }

    /// Convenience for tests: every message in `bytes`.
    mutating func parse(_ bytes: [UInt8]) -> [MidiMessage] {
        var out: [MidiMessage] = []
        feed(bytes) { out.append($0) }
        return out
    }

    private func dataLength(_ status: Int) -> Int {
        switch status & 0xF0 {
        case 0xC0, 0xD0: 1
        default: 2
        }
    }

    private func decode(_ status: Int, _ d: [Int]) -> MidiMessage? {
        let ch = status & 0x0F
        switch status & 0xF0 {
        case 0x90: return d[1] == 0 ? .noteOff(channel: ch, note: d[0]) : .noteOn(channel: ch, note: d[0], velocity: d[1])
        case 0x80: return .noteOff(channel: ch, note: d[0])
        case 0xB0: return .controlChange(channel: ch, controller: d[0], value: d[1])
        default: return nil
        }
    }
}

/// Which keys sound, given key presses and the sustain pedal (CC64 ≥ 64 is down).
struct HeldNotes {
    private var down = Set<Int>()
    private var sustained = Set<Int>()
    private(set) var pedal = false

    var sounding: Set<Int> { down.union(sustained) }
    var keysDown: Set<Int> { down }

    mutating func noteOn(_ note: Int) {
        down.insert(note)
        sustained.remove(note)
    }

    mutating func noteOff(_ note: Int) {
        if down.remove(note) != nil, pedal { sustained.insert(note) }
    }

    mutating func sustain(_ value: Int) {
        pedal = value >= 64
        if !pedal { sustained.removeAll() }
    }

    mutating func clear() {
        down.removeAll()
        sustained.removeAll()
        pedal = false
    }
}
