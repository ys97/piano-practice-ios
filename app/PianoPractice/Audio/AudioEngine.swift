import AVFoundation
import Foundation

/// One AVAudioEngine source node whose render callback renders every sample. Metronome clicks
/// and piano notes are placed at exact frame offsets, so timing follows the audio clock rather
/// than a timer. Each render reports the host time its first frame is heard, which maps frames
/// to the host clock MIDI events are stamped with.
///
/// Notes play `samples` once they are loaded (velocity layers crossfaded, brightness from
/// velocity, dampers that let the bass ring a little longer, undamped top octaves); until then,
/// or if loading fails, a small additive synth.
final class AudioEngine: @unchecked Sendable {
    struct MetronomeTiming: Sendable {
        let anchorFrame: Int64
        let anchorBeat: Int64
        let framesPerBeat: Double
        let bpm: Double
        let beatsPerBar: Int
    }

    private static let maxVoices = 48
    private static let synthRelease = 0.07
    private static let undampedFrom = 89 // F6 and above have no dampers
    private static let sampleLevel: Float = 0.8
    private static let knee: Float = 0.7

    static func midiFreq(_ midi: Int) -> Double { 440 * pow(2, Double(midi - 69) / 12) }

    private let engine = AVAudioEngine()
    private var source: AVAudioSourceNode?
    private(set) var sampleRate: Int = 48_000
    /// Commands for the render thread, and whether it has been silent for two seconds. One lock for both, so
    /// the render thread takes no more locks than it did with `Mutex` and an atomic flag.
    private let mailbox = Locked(Mailbox())
    /// Frame `frame` is heard at host-clock nanos `nanos`.
    private let clock = Locked<(frame: Int64, nanos: Int64)?>(nil)
    private let metroTiming = Locked<MetronomeTiming?>(nil)
    private let samplesBox = Locked<PianoSamples?>(nil)
    private var running = false
    private var idleTimer: Timer?

    // Render-thread state.
    private var framesWritten: Int64 = 0
    private var voices: [Voice] = []
    private var metro: MetroState?
    private var idleFrames = 0

    var metronome: MetronomeTiming? { metroTiming.withLock { $0 } }

    /// The sampled piano; nil while loading, and if it cannot be loaded.
    var samples: PianoSamples? {
        get { samplesBox.withLock { $0 } }
        set { samplesBox.withLock { $0 = newValue } }
    }

    private struct Mailbox {
        var commands: [@Sendable (Int64) -> Void] = []
        var idle = false
    }

    private final class MetroState {
        var bpm: Double
        var beatsPerBar: Int
        var accent: Bool
        var anchorFrame: Int64
        var anchorBeat: Int64
        var framesPerBeat: Double
        var nextBeat: Int64
        let downbeat: (@Sendable (Int64) -> Bool)?

        init(bpm: Double, beatsPerBar: Int, accent: Bool, anchorFrame: Int64, framesPerBeat: Double, downbeat: (@Sendable (Int64) -> Bool)?) {
            self.bpm = bpm
            self.beatsPerBar = beatsPerBar
            self.accent = accent
            self.anchorFrame = anchorFrame
            anchorBeat = 0
            self.framesPerBeat = framesPerBeat
            nextBeat = 0
            self.downbeat = downbeat
        }
    }

    private final class SamplePart {
        let pcm: [Int16]
        let step: Double
        let gain: Float
        var pos = 0.0
        init(_ pcm: [Int16], _ step: Double, _ gain: Float) {
            self.pcm = pcm
            self.step = step
            self.gain = gain
        }
    }

    private final class Voice {
        let midi: Int
        let freq: Double
        let gain: Float
        let start: Int64
        let click: Bool
        var release = Int64.max
        /// Who started it, so `cancel` can silence the app's own playback without touching the student's notes.
        let tag: Int
        /// Recordings to play; nil for the synth and clicks.
        let parts: [SamplePart]?
        /// Coefficient of the two one-pole lowpasses that make soft notes darker.
        let lowpass: Float
        /// Seconds the sound takes to fall by 1/e once released, after `releaseHold` frames.
        var releaseTau: Double
        var releaseHold: Int64
        var lp1: Float = 0
        var lp2: Float = 0

        init(midi: Int, freq: Double, gain: Float, start: Int64, click: Bool, tag: Int = 0, parts: [SamplePart]? = nil,
             lowpass: Float = 1, releaseTau: Double = AudioEngine.synthRelease, releaseHold: Int64 = 0) {
            self.midi = midi
            self.freq = freq
            self.gain = gain
            self.start = start
            self.click = click
            self.tag = tag
            self.parts = parts
            self.lowpass = lowpass
            self.releaseTau = releaseTau
            self.releaseHold = releaseHold
        }
    }

    // MARK: - Lifecycle

    @MainActor
    func start() {
        if running { return }
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default)
        try? session.setPreferredIOBufferDuration(0.005)
        try? session.setActive(true)
        sampleRate = Int(session.sampleRate > 0 ? session.sampleRate : 48_000)
        if source == nil {
            let format = AVAudioFormat(standardFormatWithSampleRate: Double(sampleRate), channels: 1)!
            let node = makeSource(format)
            engine.attach(node)
            if #available(iOS 27, *) {
                try? engine.connectNode(node, to: engine.mainMixerNode, format: format)
            } else {
                engine.connect(node, to: engine.mainMixerNode, format: format)
            }
            source = node
            // UI tests strike keys and run the metronome; the machine they run on stays quiet.
            if TestMode.isOn { engine.mainMixerNode.outputVolume = 0 }
        }
        running = true
        resume()
        // Suspends the engine after two idle seconds to save power; any new command resumes it.
        idleTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.suspendIfIdle() }
        }
    }

    // Built outside the main actor: the render block runs on the audio thread.
    nonisolated private func makeSource(_ format: AVAudioFormat) -> AVAudioSourceNode {
        AVAudioSourceNode(format: format) { [unowned self] _, ts, frameCount, abl in
            render(ts.pointee, Int(frameCount), UnsafeMutableAudioBufferListPointer(abl))
            return noErr
        }
    }

    @MainActor
    func stop() {
        guard running else { return }
        running = false
        idleTimer?.invalidate()
        idleTimer = nil
        engine.stop()
        clock.withLock { $0 = nil }
        metroTiming.withLock { $0 = nil }
        post { [unowned self] _ in voices.removeAll(); metro = nil }
    }

    @MainActor
    private func resume() {
        guard running, !engine.isRunning else { return }
        mailbox.withLock { $0.idle = false }
        clock.withLock { $0 = nil }
        try? engine.start()
    }

    @MainActor
    private func suspendIfIdle() {
        if engine.isRunning, mailbox.withLock({ $0.idle }) {
            engine.pause()
        }
    }

    // MARK: - Notes

    func noteOn(_ midi: Int, velocity: Int = 90, delayMs: Double = 0) {
        post { [unowned self] now in startVoice(midi, velocity, now + msToFrames(delayMs), 0) }
    }

    func noteOff(_ midi: Int, delayMs: Double = 0) {
        post { [unowned self] now in releaseVoice(midi, now + msToFrames(delayMs), 0) }
    }

    /// Starts a note heard at `nanos` (host clock), or at once if that has passed.
    func noteOnAt(_ midi: Int, _ velocity: Int, _ nanos: Int64, tag: Int) {
        post { [unowned self] now in startVoice(midi, velocity, max(now, Int64(frameAt(nanos).rounded())), tag) }
    }

    func noteOffAt(_ midi: Int, _ nanos: Int64, tag: Int) {
        post { [unowned self] now in releaseVoice(midi, max(now, Int64(frameAt(nanos).rounded())), tag) }
    }

    /// Silences every note started with `tag`, including scheduled ones that have not started.
    func cancel(_ tag: Int) {
        post { [unowned self] now in
            voices.removeAll { !$0.click && $0.tag == tag && $0.start > now }
            for v in voices where !v.click && v.tag == tag { silence(v, now) }
        }
    }

    func allNotesOff() {
        post { [unowned self] now in for v in voices where !v.click { silence(v, now) } }
    }

    /// Plays `midis` for `durationMs`; with `stepMs` > 0 they play one after another.
    func play(_ midis: [Int], durationMs: Double, stepMs: Double = 0, velocity: Int = 90) {
        for (i, m) in midis.enumerated() {
            noteOn(m, velocity: velocity, delayMs: Double(i) * stepMs)
            noteOff(m, delayMs: Double(i) * stepMs + durationMs)
        }
    }

    // MARK: - Metronome

    /// `downbeat` overrides which beats are accented, for scores whose bars change length.
    func startMetronome(bpm: Double, beatsPerBar: Int, accent: Bool, downbeat: (@Sendable (Int64) -> Bool)? = nil) {
        post { [unowned self] now in
            let fpb = Double(sampleRate) * 60 / bpm
            // A short lead so the first click is not cut by the block boundary.
            let start = now + msToFrames(60)
            metro = MetroState(bpm: bpm, beatsPerBar: beatsPerBar, accent: accent, anchorFrame: start, framesPerBeat: fpb, downbeat: downbeat)
            metroTiming.withLock { $0 = MetronomeTiming(anchorFrame: start, anchorBeat: 0, framesPerBeat: fpb, bpm: bpm, beatsPerBar: beatsPerBar) }
        }
    }

    func updateMetronome(bpm: Double, beatsPerBar: Int, accent: Bool) {
        post { [unowned self] _ in
            guard let m = metro else { return }
            // Re-anchor at the next beat so the tempo changes without a jump.
            m.anchorFrame = beatFrame(m, m.nextBeat)
            m.anchorBeat = m.nextBeat
            m.bpm = bpm
            m.beatsPerBar = beatsPerBar
            m.accent = accent
            m.framesPerBeat = Double(sampleRate) * 60 / bpm
            metroTiming.withLock { $0 = MetronomeTiming(anchorFrame: m.anchorFrame, anchorBeat: m.anchorBeat, framesPerBeat: m.framesPerBeat, bpm: bpm, beatsPerBar: beatsPerBar) }
        }
    }

    func stopMetronome() {
        // Cleared at once so callers stop reading beats before the render thread catches up.
        metroTiming.withLock { $0 = nil }
        post { [unowned self] _ in
            metro = nil
            metroTiming.withLock { $0 = nil }
        }
    }

    /// Beats since the metronome started (fractional) at `nanos`, as heard; nil if stopped.
    func beatPositionAt(_ nanos: Int64) -> Double? {
        guard let m = metronome else { return nil }
        return Double(m.anchorBeat) + (frameAt(nanos) - Double(m.anchorFrame)) / m.framesPerBeat
    }

    /// When beat `beat` of the running metronome is heard (host clock); nil if stopped.
    func nanosAtBeat(_ beat: Double) -> Int64? {
        guard let m = metronome else { return nil }
        return nanosAtFrame(Double(m.anchorFrame) + (beat - Double(m.anchorBeat)) * m.framesPerBeat)
    }

    /// Inverse of `frameAt`.
    func nanosAtFrame(_ frame: Double) -> Int64 {
        guard let c = clock.withLock({ $0 }) else { return HostClock.now() }
        return c.nanos + Int64(((frame - Double(c.frame)) * 1e9 / Double(sampleRate)).rounded())
    }

    /// The output frame heard at `nanos` (host clock).
    func frameAt(_ nanos: Int64) -> Double {
        guard let c = clock.withLock({ $0 }) else { return 0 }
        return Double(c.frame) + Double(nanos - c.nanos) * Double(sampleRate) / 1e9
    }

    private func post(_ cmd: @escaping @Sendable (Int64) -> Void) {
        mailbox.withLock {
            $0.commands.append(cmd)
            $0.idle = false
        }
        if !engine.isRunning {
            Task { @MainActor in self.resume() }
        }
    }

    private func msToFrames(_ ms: Double) -> Int64 { Int64((ms * Double(sampleRate) / 1000).rounded()) }

    private func beatFrame(_ m: MetroState, _ beat: Int64) -> Int64 {
        m.anchorFrame + Int64((Double(beat - m.anchorBeat) * m.framesPerBeat).rounded())
    }

    // MARK: - Render thread

    private func startVoice(_ midi: Int, _ velocity: Int, _ at: Int64, _ tag: Int) {
        releaseVoice(midi, at, tag)
        if let s = samples {
            voices.append(sampledVoice(s, midi, velocity, at, tag))
        } else {
            voices.append(Voice(midi: midi, freq: Self.midiFreq(midi), gain: 0.28 * min(1, max(0.05, Float(velocity) / 127)), start: at, click: false, tag: tag))
        }
        if voices.count > Self.maxVoices { voices.removeFirst() }
    }

    private func sampledVoice(_ s: PianoSamples, _ midi: Int, _ velocity: Int, _ at: Int64, _ tag: Int) -> Voice {
        let vel = min(1, max(0, Float(velocity) / 127))
        let loud = 0.12 + 0.88 * pow(vel, 1.6)
        let parts = s.pick(midi, vel, sampleRate).map { SamplePart($0.zone.pcm, $0.step, $0.gain) }
        let cutoff = 1400 + 15000 * pow(Double(vel), 1.7)
        let damped = midi < Self.undampedFrom
        return Voice(
            midi: midi, freq: 0, gain: loud * 0.9 * s.gain * Self.sampleLevel, start: at, click: false, tag: tag, parts: parts,
            lowpass: Float(1 - exp(-2 * .pi * cutoff / Double(sampleRate))),
            // The dampers fall back on the strings: low strings ring on a little longer.
            releaseTau: damped ? 0.06 + 0.22 * max(0, Double(72 - midi) / 51) : 0.8,
            releaseHold: damped ? 0 : msToFrames(1500),
        )
    }

    /// Stops a note quickly, undamped or not: the app's playback was stopped, not a key let go.
    private func silence(_ v: Voice, _ now: Int64) {
        v.release = min(v.release, now)
        v.releaseHold = 0
        v.releaseTau = min(v.releaseTau, Self.synthRelease)
    }

    private func releaseVoice(_ midi: Int, _ at: Int64, _ tag: Int) {
        for v in voices where !v.click && v.tag == tag && v.midi == midi && v.release == .max && v.start <= at { v.release = at }
    }

    private func render(_ ts: AudioTimeStamp, _ count: Int, _ abl: UnsafeMutableAudioBufferListPointer) {
        let blockStart = framesWritten
        if ts.mFlags.contains(.hostTimeValid) {
            let latency = Int64(AVAudioSession.sharedInstance().outputLatency * 1e9)
            let heard = HostClock.nanos(fromHost: ts.mHostTime) + latency
            clock.withLock { $0 = (blockStart, heard) }
        }
        let wasIdle = idleFrames >= sampleRate * 2
        let pending = mailbox.withLock { m -> [@Sendable (Int64) -> Void] in
            let p = m.commands
            m.commands.removeAll(keepingCapacity: true)
            // Silent for two seconds up to the last block, and nothing new to do.
            if wasIdle && p.isEmpty { m.idle = true }
            return p
        }
        for cmd in pending { cmd(blockStart) }
        guard let data = abl[0].mData?.assumingMemoryBound(to: Float.self) else { return }
        let buf = UnsafeMutableBufferPointer(start: data, count: count)
        buf.update(repeating: 0)
        let blockEnd = blockStart + Int64(count)
        if let m = metro {
            while true {
                let f = beatFrame(m, m.nextBeat)
                if f >= blockEnd { break }
                let isDown = m.downbeat?(m.nextBeat) ?? (floorMod(Int(m.nextBeat), m.beatsPerBar) == 0)
                let accent = m.accent && isDown
                if f >= blockStart {
                    voices.append(Voice(midi: -1, freq: accent ? 1760 : 1175, gain: accent ? 0.55 : 0.35, start: f, click: true))
                }
                m.nextBeat += 1
            }
        }
        let sr = Double(sampleRate)
        voices.removeAll { v in
            if v.start >= blockEnd { return false }
            for i in 0..<count {
                let frame = blockStart + Int64(i)
                if frame < v.start { continue }
                let t = Double(frame - v.start) / sr
                let s: Float
                if v.click {
                    s = clickSample(v, t)
                } else if let parts = v.parts {
                    s = sampledSample(v, parts, frame, sr)
                } else {
                    s = synthSample(v, t, frame, sr)
                }
                if s.isNaN { return true }
                buf[i] += s
            }
            return false
        }
        for i in 0..<count { buf[i] = softClip(buf[i]) }
        framesWritten = blockEnd
        if voices.isEmpty && metro == nil {
            // Reported to `suspendIfIdle` at the start of the next block, under the lock taken there anyway.
            idleFrames += count
        } else {
            idleFrames = 0
        }
    }

    // Linear up to the knee, then bends smoothly toward ±1, so a loud chord flattens instead of crackling.
    private func softClip(_ x: Float) -> Float {
        let a = abs(x)
        if a <= Self.knee { return x }
        return (x < 0 ? -1 : 1) * (Self.knee + (1 - Self.knee) * tanh((a - Self.knee) / (1 - Self.knee)))
    }

    // NaN once the voice is silent so it can be dropped.
    private func clickSample(_ v: Voice, _ t: Double) -> Float {
        if t > 0.04 { return .nan }
        return Float(Double(v.gain) * exp(-t / 0.008) * sin(2 * .pi * v.freq * t))
    }

    private func synthSample(_ v: Voice, _ t: Double, _ frame: Int64, _ sr: Double) -> Float {
        let attack = min(1, t / 0.004)
        let decay = exp(-t / (1.6 - Double(v.midi - 21) / 88))
        let rel = frame >= v.release ? exp(-Double(frame - v.release) / sr / v.releaseTau) : 1
        let env = attack * decay * rel
        if env < 1e-4 && t > 0.01 { return .nan }
        let w = 2 * .pi * v.freq * t
        let s = sin(w) + 0.45 * sin(2 * w) * exp(-t / 0.6) + 0.22 * sin(3 * w) * exp(-t / 0.4) + 0.1 * sin(4 * w) * exp(-t / 0.3)
        return Float(Double(v.gain) * env * s / 1.5)
    }

    private func sampledSample(_ v: Voice, _ parts: [SamplePart], _ frame: Int64, _ sr: Double) -> Float {
        let rel: Double
        if v.release == .max || frame - v.release < v.releaseHold {
            rel = 1
        } else {
            rel = exp(-Double(frame - v.release - v.releaseHold) / sr / v.releaseTau)
        }
        if rel < 1e-4 { return .nan }
        var x: Float = 0
        var playing = false
        for p in parts {
            let i = Int(p.pos)
            if i + 1 >= p.pcm.count { continue }
            let a = Float(p.pcm[i])
            x += p.gain * (a + Float(p.pos - Double(i)) * (Float(p.pcm[i + 1]) - a))
            p.pos += p.step
            playing = true
        }
        if !playing { return .nan }
        v.lp1 += v.lowpass * (x - v.lp1)
        v.lp2 += v.lowpass * (v.lp1 - v.lp2)
        return v.gain * Float(rel) * v.lp2 / 32768
    }
}
