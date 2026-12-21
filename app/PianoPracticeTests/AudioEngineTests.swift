import AVFoundation
import Foundation
import Testing
@testable import PianoPractice

/// Stands in for AVAudioSession and AVAudioEngine: the tests set the hardware rate, stop the "engine" the way the
/// system would, and pull blocks through the render callback as the hardware would.
@MainActor
final class FakeAudioOutput: AudioOutput {
    var onConfigurationChange: (() -> Void)?
    var hardwareRate: Double = 48_000
    var hardwareChannels = 2
    var routeID = "Speaker"
    /// The engine's clock (`AudioEngine.now`), moved by hand.
    var time: TimeInterval = 1_000
    var latency: TimeInterval = 0.005
    var isBuiltInRoute = true
    var failActivate = false
    var failStart = false
    private(set) var isRunning = false
    private(set) var activations = 0
    private(set) var activationAttempts = 0
    private(set) var builds = 0
    private(set) var starts = 0
    private(set) var format: AVAudioFormat?
    private(set) var muted = false
    private var block: AVAudioSourceNodeRenderBlock?
    /// Host time of the next block's first frame, before latency.
    var hostNanos: Int64 = 10_000_000_000

    func activateSession() throws {
        activationAttempts += 1
        if failActivate { throw CocoaError(.featureUnsupported) }
        activations += 1
    }

    func build(format: AVAudioFormat, muted: Bool, render: @escaping AVAudioSourceNodeRenderBlock) throws {
        isRunning = false
        // As SystemAudioOutput: no graph while the output reports no format.
        if hardwareRate <= 0 || hardwareChannels <= 0 { throw AudioOutputError.noOutputFormat(rate: hardwareRate, channels: hardwareChannels) }
        builds += 1
        self.format = format
        self.muted = muted
        block = render
    }

    func start() throws {
        if failStart || block == nil { throw CocoaError(.featureUnsupported) }
        isRunning = true
        starts += 1
    }

    func pause() { isRunning = false }
    func stop() { isRunning = false }

    /// The system stopping the engine behind the app's back (a configuration change, an interruption).
    func systemStop() { isRunning = false }

    var rate: Double { format?.sampleRate ?? 48_000 }

    /// Renders one block of `frames` into `out` without allocating, as the audio hardware's thread would.
    func renderBlock(_ out: UnsafeMutablePointer<Float>, frames: Int) {
        guard let block else { return }
        var silence = ObjCBool(false)
        var ts = AudioTimeStamp()
        ts.mHostTime = HostClock.host(fromNanos: hostNanos)
        ts.mFlags = .hostTimeValid // not an array literal: that would allocate inside the measured render
        var abl = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(frames * 4), mData: out))
        _ = block(&silence, &ts, AVAudioFrameCount(frames), &abl)
        hostNanos += Int64(Double(frames) * 1e9 / rate)
    }

    /// Renders `blocks` blocks while the engine runs (none when it does not) and returns the samples.
    @discardableResult
    func render(blocks: Int = 1, frames: Int = 480) -> [Float] {
        guard isRunning else { return [] }
        var all: [Float] = []
        let buf = UnsafeMutablePointer<Float>.allocate(capacity: frames)
        defer { buf.deallocate() }
        for _ in 0..<blocks {
            renderBlock(buf, frames: frames)
            all.append(contentsOf: UnsafeBufferPointer(start: buf, count: frames))
        }
        return all
    }

    /// Renders `seconds` of audio.
    @discardableResult
    func render(seconds: Double) -> [Float] {
        render(blocks: Int((seconds * rate / 480).rounded(.up)))
    }
}

func peak(_ x: [Float]) -> Float { x.map(abs).max() ?? 0 }

@MainActor
func fakeEngine(_ out: FakeAudioOutput = FakeAudioOutput()) -> AudioEngine {
    let audio = AudioEngine(output: out, timers: false)
    audio.now = { [unowned out] in out.time }
    return audio
}

@MainActor
func startedEngine(rate: Double = 48_000) -> (AudioEngine, FakeAudioOutput) {
    let out = FakeAudioOutput()
    out.hardwareRate = rate
    let audio = fakeEngine(out)
    audio.start()
    return (audio, out)
}

@MainActor
@Suite(.serialized)
struct AudioEngineRecoveryTests {
    @Test func startsAtTheHardwareRateAndPlays() {
        let (audio, out) = startedEngine(rate: 48_000)
        #expect(out.activations == 1 && out.builds == 1 && out.isRunning)
        #expect(out.format?.sampleRate == 48_000 && out.format?.channelCount == 1)
        #expect(audio.sampleRate == 48_000)
        #expect(peak(out.render(blocks: 5)) == 0)
        audio.noteOn(60, velocity: 100)
        #expect(peak(out.render(blocks: 10)) > 0.02)
        let s = audio.status()
        #expect(s.active && s.running && s.rate == 48_000 && s.framesRendered > 0)
    }

    @Test func configurationChangeRebuildsAtTheNewRateAndKeepsPlaying() {
        let (audio, out) = startedEngine(rate: 48_000)
        audio.startMetronome(bpm: 120, beatsPerBar: 4, accent: true)
        out.render(seconds: 0.5)
        let beat8 = audio.nanosAtBeat(8)
        #expect(audio.metronome?.framesPerBeat == 24_000)
        // Headphones at 44.1 kHz: the engine stops itself and posts AVAudioEngineConfigurationChange.
        out.hardwareRate = 44_100
        out.systemStop()
        out.onConfigurationChange?()
        #expect(out.builds == 2 && out.isRunning)
        #expect(out.format?.sampleRate == 44_100)
        #expect(audio.sampleRate == 44_100)
        let before = audio.status().framesRendered
        out.render(blocks: 1)
        // The metronome is rescaled to the new rate, its beats where they were.
        #expect(audio.metronome?.framesPerBeat == 22_050)
        if let beat8, let now8 = audio.nanosAtBeat(8) { #expect(abs(now8 - beat8) < 100_000) } else { Issue.record("metronome stopped") }
        audio.stopMetronome()
        audio.noteOn(64, velocity: 100)
        #expect(peak(out.render(blocks: 10)) > 0.02)
        #expect(audio.status().framesRendered > before)
    }

    @Test func aGapInTheOutputKeepsFramesOnTheHostClock() {
        let (audio, out) = startedEngine()
        audio.startMetronome(bpm: 100, beatsPerBar: 4, accent: false)
        out.render(seconds: 0.3)
        let beat4 = audio.nanosAtBeat(4)
        // A rebuild takes a while; the output resumes 300 ms later.
        out.hardwareRate = 44_100
        out.systemStop()
        audio.handle(.configurationChange)
        out.hostNanos += 300_000_000
        out.render(blocks: 2)
        if let beat4, let after = audio.nanosAtBeat(4) { #expect(abs(after - beat4) < 100_000) } else { Issue.record("metronome stopped") }
    }

    @Test func interruptionStopsAndResumesWhenItEnds() {
        let (audio, out) = startedEngine()
        out.systemStop()
        audio.handle(.interruptionBegan)
        #expect(!out.isRunning && !audio.status().active && audio.status().interrupted)
        audio.handle(.interruptionEnded(shouldResume: true))
        #expect(out.isRunning && audio.status().active)
        #expect(out.activations == 2 && out.builds == 2)
        audio.noteOn(60)
        #expect(peak(out.render(blocks: 10)) > 0.01)
    }

    @Test func interruptionEndedWithoutResumeWaitsForTheNextNote() {
        let (audio, out) = startedEngine()
        out.systemStop()
        audio.handle(.interruptionBegan)
        audio.handle(.interruptionEnded(shouldResume: false))
        #expect(!out.isRunning)
        audio.noteOn(60)
        #expect(out.isRunning)
        #expect(peak(out.render(blocks: 10)) > 0.01)
    }

    @Test func mediaServicesResetRebuildsEverything() {
        let (audio, out) = startedEngine()
        out.systemStop()
        audio.handle(.mediaServicesLost)
        #expect(!audio.status().active)
        out.hardwareRate = 44_100
        audio.handle(.mediaServicesReset)
        #expect(out.activations == 2 && out.builds == 2 && out.isRunning)
        #expect(audio.sampleRate == 44_100)
        audio.noteOn(72, velocity: 110)
        #expect(peak(out.render(blocks: 10)) > 0.02)
    }

    @Test func routeChangeRebuildsForADeviceANewFormatOrAStoppedEngine() {
        typealias R = AVAudioSession.RouteChangeReason
        let (audio, out) = startedEngine()
        // Our own category change, or a route configuration change, leaving the output as it was: nothing to do.
        audio.handle(.routeChange(reason: R.categoryChange.rawValue))
        audio.handle(.routeChange(reason: R.routeConfigurationChange.rawValue))
        audio.handle(.routeChange(reason: R.override.rawValue))
        #expect(out.builds == 1 && out.isRunning)
        // Wired headphones at the same rate: rebuilt anyway.
        out.routeID = "Headphones"
        audio.handle(.routeChange(reason: R.newDeviceAvailable.rawValue))
        #expect(out.builds == 2 && out.isRunning && audio.sampleRate == 48_000)
        // An override to the speaker changes the output.
        out.routeID = "Speaker"
        audio.handle(.routeChange(reason: R.override.rawValue))
        #expect(out.builds == 3)
        // A configuration change that changes the channel count, or the rate.
        out.hardwareChannels = 1
        audio.handle(.routeChange(reason: R.routeConfigurationChange.rawValue))
        #expect(out.builds == 4)
        out.hardwareRate = 44_100
        audio.handle(.routeChange(reason: R.categoryChange.rawValue))
        #expect(out.builds == 5 && out.isRunning && audio.sampleRate == 44_100)
        // The engine stopped.
        out.systemStop()
        audio.handle(.routeChange(reason: R.wakeFromSleep.rawValue))
        #expect(out.builds == 6 && out.isRunning)
        func needs(_ r: R, rate: Bool = false, channels: Bool = false, output: Bool = false, running: Bool = true) -> Bool {
            AudioEngine.routeChangeNeedsRebuild(reason: r.rawValue, rateChanged: rate, channelsChanged: channels, outputChanged: output, running: running)
        }
        #expect(!needs(.routeConfigurationChange) && !needs(.categoryChange) && !needs(.override) && !needs(.wakeFromSleep))
        #expect(needs(.newDeviceAvailable) && needs(.oldDeviceUnavailable))
        #expect(needs(.categoryChange, output: true) && needs(.override, output: true))
        #expect(needs(.routeConfigurationChange, rate: true) && needs(.routeConfigurationChange, channels: true) && needs(.routeConfigurationChange, running: false))
        #expect(AudioEngine.routeChangeName(R.routeConfigurationChange.rawValue) == "routeConfigurationChange")
    }

    @Test func aPausedEngineComesBackAtTheNewRateAfterARouteChange() {
        let (audio, out) = startedEngine()
        out.render(seconds: 2.2)
        audio.tick()
        #expect(!out.isRunning && !audio.status().active)
        // Bluetooth headphones connect while the engine is paused.
        out.hardwareRate = 44_100
        audio.handle(.routeChange(reason: AVAudioSession.RouteChangeReason.newDeviceAvailable.rawValue))
        #expect(!out.isRunning && out.builds == 1)
        audio.noteOn(60, velocity: 100)
        #expect(out.isRunning && out.builds == 2 && audio.sampleRate == 44_100)
        #expect(peak(out.render(blocks: 10)) > 0.02)
    }

    @Test func idleEngineKeepsRunningOnHeadphones() {
        let (audio, out) = startedEngine()
        out.isBuiltInRoute = false
        audio.handle(.routeChange(reason: AVAudioSession.RouteChangeReason.newDeviceAvailable.rawValue))
        out.render(seconds: 2.2)
        audio.tick()
        #expect(out.isRunning && audio.status().active)
    }

    @Test func aFailedStartIsTriedAgainByTheNextNote() {
        let out = FakeAudioOutput()
        out.failStart = true
        let audio = fakeEngine(out)
        audio.start()
        #expect(!out.isRunning && !audio.status().active)
        out.time += 1.1
        audio.noteOn(60)
        #expect(!out.isRunning && out.activationAttempts == 2)
        out.failStart = false
        // Within a second of the last failure a note does not try.
        audio.noteOn(61)
        #expect(!out.isRunning && out.activationAttempts == 2)
        out.time += 1.1
        audio.noteOn(62, velocity: 100)
        #expect(out.isRunning && audio.status().active)
        #expect(peak(out.render(blocks: 10)) > 0.02)
    }

    @Test func aFailedSessionActivationIsTriedAgainByTheNextNote() {
        let out = FakeAudioOutput()
        out.failActivate = true
        let audio = fakeEngine(out)
        audio.start()
        #expect(!out.isRunning)
        out.failActivate = false
        out.time += 1.1
        audio.noteOn(60)
        #expect(out.isRunning && out.activations == 1)
    }

    @Test func watchdogRestartsAnEngineThatStoppedWithoutNotice() {
        let (audio, out) = startedEngine()
        out.render(blocks: 2)
        out.systemStop()
        audio.tick()
        #expect(out.isRunning && out.builds == 2)
    }

    @Test func watchdogRebuildsAnEngineThatRendersNothing() {
        let (audio, out) = startedEngine()
        audio.noteOn(60)
        out.render(blocks: 2)
        audio.tick()
        audio.tick()
        #expect(out.builds == 1)
        audio.tick()
        #expect(out.builds == 2 && out.isRunning)
    }

    @Test func stopDropsQueuedNotesAndStartPlaysAgain() {
        let (audio, out) = startedEngine()
        audio.noteOn(60)
        out.render(blocks: 2)
        audio.stop()
        #expect(!out.isRunning && !audio.status().wanted)
        audio.noteOn(67)
        #expect(!out.isRunning)
        audio.start()
        #expect(peak(out.render(blocks: 3)) == 0)
        audio.noteOn(72)
        #expect(peak(out.render(blocks: 5)) > 0.01)
    }

    @Test func sessionNotificationsReachTheEngine() async {
        let (audio, out) = startedEngine()
        let session = AVAudioSession.sharedInstance()
        let center = NotificationCenter.default
        out.systemStop()
        center.post(name: AVAudioSession.interruptionNotification, object: session,
                    userInfo: [AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.began.rawValue])
        #expect(await until { audio.status().interrupted })
        center.post(name: AVAudioSession.interruptionNotification, object: session, userInfo: [
            AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.ended.rawValue,
            AVAudioSessionInterruptionOptionKey: AVAudioSession.InterruptionOptions.shouldResume.rawValue,
        ])
        #expect(await until { out.isRunning })
        out.hardwareRate = 44_100
        center.post(name: AVAudioSession.routeChangeNotification, object: session,
                    userInfo: [AVAudioSessionRouteChangeReasonKey: AVAudioSession.RouteChangeReason.newDeviceAvailable.rawValue])
        #expect(await until { audio.sampleRate == 44_100 && out.isRunning })
        out.hardwareRate = 48_000
        center.post(name: AVAudioSession.mediaServicesWereResetNotification, object: session)
        #expect(await until { audio.sampleRate == 48_000 && out.isRunning })
        audio.stop()
    }

    @Test func interruptionUserInfoMapsToEvents() {
        typealias E = AudioEngine
        let began = AVAudioSession.InterruptionType.began.rawValue
        let ended = AVAudioSession.InterruptionType.ended.rawValue
        #expect(E.interruptionEvent([AVAudioSessionInterruptionTypeKey: began]) == .interruptionBegan)
        // The session was deactivated while the app was suspended: not an interruption now.
        #expect(E.interruptionEvent([AVAudioSessionInterruptionTypeKey: began, AVAudioSessionInterruptionReasonKey: UInt(1)]) == nil)
        #expect(E.interruptionEvent([AVAudioSessionInterruptionTypeKey: began, AVAudioSessionInterruptionReasonKey: UInt(0)]) == .interruptionBegan)
        #expect(E.interruptionEvent([AVAudioSessionInterruptionTypeKey: ended]) == .interruptionEnded(shouldResume: false))
        #expect(E.interruptionEvent([AVAudioSessionInterruptionTypeKey: ended,
                                     AVAudioSessionInterruptionOptionKey: AVAudioSession.InterruptionOptions.shouldResume.rawValue])
            == .interruptionEnded(shouldResume: true))
        #expect(E.interruptionEvent(nil) == nil)
    }

    @Test func latencyIsReadOnTheMainThreadAndMapsFramesToHearing() {
        let (audio, out) = startedEngine()
        out.latency = 0.2
        audio.handle(.routeChange(reason: AVAudioSession.RouteChangeReason.newDeviceAvailable.rawValue))
        let host = out.hostNanos
        // The engine's first block: frame 0 is heard 200 ms after the hardware's time stamp.
        out.render(blocks: 1)
        #expect(abs(audio.nanosAtFrame(0) - (host + 200_000_000)) < 1_000)
        #expect(abs(audio.frameAt(host + 200_000_000)) < 0.1)
    }

    @Test func notesDuringAnInterruptionAreDroppedAndTryTheSessionAtMostOnceASecond() {
        let (audio, out) = startedEngine()
        audio.noteOn(60)
        out.systemStop()
        audio.handle(.interruptionBegan)
        #expect(out.activationAttempts == 1)
        // A call: the session cannot be had. Playback and the keyboard keep posting.
        out.failActivate = true
        for k in 0..<2_000 {
            audio.noteOn(40 + k % 40, velocity: 100)
            audio.noteOff(40 + k % 40)
            if k % 500 == 499 { out.time += 0.4 }
        }
        // 1.6 s of posting: tried once (1 s after the interruption began), not once per note.
        #expect(out.activationAttempts == 2)
        #expect(audio.status().droppedCommands == 0)
        out.failActivate = false
        audio.handle(.interruptionEnded(shouldResume: true))
        #expect(out.isRunning)
        // Nothing saved up sounds at once.
        #expect(peak(out.render(blocks: 20)) == 0)
        audio.noteOn(64, velocity: 100)
        #expect(peak(out.render(blocks: 10)) > 0.02)
    }

    @Test func aFailedStartDropsWhatWasQueued() {
        let (audio, out) = startedEngine()
        out.render(blocks: 1)
        audio.noteOn(60, velocity: 100)
        audio.noteOn(64, velocity: 100)
        // The engine stops and will not start again for now.
        out.systemStop()
        out.failStart = true
        audio.handle(.configurationChange)
        #expect(!out.isRunning)
        out.failStart = false
        out.time += 1.1
        audio.noteOff(1)
        #expect(out.isRunning)
        #expect(peak(out.render(blocks: 10)) == 0)
    }

    @Test func releasesAndStopsAreNeverDroppedFromAFullRing() {
        let (audio, out) = startedEngine()
        // Running, but the hardware has not pulled a block yet: the ring fills.
        for k in 0..<(AudioEngine.commandCapacity + 50) { audio.noteOn(30 + k % 60, velocity: 100) }
        let accepted = AudioEngine.commandCapacity - AudioEngine.reservedSlots
        #expect(audio.status().droppedCommands == AudioEngine.commandCapacity + 50 - accepted)
        audio.startMetronome(bpm: 120, beatsPerBar: 4, accent: true)
        let dropped = audio.status().droppedCommands
        #expect(dropped == AudioEngine.commandCapacity + 51 - accepted)
        for k in 0..<10 { audio.noteOff(30 + k) }
        audio.cancel(1)
        audio.allNotesOff()
        audio.stopMetronome()
        #expect(audio.status().droppedCommands == dropped)
        out.render(blocks: 1)
        #expect(peak(Array(out.render(seconds: 1.5).suffix(480))) < 1e-3)
    }

    @Test func aRecoveryThatFailsIsRetriedByTheTickWithBackOff() {
        let (audio, out) = startedEngine()
        out.failStart = true
        out.systemStop()
        audio.handle(.configurationChange)
        #expect(!out.isRunning && out.builds == 2)
        out.failStart = false
        audio.tick()
        #expect(!out.isRunning && out.builds == 2)
        out.time += 1.1
        out.failStart = true
        audio.tick()
        #expect(out.builds == 3 && !out.isRunning)
        // Waits longer now: 2 s.
        out.failStart = false
        out.time += 1.1
        audio.tick()
        #expect(out.builds == 3)
        out.time += 1.1
        audio.tick()
        #expect(out.builds == 4 && out.isRunning)
    }

    @Test func aStormOfRebuildsWaitsAndIsRetried() {
        let (audio, out) = startedEngine()
        for _ in 0..<12 {
            out.systemStop()
            audio.handle(.configurationChange)
        }
        // Eight in two seconds, the first at start: then it waits.
        #expect(out.builds == 8 && !out.isRunning)
        out.time += 2.1
        audio.tick()
        #expect(out.builds == 9 && out.isRunning)
    }

    @Test func watchdogRestartsAreCappedAtThreeAMinute() {
        let (audio, out) = startedEngine()
        for _ in 0..<6 {
            out.render(blocks: 1)
            out.systemStop()
            audio.tick()
            out.time += 1
        }
        #expect(out.builds == 4 && !out.isRunning)
        out.time += 55
        audio.tick()
        #expect(out.builds == 5 && out.isRunning)
    }

    @Test func anOutputWithNoFormatMidRouteChangeIsRetried() {
        let (audio, out) = startedEngine()
        out.hardwareRate = 0
        out.hardwareChannels = 0
        audio.handle(.routeChange(reason: AVAudioSession.RouteChangeReason.newDeviceAvailable.rawValue))
        #expect(!out.isRunning && !audio.status().active)
        out.hardwareRate = 44_100
        out.hardwareChannels = 2
        out.time += 1.1
        audio.tick()
        #expect(out.isRunning && audio.sampleRate == 44_100)
        audio.noteOn(60, velocity: 100)
        #expect(peak(out.render(blocks: 10)) > 0.02)
    }

    @Test func metronomeIgnoresATempoThatIsNotPositive() {
        let (audio, out) = startedEngine()
        for bpm in [0, -60, .nan, .infinity] as [Double] {
            audio.startMetronome(bpm: bpm, beatsPerBar: 4, accent: true)
            out.render(blocks: 2)
            #expect(audio.metronome == nil)
        }
        audio.startMetronome(bpm: 120, beatsPerBar: 0, accent: true)
        out.render(blocks: 2)
        #expect(audio.metronome?.beatsPerBar == 1)
        audio.updateMetronome(bpm: 0, beatsPerBar: 4, accent: true)
        out.render(blocks: 2)
        #expect(audio.metronome?.bpm == 120)
        #expect(peak(out.render(seconds: 1)) > 0.01)
    }

    @Test func releasingTheEngineStopsItsOutput() {
        let out = FakeAudioOutput()
        do {
            let audio = fakeEngine(out)
            audio.start()
            audio.noteOn(60)
            out.render(blocks: 2)
            #expect(out.isRunning)
        }
        #expect(!out.isRunning)
    }
}
