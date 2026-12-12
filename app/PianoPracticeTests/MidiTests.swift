import Testing
@testable import PianoPractice

struct MidiParserTests {
    private func parse(_ bytes: Int...) -> [MidiMessage] {
        var p = MidiParser()
        return p.parse(bytes.map { UInt8($0) })
    }

    @Test func noteOnAndOff() {
        #expect(parse(0x90, 60, 100, 0x80, 60, 64) == [.noteOn(channel: 0, note: 60, velocity: 100), .noteOff(channel: 0, note: 60)])
    }

    @Test func velocityZeroIsNoteOff() {
        #expect(parse(0x92, 64, 0) == [.noteOff(channel: 2, note: 64)])
    }

    @Test func runningStatus() {
        #expect(parse(0x90, 60, 90, 64, 90, 60, 0) == [
            .noteOn(channel: 0, note: 60, velocity: 90), .noteOn(channel: 0, note: 64, velocity: 90), .noteOff(channel: 0, note: 60),
        ])
    }

    @Test func realTimeBytesInsideAMessageAreSkipped() {
        #expect(parse(0x90, 0xF8, 60, 0xFE, 90) == [.noteOn(channel: 0, note: 60, velocity: 90)])
    }

    @Test func sysexIsSkipped() {
        #expect(parse(0xF0, 0x41, 0x10, 0x42, 0xF7, 0x90, 62, 70) == [.noteOn(channel: 0, note: 62, velocity: 70)])
    }

    @Test func sustainPedalAndProgramChange() {
        #expect(parse(0xB0, 64, 127, 0xC0, 5, 0x90, 60, 1) == [.controlChange(channel: 0, controller: 64, value: 127), .noteOn(channel: 0, note: 60, velocity: 1)])
    }

    @Test func messagesSplitAcrossBuffers() {
        var out: [MidiMessage] = []
        var p = MidiParser()
        p.feed([0x90, 60]) { out.append($0) }
        p.feed([100]) { out.append($0) }
        #expect(out == [.noteOn(channel: 0, note: 60, velocity: 100)])
    }

    @Test func sustainKeepsReleasedKeysSounding() {
        var h = HeldNotes()
        h.noteOn(60)
        h.sustain(127)
        h.noteOff(60)
        h.noteOn(64)
        #expect(h.sounding == [60, 64])
        #expect(h.keysDown == [64])
        h.sustain(0)
        #expect(h.sounding == [64])
        h.noteOff(64)
        #expect(h.sounding.isEmpty)
    }

    @Test func parsesMultipleMidiChannelsIncludingAppChannel() {
        #expect(Player.appMidiChannel == 1)
        #expect(parse(0x90, 60, 100, 0x91, 60, 80, 0x81, 60, 0, 0x91, 64, 0, 0xB1, 64, 127, 0x9F, 72, 90, 0x80, 60, 0) == [
            .noteOn(channel: 0, note: 60, velocity: 100),
            .noteOn(channel: 1, note: 60, velocity: 80),
            .noteOff(channel: 1, note: 60),
            .noteOff(channel: 1, note: 64),
            .controlChange(channel: 1, controller: ccSustain, value: 127),
            .noteOn(channel: 15, note: 72, velocity: 90),
            .noteOff(channel: 0, note: 60),
        ])
    }

    @Test func loopbackGuardMatchesOnlyAppChannelWithinWindow() {
        let guardian = LoopbackGuard()
        let t0: Int64 = 1_000_000_000
        let win = LoopbackGuard.defaultWindowNanos
        let ch = Player.appMidiChannel

        #expect(!guardian.isLoopbackEcho(channel: ch, midi: 60, timeNanos: 0))
        #expect(!guardian.isLoopbackEcho(channel: ch, midi: 60, timeNanos: 50_000_000))
        guardian.record(60, t0)
        #expect(guardian.isLoopbackEcho(channel: ch, midi: 60, timeNanos: t0))
        #expect(guardian.isLoopbackEcho(channel: ch, midi: 60, timeNanos: t0 + win))
        #expect(guardian.isLoopbackEcho(channel: ch, midi: 60, timeNanos: t0 - win))
        #expect(!guardian.isLoopbackEcho(channel: ch, midi: 60, timeNanos: t0 + win + 1))
        #expect(!guardian.isLoopbackEcho(channel: ch, midi: 60, timeNanos: t0 - win - 1))
        #expect(!guardian.isLoopbackEcho(channel: 0, midi: 60, timeNanos: t0))
        #expect(!guardian.isLoopbackEcho(channel: 2, midi: 60, timeNanos: t0))
        #expect(!guardian.isLoopbackEcho(channel: ch, midi: 61, timeNanos: t0))
        #expect(guardian.isLoopbackEcho(channel: ch, midi: 60, timeNanos: t0 + 5_000, windowNanos: 10_000))
        #expect(!guardian.isLoopbackEcho(channel: ch, midi: 60, timeNanos: t0 + 10_001, windowNanos: 10_000))
        guardian.record(-1, t0)
        guardian.record(128, t0)
        #expect(!guardian.isLoopbackEcho(channel: ch, midi: -1, timeNanos: t0))
        #expect(!guardian.isLoopbackEcho(channel: ch, midi: 128, timeNanos: t0))
        let t1 = t0 + 500_000_000
        guardian.record(60, t1)
        #expect(!guardian.isLoopbackEcho(channel: ch, midi: 60, timeNanos: t0))
        #expect(guardian.isLoopbackEcho(channel: ch, midi: 60, timeNanos: t1 + 10_000_000))
    }
}

struct OnsetsTests {
    let d2 = 38, e2 = 40, f2 = 41, g2 = 43

    private func on(_ midi: Int, _ ms: Int64) -> InputEvent { .noteOn(midi: midi, velocity: 80, timeNanos: ms * 1_000_000, source: .midi) }
    private func off(_ midi: Int, _ ms: Int64) -> InputEvent { .noteOff(midi: midi, timeNanos: ms * 1_000_000, source: .midi) }
    private func pedal(_ down: Bool, _ ms: Int64) -> InputEvent { .pedal(down: down, timeNanos: ms * 1_000_000) }
    private func play(_ events: [InputEvent]) -> Onsets { events.reduce(Onsets()) { $0.on($1) } }

    /// D2 E2 F2 G2, 400 ms apart, each released `overlap` ms after the next key goes down.
    private func legato(_ overlap: Int64) -> [InputEvent] {
        [d2, e2, f2, g2].enumerated().flatMap { i, k -> [InputEvent] in
            let t = Int64(i) * 400
            return [on(k, t), off(k, t + 400 + overlap)]
        }.sorted { $0.timeNanos < $1.timeNanos }
    }

    @Test(arguments: [30, 60, 100, 150] as [Int64])
    func legatoOverlapsStaySingleNotes(overlap: Int64) {
        #expect(play(legato(overlap)).groups == [[d2], [e2], [f2], [g2]])
    }

    @Test func fastLegatoStaysSingleNotes() {
        let o = play([on(d2, 0), on(e2, 125), off(d2, 225), on(f2, 250), off(e2, 350), on(g2, 375)])
        #expect(o.groups == [[d2], [e2], [f2], [g2]])
        #expect(o.latest == [g2])
    }

    @Test func blockChordIsOneGroup() {
        #expect(play([on(60, 0), on(64, 8), on(67, 15), off(60, 600), off(64, 600), off(67, 600)]).groups == [[60, 64, 67]])
    }

    @Test func restingFingersStaySeparate() {
        #expect(play([on(d2, 0), on(e2, 500), on(f2, 1000), on(g2, 1500)]).groups == [[d2], [e2], [f2], [g2]])
    }

    @Test func sustainPedalDoesNotMergeNotes() {
        let o = play([pedal(true, 0), on(d2, 10), off(d2, 300), on(e2, 400), off(e2, 700), on(f2, 800), off(f2, 1100), on(g2, 1200)])
        #expect(o.groups == [[d2], [e2], [f2], [g2]])
    }

    @Test func chordOverHeldNoteDoesNotRepeatIt() {
        #expect(play([on(d2, 0), on(60, 500), on(64, 510), on(67, 520)]).groups == [[d2], [60, 64, 67]])
    }

    @Test func windowIsMeasuredFromTheFirstKey() {
        #expect(play([on(60, 0), on(62, 30), on(64, 60), on(65, 90)]).groups == [[60, 62], [64, 65]])
    }

    @Test func keepsTheLastFour() {
        #expect(play((0..<6).map { on(60 + $0, Int64($0) * 300) }).groups == [[62], [63], [64], [65]])
    }
}
