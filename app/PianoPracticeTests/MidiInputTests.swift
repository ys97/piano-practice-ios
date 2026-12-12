import CoreMIDI
import Foundation
import Testing
@testable import PianoPractice

/// MIDI 1.0 channel-voice UMP word, as CoreMIDI delivers a keyboard's bytes.
func ump(_ status: UInt8, _ d1: UInt8, _ d2: UInt8) -> UInt32 { 0x2000_0000 | UInt32(status) << 16 | UInt32(d1) << 8 | UInt32(d2) }

@MainActor
func makeState() -> AppState {
    let suite = "test-\(UUID().uuidString)"
    return AppState(defaults: UserDefaults(suiteName: suite)!, dataDir: tempDir(), loadSamples: false)
}

/// Waits for main-queue deliveries (the app hops from the CoreMIDI thread to the main queue).
@MainActor
func until(_ seconds: Double = 5, _ done: () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    while !done() && Date() < deadline { try? await Task.sleep(for: .milliseconds(20)) }
    return done()
}

@MainActor
@Suite(.serialized)
struct MidiInputTests {
    @Test func injectedNotesAndPedalReachTheInputHub() async {
        let state = makeState()
        var events: [InputEvent] = []
        let sub = state.input.subscribe { events.append($0) }
        defer { sub.cancel() }
        state.midi.inject(words: [ump(0x90, 60, 100), ump(0x90, 64, 80), ump(0xB0, 64, 127), ump(0x80, 60, 0)], time: 1_000)
        #expect(await until { events.count == 4 })
        #expect(events == [
            .noteOn(midi: 60, velocity: 100, timeNanos: 1_000, source: .midi),
            .noteOn(midi: 64, velocity: 80, timeNanos: 1_000, source: .midi),
            .pedal(down: true, timeNanos: 1_000),
            .noteOff(midi: 60, timeNanos: 1_000, source: .midi),
        ])
        // 60 was released with the pedal down, so it still sounds.
        #expect(state.input.sounding == [60, 64])
        #expect(state.input.pedal)
        state.midi.inject(words: [ump(0xB0, 64, 0)], time: 2_000)
        #expect(await until { state.input.sounding == [64] })
    }

    @Test func velocityZeroAndSysExFromAKeyboard() async {
        let state = makeState()
        var events: [InputEvent] = []
        let sub = state.input.subscribe { events.append($0) }
        defer { sub.cancel() }
        // A type-3 SysEx packet between two notes is skipped.
        state.midi.inject(words: [ump(0x90, 67, 90), 0x3001_7E00, ump(0x90, 67, 0)], time: 5)
        #expect(await until { events.count == 2 })
        #expect(events.last == .noteOff(midi: 67, timeNanos: 5, source: .midi))
    }

    @Test func appChannelEchoesOfOwnPlaybackAreDropped() async {
        let state = makeState()
        var events: [InputEvent] = []
        let sub = state.input.subscribe { events.append($0) }
        defer { sub.cancel() }
        let now = HostClock.now()
        // A note the app just sent on channel 2 comes back through Soft-Thru.
        LoopbackProbe.record(state.player, 72, now)
        state.midi.inject(words: [ump(0x91, 72, 80), ump(0x90, 72, 80)], time: now + 10_000_000)
        #expect(await until { events.count == 1 })
        try? await Task.sleep(for: .milliseconds(100))
        // The echo on channel 2 is dropped; the student's channel-1 note goes through.
        #expect(events == [.noteOn(midi: 72, velocity: 80, timeNanos: now + 10_000_000, source: .midi)])
    }

    @Test func screenKeysUseTheSameStream() {
        let state = makeState()
        var events: [InputEvent] = []
        let sub = state.input.subscribe { events.append($0) }
        defer { sub.cancel() }
        state.screenKeyDown(60)
        state.screenKeyUp(60)
        #expect(events.count == 2)
        if case let .noteOn(m, v, _, s) = events[0] { #expect(m == 60 && v == 90 && s == .screen) } else { Issue.record("note on") }
        #expect(state.input.sounding.isEmpty)
    }

    /// The controller starts on the simulator's CoreMIDI and reports no keyboard. A virtual source cannot stand in
    /// for one: iOS refuses to create it without the audio background mode (kMIDINotPermitted), and the simulator
    /// does not see the Mac's sources.
    @Test func controllerStartsWithoutDevices() {
        let state = makeState()
        state.midi.start()
        defer { state.midi.stop() }
        #expect(state.midi.state.supported)
        #expect(state.midi.state.connected == nil)
        #expect(state.midi.state.status == .noDevice)
        #expect(state.midi.sendTarget == nil)
        var client = MIDIClientRef()
        #expect(MIDIClientCreateWithBlock("test-keyboard" as CFString, &client, nil) == noErr)
        defer { MIDIClientDispose(client) }
        var source = MIDIEndpointRef()
        #expect(MIDISourceCreateWithProtocol(client, "Test Keyboard" as CFString, ._1_0, &source) == kMIDINotPermitted)
    }
}

/// Reaches `Player`'s loopback guard the way its own MIDI sends do.
enum LoopbackProbe {
    @MainActor static func record(_ player: Player, _ midi: Int, _ nanos: Int64) { player.recordSent(midi, nanos) }
}
