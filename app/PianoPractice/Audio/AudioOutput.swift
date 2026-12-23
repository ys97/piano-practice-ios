import AVFoundation
import os

let audioLog = Logger(subsystem: "com.nimrc.piano", category: "Audio")

/// The system side of `AudioEngine`: the audio session, and an AVAudioEngine whose graph is one source node into the
/// main mixer into the output. `SystemAudioOutput` is the real one; the tests use a fake to play route changes,
/// interruptions and resets that a simulator never has.
@MainActor
protocol AudioOutput: AnyObject {
    /// Called when the engine reports a configuration change: the hardware's sample rate or channel count changed and
    /// the engine stopped itself.
    var onConfigurationChange: (() -> Void)? { get set }
    /// Sets the category and the IO buffer, and activates the session.
    func activateSession() throws
    /// The output hardware's sample rate now.
    var hardwareRate: Double { get }
    /// The output hardware's channel count now.
    var hardwareChannels: Int { get }
    /// Which outputs the sound goes to, to tell whether a route change changed them.
    var routeID: String { get }
    /// Seconds from rendering a frame to hearing it.
    var latency: TimeInterval { get }
    /// True when the sound comes out of the device itself, where pausing the engine when idle costs nothing.
    var isBuiltInRoute: Bool { get }
    var isRunning: Bool { get }
    /// Builds the graph afresh, on a new AVAudioEngine: `render` in a source node of `format`, into the main mixer,
    /// into the output. Stops whatever ran before.
    func build(format: AVAudioFormat, muted: Bool, render: @escaping AVAudioSourceNodeRenderBlock) throws
    func start() throws
    func pause()
    func stop()
}

enum AudioOutputError: LocalizedError {
    case noOutputFormat(rate: Double, channels: Int)

    var errorDescription: String? {
        switch self {
        case let .noOutputFormat(rate, channels): "the output reports \(rate) Hz, \(channels) channels"
        }
    }
}

/// AVAudioSession and AVAudioEngine.
///
/// Every `build` makes a new AVAudioEngine. A new engine connects its mixer to the output in the hardware's format
/// of the moment, so nothing of an earlier route (a sample rate, a channel count, a stale connection format) can
/// survive into the next one: after a route or configuration change, an interruption or a media-services reset the
/// graph is the one a fresh launch would build. It costs a few milliseconds, and happens only on those events.
@MainActor
final class SystemAudioOutput: AudioOutput {
    /// 10 ms. 5 ms (240 frames at 48 kHz) left the render thread too little slack on older devices: a short wait
    /// for a lock or the CPU and the block missed its deadline, which is heard as a crackle. 10 ms is still well
    /// under the 20-30 ms at which a key press starts to sound late, and USB or Bluetooth MIDI adds only a few ms.
    static let ioBufferDuration = 0.01

    var onConfigurationChange: (() -> Void)?
    private var engine: AVAudioEngine?
    private var configObserver: NSObjectProtocol?
    private var session: AVAudioSession { .sharedInstance() }

    func activateSession() throws {
        try session.setCategory(.playback, mode: .default)
        do {
            try session.setPreferredIOBufferDuration(Self.ioBufferDuration)
        } catch {
            audioLog.error("preferred IO buffer not set: \(error.localizedDescription, privacy: .public)")
        }
        try session.setActive(true)
    }

    var hardwareRate: Double {
        let hw = engine?.outputNode.outputFormat(forBus: 0).sampleRate ?? 0
        return hw > 0 ? hw : session.sampleRate
    }

    var hardwareChannels: Int {
        let hw = Int(engine?.outputNode.outputFormat(forBus: 0).channelCount ?? 0)
        return hw > 0 ? hw : session.outputNumberOfChannels
    }

    var routeID: String {
        session.currentRoute.outputs.map { "\($0.portType.rawValue):\($0.uid)" }.joined(separator: ",")
    }

    var latency: TimeInterval { session.outputLatency }

    var isBuiltInRoute: Bool {
        let outputs = session.currentRoute.outputs
        return !outputs.isEmpty && outputs.allSatisfy { $0.portType == .builtInSpeaker || $0.portType == .builtInReceiver }
    }

    var isRunning: Bool { engine?.isRunning ?? false }

    func build(format: AVAudioFormat, muted: Bool, render: @escaping AVAudioSourceNodeRenderBlock) throws {
        stop()
        if let o = configObserver { NotificationCenter.default.removeObserver(o) }
        let e = AVAudioEngine()
        engine = e
        configObserver = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: e, queue: .main) { [weak self, weak e] _ in
            MainActor.assumeIsolated {
                // Not from an engine already replaced, whose notification was on its way.
                guard let self, let e, self.engine === e else { return }
                self.onConfigurationChange?()
            }
        }
        // Mid route change the output can report 0 Hz or no channels for a moment, and wiring the engine then
        // raises an Objective-C exception: a crash. Throw instead; the next note or tick tries again.
        let hw = e.outputNode.outputFormat(forBus: 0)
        guard format.sampleRate > 0, hw.sampleRate > 0, hw.channelCount > 0, session.sampleRate > 0, session.outputNumberOfChannels > 0 else {
            throw AudioOutputError.noOutputFormat(rate: hw.sampleRate, channels: Int(hw.channelCount))
        }
        let node = AVAudioSourceNode(format: format, renderBlock: render)
        e.attach(node)
        // Xcode 26's SDK has no connectNode. compiler(>=6.4) is Xcode 27's Swift 6.4; every Xcode 26 ships 6.2 or 6.3.
#if compiler(>=6.4)
        if #available(iOS 27, *) {
            try e.connectNode(node, to: e.mainMixerNode, format: format)
        } else {
            e.connect(node, to: e.mainMixerNode, format: format)
        }
#else
        e.connect(node, to: e.mainMixerNode, format: format)
#endif
        // UI tests strike keys and run the metronome; the machine they run on stays quiet.
        e.mainMixerNode.outputVolume = muted ? 0 : 1
        e.prepare()
    }

    func start() throws {
        guard let engine else { throw CocoaError(.featureUnsupported) }
        try engine.start()
    }

    func pause() { engine?.pause() }

    func stop() { engine?.stop() }
}
