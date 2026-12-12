import CoreMIDI
import Foundation
import Synchronization

/// The last time `Player` sent each MIDI pitch on `channel`, to recognise Soft-Thru echoes of
/// the app's own playback without rejecting the student's notes.
final class LoopbackGuard: Sendable {
    static let defaultWindowNanos: Int64 = 100_000_000
    private let channel: Int
    private let lastSent = Mutex([Int64](repeating: .min, count: 128))

    init(channel: Int = Player.appMidiChannel) { self.channel = channel }

    func record(_ midi: Int, _ timeNanos: Int64 = HostClock.now()) {
        guard (0...127).contains(midi) else { return }
        lastSent.withLock { $0[midi] = timeNanos }
    }

    func isLoopbackEcho(channel: Int, midi: Int, timeNanos: Int64, windowNanos: Int64 = defaultWindowNanos) -> Bool {
        guard channel == self.channel, (0...127).contains(midi) else { return false }
        let sent = lastSent.withLock { $0[midi] }
        return sent != .min && abs(timeNanos - sent) <= windowNanos
    }
}

/// Plays the app's own notes (demo, the other hand, the teacher part, replays, reference tones) at
/// absolute host-clock instants: on the keyboard when it has MIDI in, otherwise on the synth.
/// MIDI playback goes out on `appMidiChannel` (MIDI channel 2) so accompaniment note-offs never cut
/// off the student's notes on channel 1. MIDI sends are timed on a serial queue; the synth places
/// notes on exact frames itself.
@MainActor
final class Player {
    /// 0-based channel 1 = MIDI channel 2 (status bytes 0x91 / 0x81).
    nonisolated static let appMidiChannel = 1
    private static let tag = 1

    private let audio: AudioEngine
    nonisolated private let midi: MidiController
    private let queue = DispatchQueue(label: "player", qos: .userInteractive)
    nonisolated private let generation = Mutex(0)
    nonisolated private let sounding = Mutex(Set<Int>())
    nonisolated private let loopback = LoopbackGuard(channel: Player.appMidiChannel)

    init(audio: AudioEngine, midi: MidiController) {
        self.audio = audio
        self.midi = midi
    }

    func on(_ note: Int, _ velocity: Int, _ nanos: Int64) {
        if let target = midi.sendTarget {
            at(nanos) { [self] in sendNoteOn(target, note, velocity) }
        } else {
            audio.noteOnAt(note, velocity, nanos, tag: Self.tag)
        }
    }

    func off(_ note: Int, _ nanos: Int64) {
        if let target = midi.sendTarget {
            at(nanos) { [self] in sendNoteOff(target, note) }
        } else {
            audio.noteOffAt(note, nanos, tag: Self.tag)
        }
    }

    func note(_ note: Int, _ velocity: Int, on: Int64, off: Int64) {
        self.on(note, velocity, on)
        self.off(note, max(off, on + 1))
    }

    /// Reference notes: on the keyboard when it has MIDI in, else the app synth. With `stepMs` > 0 they play one after another.
    func sendReference(_ midis: [Int], durationMs: Double = 900, stepMs: Double = 0) {
        guard midi.sendTarget != nil else {
            audio.play(midis, durationMs: durationMs, stepMs: stepMs)
            return
        }
        let now = HostClock.now()
        for (i, m) in midis.enumerated() {
            let onAt = now + Int64(Double(i) * stepMs * 1e6)
            note(m, 80, on: onAt, off: onAt + Int64(max(1, durationMs) * 1e6))
        }
    }

    /// True when an incoming MIDI note looks like a Soft-Thru echo of a note we just sent.
    nonisolated func isLoopbackEcho(channel: Int, midi: Int, timeNanos: Int64) -> Bool {
        loopback.isLoopbackEcho(channel: channel, midi: midi, timeNanos: timeNanos)
    }

    /// Remembers a note sent on the app's channel so its Soft-Thru echo can be recognised.
    nonisolated func recordSent(_ midi: Int, _ nanos: Int64 = HostClock.now()) { loopback.record(midi, nanos) }

    /// Drops everything scheduled and silences what is sounding.
    func stopAll() {
        generation.withLock { $0 += 1 }
        if let target = midi.sendTarget {
            queue.async { [self] in
                for n in sounding.withLock({ s in defer { s.removeAll() }; return s }) { sendNoteOff(target, n) }
            }
        }
        audio.cancel(Self.tag)
    }

    nonisolated private func sendNoteOn(_ target: (MIDIPortRef, MIDIEndpointRef), _ note: Int, _ velocity: Int) {
        recordSent(note)
        sounding.withLock { _ = $0.insert(note) }
        midi.send([UInt8(0x90 | Self.appMidiChannel), UInt8(note & 0x7F), UInt8(min(127, max(1, velocity)))], port: target.0, to: target.1)
    }

    nonisolated private func sendNoteOff(_ target: (MIDIPortRef, MIDIEndpointRef), _ note: Int) {
        recordSent(note)
        sounding.withLock { _ = $0.remove(note) }
        midi.send([UInt8(0x80 | Self.appMidiChannel), UInt8(note & 0x7F), 0], port: target.0, to: target.1)
    }

    private func at(_ nanos: Int64, _ block: @escaping @Sendable () -> Void) {
        let gen = generation.withLock { $0 }
        let delay = max(0, Double(nanos - HostClock.now()) / 1e9)
        queue.asyncAfter(deadline: .now() + delay) { [self] in
            if generation.withLock({ $0 }) == gen { block() }
        }
    }
}
