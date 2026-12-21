import AVFoundation
import Darwin
import Foundation
import Testing
@testable import PianoPractice

/// A piano of two velocity layers, a zone every three semitones, `seconds` long: decaying partials, different per layer.
func syntheticPiano(seconds: Double, rate: Int = 44_100) -> PianoSamples {
    func pcm(_ layer: Int) -> [Int16] {
        let n = Int(seconds * Double(rate))
        let level = layer == 0 ? 7000.0 : 15000.0
        return (0..<n).map { i in
            let t = Double(i) / Double(rate)
            let x = (sin(2 * .pi * 220 * t) + 0.4 * sin(2 * .pi * 440 * t + Double(layer)) + 0.2 * sin(2 * .pi * 661 * t)) * exp(-t / 2) * level
            return Int16(max(-32767, min(32767, x)))
        }
    }
    let layers = (0..<2).map { layer in
        let wave = pcm(layer)
        let zones = stride(from: 21, through: 108, by: 3).map { root in
            PianoSamples.Zone(root: root, cents: layer * 7, lo: root - 1, hi: root + 1, pcm: wave, rate: rate)
        }
        return PianoSamples.Layer(velocity: layer == 0 ? 0.3 : 0.8, zones: zones)
    }
    return PianoSamples(layers: layers, gain: 1.8)
}

// MARK: - Counting heap allocations on one thread

/// libmalloc's logging hook (what malloc stack logging uses): called for every malloc and free in the process.
private typealias MallocLogger = @convention(c) (UInt32, UInt, UInt, UInt, UInt, UInt32) -> Void
nonisolated(unsafe) private var watchedThread: pthread_t?
nonisolated(unsafe) private var watchedAllocations = 0
nonisolated(unsafe) private var watchedFrees = 0

private let countingLogger: MallocLogger = { type, _, _, _, _, _ in
    guard let w = watchedThread, pthread_equal(pthread_self(), w) != 0 else { return }
    if type & 2 != 0 { watchedAllocations += 1 } // MALLOC_LOG_TYPE_ALLOCATE
    if type & 4 != 0 { watchedFrees += 1 } // MALLOC_LOG_TYPE_DEALLOCATE
}

/// Counts the allocations and frees `body` makes on this thread; nil if the hook is not available.
private func countingAllocations(_ body: () -> Void) -> (allocations: Int, frees: Int)? {
    guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "malloc_logger") else { return nil }
    let hook = sym.assumingMemoryBound(to: Optional<MallocLogger>.self)
    let previous = hook.pointee
    hook.pointee = countingLogger
    defer { hook.pointee = previous }
    watchedAllocations = 0
    watchedFrees = 0
    watchedThread = pthread_self()
    body()
    watchedThread = nil
    return (watchedAllocations, watchedFrees)
}

@inline(never) func keep<T>(_ x: T) { withExtendedLifetime(x) {} }

@MainActor
@Suite(.serialized)
struct AudioRenderTests {
    /// The same notes, releases, metronome and all-notes-off through build 8's renderer and the new one.
    @Test(arguments: [true, false])
    func rendersLikeBuild8(sampled: Bool) {
        let rate = 48_000
        let (audio, out) = startedEngine(rate: Double(rate))
        let legacy = LegacyAudioRenderer(sampleRate: rate)
        if sampled {
            let piano = syntheticPiano(seconds: 2.5)
            audio.samples = piano
            legacy.samples = piano
        }
        func both(_ f: (_ on: (Int, Int, Double) -> Void, _ off: (Int, Double) -> Void) -> Void) {
            f({ audio.noteOn($0, velocity: $1, delayMs: $2) }, { audio.noteOff($0, delayMs: $1) })
            f({ legacy.noteOn($0, velocity: $1, delayMs: $2) }, { legacy.noteOff($0, delayMs: $1) })
        }
        let frames = 480
        let buf = UnsafeMutableBufferPointer<Float>.allocate(capacity: frames)
        let ref = UnsafeMutableBufferPointer<Float>.allocate(capacity: frames)
        defer {
            buf.deallocate()
            ref.deallocate()
        }
        var maxDiff: Float = 0
        var energy: Float = 0
        for block in 0..<320 {
            switch block {
            case 0:
                both { on, _ in on(60, 90, 0); on(64, 40, 30); on(67, 120, 50); on(96, 100, 10) }
                audio.startMetronome(bpm: 150, beatsPerBar: 4, accent: true)
                legacy.startMetronome(bpm: 150, beatsPerBar: 4, accent: true)
            case 20: both { on, off in on(48, 70, 0); off(96, 0) }
            case 40: both { on, off in off(60, 0); on(60, 60, 3.3) }
            case 60: both { _, off in off(64, 7.3) }
            case 120:
                both { _, off in off(48, 0) }
                audio.stopMetronome()
                legacy.stopMetronome()
            case 150: both { on, _ in on(72, 127, 0); on(36, 127, 1) }
            case 250:
                audio.allNotesOff()
                legacy.allNotesOff()
            default: break
            }
            out.renderBlock(buf.baseAddress!, frames: frames)
            legacy.render(ref)
            for i in 0..<frames {
                maxDiff = max(maxDiff, abs(buf[i] - ref[i]))
                energy += ref[i] * ref[i]
            }
        }
        print("AUDIO-EQUIV sampled=\(sampled): max |new - build 8| = \(maxDiff), energy \(energy)")
        #expect(energy > 1)
        #expect(maxDiff < 1e-5)
    }

    @Test func envelopeFactorsMatchExp() {
        // What the render loop does: exact at the start of a block, multiplied per sample after that.
        for (sr, tau) in [(48_000.0, 0.06), (44_100.0, 0.8), (48_000.0, 1.6), (44_100.0, 0.008)] {
            let k = exp(-1 / sr / tau)
            var env = 1.0
            var worst = 0.0
            for n in 0..<48_000 {
                if n % 480 == 0 { env = exp(-Double(n) / sr / tau) }
                worst = max(worst, abs(env - exp(-Double(n) / sr / tau)))
                env *= k
            }
            #expect(worst < 1e-12, "sr \(sr) tau \(tau)")
        }
    }

    @Test func renderingFortyEightSampledVoicesTakesAFractionOfABlock() {
        let piano = syntheticPiano(seconds: 6)
        let frames = 480 // 10 ms at 48 kHz
        let blocks = 400
        let buf = UnsafeMutableBufferPointer<Float>.allocate(capacity: frames)
        defer { buf.deallocate() }
        let clock = ContinuousClock()

        let (audio, out) = startedEngine(rate: 48_000)
        audio.samples = piano
        for k in 0..<48 { audio.noteOn(30 + k, velocity: 40 + k) }
        out.renderBlock(buf.baseAddress!, frames: frames)
        var worst = Duration.zero
        let t0 = clock.now
        for _ in 0..<blocks {
            let s = clock.now
            out.renderBlock(buf.baseAddress!, frames: frames)
            worst = max(worst, clock.now - s)
        }
        let mean = (clock.now - t0) / blocks
        #expect(buf.contains { $0 != 0 }, "48 voices still sounding")

        let legacy = LegacyAudioRenderer(sampleRate: 48_000)
        legacy.samples = piano
        legacy.readsLatency = true
        for k in 0..<48 { legacy.noteOn(30 + k, velocity: 40 + k) }
        legacy.render(buf)
        let t1 = clock.now
        for _ in 0..<blocks { legacy.render(buf) }
        let legacyMean = (clock.now - t1) / blocks

        func us(_ d: Duration) -> Double { Double(d.components.attoseconds) / 1e12 + Double(d.components.seconds) * 1e6 }
        print("AUDIO-BENCH 48 sampled voices, \(frames)-frame blocks (10 ms): new mean \(us(mean)) us (\(us(mean) / 100)% of the block), worst \(us(worst)) us; build 8 mean \(us(legacyMean)) us (\(us(legacyMean) / 100)%)")
        // A debug build on the test machine; the release build on a phone has the same headroom or better.
        #expect(us(mean) < 2_500, "mean \(us(mean)) us per 10 ms block")
        #expect(mean < legacyMean)
    }

    @Test func renderThreadNeitherAllocatesNorFrees() throws {
        guard let control = countingAllocations({ keep([Int](repeating: 1, count: 64)) }), control.allocations > 0 else {
            print("AUDIO-ALLOC malloc_logger not available here; allocation count skipped")
            return
        }
        let (audio, out) = startedEngine(rate: 48_000)
        audio.samples = syntheticPiano(seconds: 2)
        let frames = 480
        let buf = UnsafeMutablePointer<Float>.allocate(capacity: frames)
        defer { buf.deallocate() }
        audio.startMetronome(bpm: 200, beatsPerBar: 3, accent: true) { $0 % 5 == 0 }
        for _ in 0..<5 { out.renderBlock(buf, frames: frames) }
        var allocations = 0
        var frees = 0
        for block in 0..<300 {
            // Posted outside the count: building voices allocates, on the posting thread, by design.
            audio.noteOn(40 + block % 50, velocity: 30 + block % 90)
            if block % 3 == 0 { audio.noteOff(40 + (block + 47) % 50) }
            if block % 7 == 0 { audio.noteOnAt(60, 80, HostClock.now(), tag: 1) }
            if block % 11 == 0 { audio.cancel(1) }
            if block % 50 == 0 { audio.allNotesOff() }
            if block == 150 { audio.updateMetronome(bpm: 90, beatsPerBar: 4, accent: false) }
            let c = try #require(countingAllocations { out.renderBlock(buf, frames: frames) })
            allocations += c.allocations
            frees += c.frees
        }
        let legacy = LegacyAudioRenderer(sampleRate: 48_000)
        legacy.samples = audio.samples
        let lbuf = UnsafeMutableBufferPointer(start: buf, count: frames)
        var legacyAllocations = 0
        for block in 0..<50 {
            legacy.noteOn(40 + block % 50, velocity: 90)
            legacyAllocations += try #require(countingAllocations { legacy.render(lbuf) }).allocations
        }
        print("AUDIO-ALLOC 300 blocks with notes, releases, cancels and the metronome: \(allocations) allocations, \(frees) frees; build 8: \(legacyAllocations) allocations in 50 blocks")
        #expect(allocations == 0)
        #expect(frees == 0)
    }

    @Test func voiceCommandsArePlainValues() {
        // Copied in and out of the ring without reference counting.
        #expect(_isPOD(AudioEngine.Voice.self))
    }

    @Test func voicesAreCappedAtFortyEight() {
        let (audio, out) = startedEngine()
        audio.samples = syntheticPiano(seconds: 4)
        for k in 0..<60 { audio.noteOn(25 + k, velocity: 100) }
        let a = out.render(blocks: 20)
        // Release the newest 48: had the first twelve been kept, they would still sound two seconds later.
        for k in 12..<60 { audio.noteOff(25 + k) }
        let b = out.render(seconds: 2)
        #expect(peak(a) > 0.1)
        #expect(peak(Array(b.suffix(480))) < 1e-3)
    }
}
