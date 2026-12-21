import AVFoundation
import Foundation
@testable import PianoPractice

/// The render path of `AudioEngine` as it was in build 8 (0.5.0), kept as the reference the new one must sound
/// like: the same voice classes, per-sample `exp` envelopes and command closures run on the render thread.
/// Without the AVAudioEngine around it; frames start at 0.
final class LegacyAudioRenderer {
    private static let maxVoices = 48
    private static let synthRelease = 0.07
    private static let undampedFrom = 89
    private static let sampleLevel: Float = 0.8
    private static let knee: Float = 0.7

    let sampleRate: Int
    var samples: PianoSamples?
    /// Read the session's output latency every block, as build 8 did.
    var readsLatency = false
    private var commands: [(Int64) -> Void] = []
    private var framesWritten: Int64 = 0
    private var voices: [Voice] = []
    private var metro: MetroState?

    init(sampleRate: Int) { self.sampleRate = sampleRate }

    private final class MetroState {
        var bpm: Double
        var beatsPerBar: Int
        var accent: Bool
        var anchorFrame: Int64
        var anchorBeat: Int64 = 0
        var framesPerBeat: Double
        var nextBeat: Int64 = 0
        init(bpm: Double, beatsPerBar: Int, accent: Bool, anchorFrame: Int64, framesPerBeat: Double) {
            self.bpm = bpm
            self.beatsPerBar = beatsPerBar
            self.accent = accent
            self.anchorFrame = anchorFrame
            self.framesPerBeat = framesPerBeat
        }
    }

    private final class SamplePart {
        let pcm: UnsafeBufferPointer<Int16>
        let step: Double
        let gain: Float
        var pos = 0.0
        init(_ pcm: UnsafeBufferPointer<Int16>, _ step: Double, _ gain: Float) {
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
        let tag: Int
        let parts: [SamplePart]?
        let lowpass: Float
        var releaseTau: Double
        var releaseHold: Int64
        var lp1: Float = 0
        var lp2: Float = 0

        init(midi: Int, freq: Double, gain: Float, start: Int64, click: Bool, tag: Int = 0, parts: [SamplePart]? = nil,
             lowpass: Float = 1, releaseTau: Double = LegacyAudioRenderer.synthRelease, releaseHold: Int64 = 0) {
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

    func noteOn(_ midi: Int, velocity: Int = 90, delayMs: Double = 0) {
        commands.append { [unowned self] now in startVoice(midi, velocity, now + msToFrames(delayMs), 0) }
    }

    func noteOff(_ midi: Int, delayMs: Double = 0) {
        commands.append { [unowned self] now in releaseVoice(midi, now + msToFrames(delayMs), 0) }
    }

    func allNotesOff() {
        commands.append { [unowned self] now in for v in voices where !v.click { silence(v, now) } }
    }

    func startMetronome(bpm: Double, beatsPerBar: Int, accent: Bool) {
        commands.append { [unowned self] now in
            metro = MetroState(bpm: bpm, beatsPerBar: beatsPerBar, accent: accent, anchorFrame: now + msToFrames(60), framesPerBeat: Double(sampleRate) * 60 / bpm)
        }
    }

    func stopMetronome() { commands.append { [unowned self] _ in metro = nil } }

    private func msToFrames(_ ms: Double) -> Int64 { Int64((ms * Double(sampleRate) / 1000).rounded()) }

    private func beatFrame(_ m: MetroState, _ beat: Int64) -> Int64 {
        m.anchorFrame + Int64((Double(beat - m.anchorBeat) * m.framesPerBeat).rounded())
    }

    private func startVoice(_ midi: Int, _ velocity: Int, _ at: Int64, _ tag: Int) {
        releaseVoice(midi, at, tag)
        if let s = samples {
            voices.append(sampledVoice(s, midi, velocity, at, tag))
        } else {
            voices.append(Voice(midi: midi, freq: AudioEngine.midiFreq(midi), gain: 0.28 * min(1, max(0.05, Float(velocity) / 127)), start: at, click: false, tag: tag))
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
            releaseTau: damped ? 0.06 + 0.22 * max(0, Double(72 - midi) / 51) : 0.8,
            releaseHold: damped ? 0 : msToFrames(1500),
        )
    }

    private func silence(_ v: Voice, _ now: Int64) {
        v.release = min(v.release, now)
        v.releaseHold = 0
        v.releaseTau = min(v.releaseTau, Self.synthRelease)
    }

    private func releaseVoice(_ midi: Int, _ at: Int64, _ tag: Int) {
        for v in voices where !v.click && v.tag == tag && v.midi == midi && v.release == .max && v.start <= at { v.release = at }
    }

    /// Renders one block into `buf`.
    func render(_ buf: UnsafeMutableBufferPointer<Float>) {
        let count = buf.count
        let blockStart = framesWritten
        if readsLatency { _ = Int64(AVAudioSession.sharedInstance().outputLatency * 1e9) }
        let pending = commands
        commands.removeAll(keepingCapacity: true)
        for cmd in pending { cmd(blockStart) }
        buf.update(repeating: 0)
        let blockEnd = blockStart + Int64(count)
        if let m = metro {
            while true {
                let f = beatFrame(m, m.nextBeat)
                if f >= blockEnd { break }
                let accent = m.accent && floorMod(Int(m.nextBeat), m.beatsPerBar) == 0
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
    }

    private func softClip(_ x: Float) -> Float {
        let a = abs(x)
        if a <= Self.knee { return x }
        return (x < 0 ? -1 : 1) * (Self.knee + (1 - Self.knee) * tanh((a - Self.knee) / (1 - Self.knee)))
    }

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
