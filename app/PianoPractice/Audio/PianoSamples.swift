import AVFoundation
import Foundation

/// A multisampled piano from `piano/` in the bundle: velocity layers of mono recordings, one
/// every two or three semitones, decoded once into 16-bit PCM. The notes in between are the
/// nearest recording played faster or slower.
final class PianoSamples: Sendable {
    /// `@unchecked Sendable`: every property is immutable, and `pcm`'s memory is written once, in `init`.
    final class Zone: @unchecked Sendable {
        let root: Int
        let cents: Int
        let lo: Int
        let hi: Int
        /// 16-bit mono PCM in memory of the zone's own, which never moves or changes while the zone lives, so the
        /// audio render thread reads it through a plain pointer: no reference counting, no copy-on-write checks.
        let pcm: UnsafeBufferPointer<Int16>
        let rate: Int
        private let storage: UnsafeMutablePointer<Int16>

        init(root: Int, cents: Int, lo: Int, hi: Int, pcm: [Int16], rate: Int) {
            self.root = root
            self.cents = cents
            self.lo = lo
            self.hi = hi
            self.rate = rate
            let memory = UnsafeMutablePointer<Int16>.allocate(capacity: max(1, pcm.count))
            pcm.withUnsafeBufferPointer { src in
                if let base = src.baseAddress { memory.initialize(from: base, count: src.count) }
            }
            storage = memory
            self.pcm = UnsafeBufferPointer(start: memory, count: pcm.count)
        }

        deinit { storage.deallocate() }
    }

    /// `velocity` is the layer's centre on 0...1, the point the crossfade treats it as recorded at.
    struct Layer: Sendable {
        let velocity: Float
        let zones: [Zone]
    }

    /// One recording to play for a note: advance `step` source frames per output frame, scaled by `gain`.
    struct Part {
        let zone: Zone
        let step: Double
        let gain: Float
    }

    let layers: [Layer]
    let gain: Float

    init(layers: [Layer], gain: Float) {
        self.layers = layers
        self.gain = gain
    }

    /// What to play for `midi` at `velocity` (0...1): the nearest layer, or an equal-power crossfade of the two around it.
    func pick(_ midi: Int, _ velocity: Float, _ outRate: Int) -> [Part] {
        guard let first = layers.first, let lastLayer = layers.last else { return [] }
        let lo = layers.last { $0.velocity <= velocity } ?? first
        let hi = layers.first { $0.velocity >= velocity } ?? lastLayer
        let pairs: [(Layer, Float)]
        if lo.velocity == hi.velocity {
            pairs = [(lo, 1)]
        } else {
            let u = Double((velocity - lo.velocity) / (hi.velocity - lo.velocity))
            pairs = [(lo, Float(cos(u * .pi / 2))), (hi, Float(sin(u * .pi / 2)))]
        }
        return pairs.filter { $0.1 > 0.02 }.compactMap { layer, w in
            guard let z = layer.zones.first(where: { ($0.lo...$0.hi).contains(midi) }) ?? layer.zones.min(by: { abs($0.root - midi) < abs($1.root - midi) }) else { return nil }
            let step = pow(2.0, (Double(midi - z.root) - Double(z.cents) / 100) / 12) * Double(z.rate) / Double(outRate)
            return Part(zone: z, step: step, gain: w)
        }
    }

    static let dir = "piano"

    /// Parses `manifest.json`; `load` returns a sample file's PCM and sample rate.
    static func parse(_ manifest: Data, load: (String) throws -> ([Int16], Int)) throws -> PianoSamples {
        guard let m = try JSONSerialization.jsonObject(with: manifest) as? [String: Any], let ls = m["layers"] as? [[String: Any]] else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let layers = try ls.map { l -> Layer in
            let zones = try (l["samples"] as? [[String: Any]] ?? []).map { s -> Zone in
                let keys = s["keys"] as? [NSNumber] ?? []
                let (pcm, rate) = try load(s["file"] as? String ?? "")
                return Zone(root: (s["root"] as? NSNumber)?.intValue ?? 60, cents: (s["cents"] as? NSNumber)?.intValue ?? 0,
                            lo: keys.first?.intValue ?? 0, hi: keys.last?.intValue ?? 127, pcm: pcm, rate: rate)
            }
            return Layer(velocity: (l["centre"] as? NSNumber)?.floatValue ?? 0.5, zones: zones)
        }.sorted { $0.velocity < $1.velocity }
        return PianoSamples(layers: layers, gain: (m["gain"] as? NSNumber)?.floatValue ?? 1)
    }

    /// Decodes every sample (AAC, which iOS decodes natively) on a few threads.
    static func load(bundle: Bundle = .main) throws -> PianoSamples {
        guard let base = bundle.resourceURL?.appending(path: dir) else { throw CocoaError(.fileNoSuchFile) }
        let manifest = try Data(contentsOf: base.appending(path: "manifest.json"))
        var files: [String] = []
        _ = try parse(manifest) { files.append($0); return ([], 1) }
        let unique = Array(Set(files))
        nonisolated(unsafe) let results = UnsafeMutableBufferPointer<Result<([Int16], Int), Error>?>.allocate(capacity: unique.count)
        results.initialize(repeating: nil)
        defer { results.deallocate() }
        DispatchQueue.concurrentPerform(iterations: unique.count) { i in
            results[i] = Result { try decode(base.appending(path: unique[i])) }
        }
        var decoded: [String: ([Int16], Int)] = [:]
        for (i, f) in unique.enumerated() { decoded[f] = try results[i]!.get() }
        return try parse(manifest) { decoded[$0]! }
    }

    /// Decodes a compressed mono audio file to 16-bit PCM.
    static func decode(_ url: URL) throws -> ([Int16], Int) {
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatInt16, interleaved: false)
        let format = file.processingFormat
        guard format.channelCount == 1 else { throw CocoaError(.fileReadCorruptFile) }
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(file.length)) else { throw CocoaError(.fileReadUnknown) }
        try file.read(into: buffer)
        let n = Int(buffer.frameLength)
        let pcm = Array(UnsafeBufferPointer(start: buffer.int16ChannelData![0], count: n))
        return (pcm, Int(format.sampleRate))
    }
}
