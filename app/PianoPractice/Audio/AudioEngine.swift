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
///
/// The render thread must never wait or allocate, so:
/// - Voices are plain values built by whoever plays the note (`noteOn` and friends, on the main thread) and handed
///   over in a fixed ring of commands; the render thread only copies them into a fixed array of voices.
/// - Every lock it shares is held for O(1), allocation-free work: posting writes one ring slot.
/// - Envelopes are carried from sample to sample by multiplication, set exactly with `exp` once per block.
/// - The output latency is read on the main thread when the route changes, not from the render thread.
///
/// The graph is rebuilt, on a new AVAudioEngine and at the hardware's current sample rate, whenever the route or
/// the engine's configuration changes, the media services reset, or a start fails; see `handle(_:)`.
final class AudioEngine: @unchecked Sendable {
    struct MetronomeTiming: Sendable {
        let anchorFrame: Int64
        let anchorBeat: Int64
        let framesPerBeat: Double
        let bpm: Double
        let beatsPerBar: Int
    }

    /// What the system tells the engine. `observe()` turns notifications into these; tests send them directly.
    enum Event: Sendable, Equatable {
        /// AVAudioEngineConfigurationChange: the hardware's format changed and the engine stopped itself.
        case configurationChange
        case routeChange(reason: UInt)
        case interruptionBegan
        case interruptionEnded(shouldResume: Bool)
        case mediaServicesLost
        case mediaServicesReset
    }

    /// What the engine is doing, for tests and the DEBUG log.
    struct Status: Sendable, Equatable {
        var wanted: Bool
        var active: Bool
        var running: Bool
        var interrupted: Bool
        var rate: Int
        var framesRendered: Int64
        /// The loudest sample since the last `status()`.
        var peak: Float
        var rebuilds: Int
        var droppedCommands: Int
    }

    static let maxVoices = 48
    /// Room for `maxVoices` notes and the metronome's clicks.
    private static let voiceCapacity = 64
    /// Commands waiting for the render thread; more than the busiest moment (a chord and 250 ms of scheduled
    /// accompaniment) by far. A full ring drops the newest command rather than allocate.
    static let commandCapacity = 512
    /// Slots only releases, cancels, all-notes-off and stopping the metronome may take, so a ring full of notes
    /// never drops what silences them.
    static let reservedSlots = 32
    private static let retryInterval: TimeInterval = 1
    private static let maxBackoff: TimeInterval = 30
    private static let watchdogLimit = 3
    private static let synthRelease = 0.07
    private static let undampedFrom = 89 // F6 and above have no dampers
    private static let sampleLevel: Float = 0.8
    private static let knee: Float = 0.7
    /// A render whose first frame is heard this much later than the last block's end means the output stopped for
    /// a while (a pause, a route change): the frame count skips the gap, so frames keep mapping to host time.
    private static let gapNanos: Int64 = 20_000_000

    static func midiFreq(_ midi: Int) -> Double { 440 * pow(2, Double(midi - 69) / 12) }

    private let output: AudioOutput
    private let timersEnabled: Bool

    /// Commands for the render thread, its idle flag, and what the main thread tells it (rate, latency) or it tells
    /// the main thread (frames rendered, peak). One lock, taken once per block by the render thread.
    private let mailbox: Locked<Mailbox>
    /// The command ring, `commandCapacity` slots, only touched under `mailbox`'s lock or, for the slots handed to
    /// the render thread (`inFlight`), by the render thread alone.
    private let ring: UnsafeMutablePointer<Command>
    /// Frame `frame` is heard at host-clock nanos `nanos`.
    private let clock = Locked<Clock?>(nil)
    private let metroTiming = Locked<MetronomeTiming?>(nil)
    private let samplesBox = Locked(SampleSets())
    /// The metronome's downbeat closures, kept alive here while the render thread may call them.
    private let downbeats = Locked<[Downbeat]>([])
    private let downbeatIds = Locked(0)
    private let observers = Locked<[NSObjectProtocol]>([])

    // Main-thread state.
    @MainActor private var wanted = false
    @MainActor private var interrupted = false
    @MainActor private var sessionActive = false
    /// The rate the current graph was built at; nil before the first build.
    @MainActor private var graphRate: Int?
    /// The graph may no longer match the hardware: rebuild it before the next start.
    @MainActor private var stale = false
    @MainActor private var builtInRoute = true
    @MainActor private var idleTimer: Timer?
    @MainActor private var graphChannels = 0
    @MainActor private var graphRoute = ""
    @MainActor private var rebuilds = 0
    @MainActor private var recentRebuilds: [TimeInterval] = []
    @MainActor private var lastRendered: Int64 = -1
    @MainActor private var stalledTicks = 0
    @MainActor private var watchdogRestarts: [TimeInterval] = []
    /// When the last start failed, or an interruption began; nil once the output runs.
    @MainActor private var lastFailure: TimeInterval?
    /// A recovery that failed or had to wait, for `tick` to retry at `nextRecovery`.
    @MainActor private var pendingRecovery = false
    @MainActor private var nextRecovery: TimeInterval = 0
    @MainActor private var recoveryBackoff: TimeInterval = 0
    /// Seconds, monotonic; tests move it by hand.
    @MainActor var now: @MainActor () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    #if DEBUG
    /// Pretends the hardware runs at this rate, so a simulator can rebuild at another one.
    @MainActor var debugForcedRate: Int?
    #endif

    // Render-thread state. Behind pointers, not in properties: no exclusivity checks, no reference counting.
    private let state: UnsafeMutablePointer<RenderState>
    private let voices: UnsafeMutablePointer<Voice>

    var metronome: MetronomeTiming? { metroTiming.withLock { $0 } }

    /// The rate the source node renders at, which follows the hardware.
    var sampleRate: Int { mailbox.withLock { $0.rate } }

    /// The sampled piano; nil while loading, and if it cannot be loaded. Every set ever assigned is kept, because
    /// voices on the render thread point into their memory.
    var samples: PianoSamples? {
        get { samplesBox.withLock { $0.current } }
        set {
            samplesBox.withLock {
                $0.current = newValue
                if let s = newValue, !$0.all.contains(where: { $0 === s }) { $0.all.append(s) }
            }
        }
    }

    @MainActor
    init(output: AudioOutput = SystemAudioOutput(), timers: Bool = true) {
        self.output = output
        timersEnabled = timers
        mailbox = Locked(Mailbox(rate: 48_000))
        ring = .allocate(capacity: Self.commandCapacity)
        ring.initialize(repeating: .none, count: Self.commandCapacity)
        state = .allocate(capacity: 1)
        state.initialize(to: RenderState(rate: 48_000))
        voices = .allocate(capacity: Self.voiceCapacity)
        output.onConfigurationChange = { [weak self] in self?.handle(.configurationChange) }
    }

    deinit {
        for o in observers.withLock({ $0 }) { NotificationCenter.default.removeObserver(o) }
        // The render block reads the buffers below: the output stops before they are freed.
        let output = OutputRef(output)
        if Thread.isMainThread {
            MainActor.assumeIsolated { output.value.stop() }
            ring.deallocate()
            state.deallocate()
            voices.deallocate()
        } else {
            // Not reached in the app, whose one engine, made and owned on the main actor, lives as long as the app.
            // The output can only be stopped on the main thread, later: the buffers stay allocated rather than be
            // freed under a render that may still be running.
            DispatchQueue.main.async { MainActor.assumeIsolated { output.value.stop() } }
        }
    }

    private struct OutputRef: @unchecked Sendable {
        let value: AudioOutput
        init(_ value: AudioOutput) { self.value = value }
    }

    // MARK: - Types

    private struct Clock {
        var frame: Int64
        var nanos: Int64
        var rate: Int
    }

    private struct SampleSets {
        var current: PianoSamples?
        var all: [PianoSamples] = []
    }

    private struct Mailbox {
        var head = 0
        var count = 0
        /// The first `inFlight` commands from `head` are being run by the render thread; their slots are freed at
        /// its next block.
        var inFlight = 0
        var dropped = 0
        /// Silent for two seconds, and nothing new to do.
        var idle = false
        /// The output is started, as far as the main thread knows.
        var active = false
        /// A post found the output stopped and asked the main thread to start it.
        var wakeRequested = false
        var rate: Int
        var latencyNanos: Int64 = 0
        /// Drop every voice and the metronome at the next block.
        var reset = false
        var framesRendered: Int64 = 0
        var peak: Float = 0
        /// The newest metronome the render thread has started; older downbeat closures are no longer used.
        var metroStarted = 0
    }

    final class Downbeat: Sendable {
        let id: Int
        let isDown: @Sendable (Int64) -> Bool
        init(id: Int, _ isDown: @escaping @Sendable (Int64) -> Bool) {
            self.id = id
            self.isDown = isDown
        }
    }

    /// When a command takes effect: a delay from the block that runs it, or a host-clock instant.
    private enum When {
        case delay(ms: Double)
        case host(nanos: Int64)
    }

    /// Plain values only, so slots are copied without reference counting and nothing is freed on the render thread.
    private enum Command {
        case none
        case start(Voice, When)
        case release(midi: Int, tag: Int, When)
        case cancel(tag: Int)
        case allOff
        case startMetro(bpm: Double, beatsPerBar: Int, accent: Bool, downbeat: Unmanaged<Downbeat>?, id: Int)
        case updateMetro(bpm: Double, beatsPerBar: Int, accent: Bool)
        case stopMetro

        /// What silences: never dropped for a ring full of notes.
        var isEssential: Bool {
            switch self {
            case .release, .cancel, .allOff, .stopMetro: true
            default: false
            }
        }
    }

    private struct Metro {
        var bpm: Double
        var beatsPerBar: Int
        var accent: Bool
        var anchorFrame: Int64
        var anchorBeat: Int64
        var framesPerBeat: Double
        var nextBeat: Int64
        var downbeat: Unmanaged<Downbeat>?
    }

    private struct RenderState {
        var rate: Int
        var framesWritten: Int64 = 0
        var idleFrames = 0
        var voiceCount = 0
        var metro: Metro?
        var hasClock = false
        var clockFrame: Int64 = 0
        var clockNanos: Int64 = 0
        var nextHeard: Int64 = 0
        var peak: Float = 0
        var metroStarted = 0
    }

    /// One recording a sampled voice plays; `pcm` points into a `PianoSamples.Zone`.
    struct SamplePart {
        var pcm: UnsafePointer<Int16>?
        var count = 0
        var step = 0.0
        var gain: Float = 0
        var pos = 0.0
    }

    struct Voice {
        enum Kind: UInt8 { case synth, sampled, click }
        var kind: Kind
        var midi: Int
        var freq: Double
        var gain: Float
        var start: Int64 = 0
        var release = Int64.max
        /// Who started it, so `cancel` can silence the app's own playback without touching the student's notes.
        var tag: Int
        var part0 = SamplePart()
        var part1 = SamplePart()
        var partCount = 0
        /// Cutoff of the two one-pole lowpasses that make soft notes darker, and their coefficient at `rate`.
        var cutoff = 0.0
        var lowpass: Float = 1
        var lp1: Float = 0
        var lp2: Float = 0
        /// Seconds the sound takes to fall by 1/e once released, after `releaseHoldMs`.
        var releaseTau: Double
        var releaseHoldMs = 0.0
        var releaseHold: Int64 = 0
        /// The synth's decay time constant.
        var decayTau = 1.0
        /// The rate the steps and per-sample coefficients below are for.
        var rate = 0
        var kRel = 1.0
        var kDecay = 1.0
        var kH2 = 1.0
        var kH3 = 1.0
        var kH4 = 1.0
        var kClick = 1.0

        init(kind: Kind, midi: Int, freq: Double, gain: Float, tag: Int, releaseTau: Double, rate: Int) {
            self.kind = kind
            self.midi = midi
            self.freq = freq
            self.gain = gain
            self.tag = tag
            self.releaseTau = releaseTau
            decayTau = 1.6 - Double(midi - 21) / 88
            retarget(rate)
        }

        /// Sets what depends on the sample rate: the parts' steps (already right for `rate` when first set), the
        /// lowpass, the hold and the per-sample envelope factors.
        mutating func retarget(_ to: Int) {
            guard to > 0, to != rate else { return }
            let sr = Double(to)
            if rate > 0 {
                let r = Double(rate) / sr
                part0.step *= r
                part1.step *= r
            }
            rate = to
            if kind == .sampled { lowpass = Float(1 - exp(-2 * .pi * cutoff / sr)) }
            releaseHold = Int64((releaseHoldMs * sr / 1000).rounded())
            kRel = exp(-1 / sr / releaseTau)
            kDecay = exp(-1 / sr / decayTau)
            kH2 = exp(-1 / sr / 0.6)
            kH3 = exp(-1 / sr / 0.4)
            kH4 = exp(-1 / sr / 0.3)
            kClick = exp(-1 / sr / 0.008)
        }
    }

    // MARK: - Lifecycle

    @MainActor
    func start() {
        // Notes played while stopped would all sound at once now.
        if !wanted { dropQueued() }
        wanted = true
        if timersEnabled && idleTimer == nil {
            // Pauses the engine after two idle seconds to save power, checks it is still running, and retries a
            // recovery that had to wait.
            idleTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.tick() }
            }
        }
        if observers.withLock({ $0.isEmpty }) { observe() }
        ensureRunning("start")
        #if DEBUG
        AudioDebug.started(self)
        #endif
    }

    @MainActor
    func stop() {
        guard wanted else { return }
        wanted = false
        idleTimer?.invalidate()
        idleTimer = nil
        output.stop()
        clock.withLock { $0 = nil }
        metroTiming.withLock { $0 = nil }
        setActive(false)
        // Set up the session and a fresh graph on the way back, as a launch would.
        sessionActive = false
        stale = true
        pendingRecovery = false
        lastFailure = nil
        // Nothing renders now: drop what is queued, and clear the voices and the metronome at the next block.
        dropQueued()
        mailbox.withLock { $0.reset = true }
    }

    /// Only while nothing renders: the output is stopped or paused.
    @MainActor
    private func dropQueued() {
        mailbox.withLock {
            $0.head = ($0.head + $0.count) % Self.commandCapacity
            $0.count = 0
            $0.inFlight = 0
            $0.wakeRequested = false
        }
    }

    /// Starts the output if it should run and does not: activates the session if needed, rebuilds the graph if it
    /// may not match the hardware, starts the engine. A failure is logged, and what was queued is dropped rather
    /// than kept to sound all at once later.
    ///
    /// `throttled` (a note waking the output): while interrupted, or after a failed start, a note tries again at
    /// most once a second, since every try asks the audio server, on the main thread; the notes in between are
    /// dropped.
    @MainActor
    @discardableResult
    private func ensureRunning(_ why: String, throttled: Bool = false) -> Bool {
        mailbox.withLock { $0.wakeRequested = false }
        guard wanted else { return false }
        if throttled, !output.isRunning, let t = lastFailure, now() - t < Self.retryInterval {
            dropQueued()
            return false
        }
        do {
            if !sessionActive {
                try output.activateSession()
                sessionActive = true
                interrupted = false
            }
            let rate = hardwareRate()
            if stale || graphRate != rate { try rebuild(rate, why) }
            if !output.isRunning { try output.start() }
            refreshRoute()
            setActive(true)
            lastFailure = nil
            pendingRecovery = false
            recoveryBackoff = 0
            return true
        } catch {
            audioLog.error("audio could not start (\(why, privacy: .public)): \(error.localizedDescription, privacy: .public)")
            output.stop()
            setActive(false)
            dropQueued()
            // Everything again next time: the session may have been deactivated behind the app's back.
            sessionActive = false
            stale = true
            lastFailure = now()
            return false
        }
    }

    @MainActor
    private func rebuild(_ rate: Int, _ why: String) throws {
        let t = now()
        recentRebuilds.removeAll { t - $0 >= 2 }
        recentRebuilds.append(t)
        guard let format = AVAudioFormat(standardFormatWithSampleRate: Double(rate), channels: 1) else {
            throw CocoaError(.featureUnsupported)
        }
        output.stop()
        // The render thread switches at its next block: it drops the voices (their output was cut anyway) and
        // rescales the metronome, so the beats keep their place.
        mailbox.withLock { $0.rate = rate }
        graphRate = nil
        try output.build(format: format, muted: TestMode.isOn, render: makeRenderBlock())
        graphRate = rate
        graphChannels = output.hardwareChannels
        graphRoute = output.routeID
        stale = false
        rebuilds += 1
        audioLog.notice("audio graph built at \(rate) Hz, \(self.graphChannels) channels (\(why, privacy: .public))")
    }

    // Built outside the main actor: the render block runs on the audio thread.
    nonisolated private func makeRenderBlock() -> AVAudioSourceNodeRenderBlock {
        { [unowned self] _, ts, frameCount, abl in
            render(ts.pointee, Int(frameCount), UnsafeMutableAudioBufferListPointer(abl))
            return noErr
        }
    }

    @MainActor
    private func hardwareRate() -> Int {
        #if DEBUG
        if let r = debugForcedRate { return r }
        #endif
        let r = output.hardwareRate
        return r >= 8_000 && r <= 384_000 ? Int(r.rounded()) : 48_000
    }

    /// Reads what the render thread must not ask the session itself.
    @MainActor
    private func refreshRoute() {
        let latency = output.latency
        let nanos = latency.isFinite && latency >= 0 && latency < 2 ? Int64(latency * 1e9) : 0
        mailbox.withLock { $0.latencyNanos = nanos }
        builtInRoute = output.isBuiltInRoute
    }

    @MainActor
    private func setActive(_ active: Bool) {
        mailbox.withLock {
            $0.active = active
            if active { $0.idle = false }
        }
    }

    // MARK: - System events

    @MainActor
    private func observe() {
        let center = NotificationCenter.default
        let session = AVAudioSession.sharedInstance()
        var tokens: [NSObjectProtocol] = []
        func on(_ name: Notification.Name, _ event: @escaping @Sendable ([AnyHashable: Any]?) -> Event?) {
            tokens.append(center.addObserver(forName: name, object: session, queue: .main) { [weak self] n in
                guard let e = event(n.userInfo) else { return }
                MainActor.assumeIsolated { self?.handle(e) }
            })
        }
        on(AVAudioSession.interruptionNotification) { AudioEngine.interruptionEvent($0) }
        on(AVAudioSession.routeChangeNotification) { info in
            .routeChange(reason: info?[AVAudioSessionRouteChangeReasonKey] as? UInt ?? 0)
        }
        on(AVAudioSession.mediaServicesWereLostNotification) { _ in .mediaServicesLost }
        on(AVAudioSession.mediaServicesWereResetNotification) { _ in .mediaServicesReset }
        observers.withLock { $0 = tokens }
    }

    /// AVAudioSession.InterruptionReason.appWasSuspended (deprecated in iOS 16, when the system stopped sending it;
    /// an older system may still): the session was deactivated while the app was suspended. Nothing is interrupted
    /// now, and coming back to the foreground starts the engine again.
    static let appWasSuspendedReason: UInt = 1

    static func interruptionEvent(_ info: [AnyHashable: Any]?) -> Event? {
        guard let raw = info?[AVAudioSessionInterruptionTypeKey] as? UInt, let type = AVAudioSession.InterruptionType(rawValue: raw) else { return nil }
        switch type {
        case .began:
            if info?[AVAudioSessionInterruptionReasonKey] as? UInt == appWasSuspendedReason { return nil }
            return .interruptionBegan
        case .ended:
            let options = AVAudioSession.InterruptionOptions(rawValue: info?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0)
            return .interruptionEnded(shouldResume: options.contains(.shouldResume))
        @unknown default:
            return nil
        }
    }

    /// Brings the output back after whatever the system did to it.
    @MainActor
    func handle(_ event: Event) {
        audioLog.notice("audio event \(String(describing: event), privacy: .public)")
        switch event {
        case .configurationChange:
            // The engine stopped itself; its graph was made for the old format.
            stale = true
            setActive(false)
            recover("configuration change")
        case let .routeChange(reason):
            refreshRoute()
            let active = mailbox.withLock { $0.active }
            let need = Self.routeChangeNeedsRebuild(
                reason: reason, rateChanged: hardwareRate() != graphRate, channelsChanged: output.hardwareChannels != graphChannels,
                outputChanged: output.routeID != graphRoute, running: active && output.isRunning)
            let name = Self.routeChangeName(reason)
            audioLog.notice("audio route change \(name, privacy: .public): \(need ? (active ? "rebuild" : "rebuild at the next start") : "keep the graph", privacy: .public)")
            guard need else { return }
            // Rebuild now if it should be running, else before the next start (a paused engine comes back through
            // `ensureRunning` with the next note).
            stale = true
            if active {
                setActive(false)
                recover("route change: \(name)")
            }
        case .interruptionBegan:
            interrupted = true
            sessionActive = false
            pendingRecovery = false
            output.stop()
            setActive(false)
            // Playback and a MIDI keyboard keep posting during a call: what was queued is dropped, and the notes
            // from here on try the session at most once a second, so none pile up to sound at once afterwards.
            dropQueued()
            lastFailure = now()
        case let .interruptionEnded(shouldResume):
            interrupted = false
            sessionActive = false
            stale = true
            lastFailure = nil
            // Without shouldResume another app took the audio (it may be playing): wait for the next note.
            if shouldResume { recover("interruption ended") }
        case .mediaServicesLost:
            sessionActive = false
            stale = true
            output.stop()
            setActive(false)
            dropQueued()
        case .mediaServicesReset:
            // Every audio object is gone: a new session setup and a new AVAudioEngine.
            sessionActive = false
            stale = true
            setActive(false)
            recover("media services reset")
        }
    }

    /// Whether a route change needs a new graph. A device came or went (headphones, Bluetooth, a USB keyboard that
    /// is also an audio device): always, so nothing of the old route's output can linger. A category change or an
    /// override: only if the output changed. Anything else (a route configuration change, waking from sleep): only
    /// if the rate or channel count changed or the engine stopped, so a change that leaves the output as it was
    /// never cuts the notes.
    static func routeChangeNeedsRebuild(reason: UInt, rateChanged: Bool, channelsChanged: Bool, outputChanged: Bool, running: Bool) -> Bool {
        if rateChanged || channelsChanged || !running { return true }
        switch AVAudioSession.RouteChangeReason(rawValue: reason) {
        case .newDeviceAvailable, .oldDeviceUnavailable: return true
        case .categoryChange, .override: return outputChanged
        default: return false
        }
    }

    static func routeChangeName(_ reason: UInt) -> String {
        switch AVAudioSession.RouteChangeReason(rawValue: reason) {
        case .newDeviceAvailable: "newDeviceAvailable"
        case .oldDeviceUnavailable: "oldDeviceUnavailable"
        case .categoryChange: "categoryChange"
        case .override: "override"
        case .wakeFromSleep: "wakeFromSleep"
        case .noSuitableRouteForCategory: "noSuitableRouteForCategory"
        case .routeConfigurationChange: "routeConfigurationChange"
        default: "unknown(\(reason))"
        }
    }

    /// Restarts the output after an event. If that fails, or the graph was rebuilt eight times in two seconds (a
    /// storm of notifications), `tick` tries again later, waiting longer each time.
    @MainActor
    private func recover(_ why: String) {
        guard wanted, !interrupted else { return }
        let t = now()
        recentRebuilds.removeAll { t - $0 >= 2 }
        if recentRebuilds.count >= 8, let first = recentRebuilds.first {
            audioLog.error("audio rebuilt \(self.recentRebuilds.count) times in 2 s; \(why, privacy: .public) waits")
            deferRecovery(why, until: first + 2)
            return
        }
        if !ensureRunning(why) { deferRecovery(why) }
    }

    /// Without `until` the start failed: each failure in a row waits twice as long, 1 s up to 30 s.
    @MainActor
    private func deferRecovery(_ why: String, until: TimeInterval? = nil) {
        pendingRecovery = true
        if let until {
            nextRecovery = until
        } else {
            recoveryBackoff = min(Self.maxBackoff, max(Self.retryInterval, recoveryBackoff * 2))
            nextRecovery = now() + recoveryBackoff
        }
        audioLog.notice("audio recovery (\(why, privacy: .public)) retried in \(self.nextRecovery - self.now(), format: .fixed(precision: 1)) s")
    }

    /// Restarts by the watchdog, at most `watchdogLimit` a minute: an engine that dies again at once is not rebuilt
    /// every second forever.
    @MainActor
    private func watchdogRestart(_ why: String) {
        stale = true
        setActive(false)
        lastRendered = -1
        let t = now()
        watchdogRestarts.removeAll { t - $0 >= 60 }
        if watchdogRestarts.count >= Self.watchdogLimit, let first = watchdogRestarts.first {
            audioLog.error("audio \(why, privacy: .public) again; restarted \(Self.watchdogLimit) times this minute, waiting")
            deferRecovery(why, until: first + 60)
            return
        }
        watchdogRestarts.append(t)
        audioLog.error("audio \(why, privacy: .public); restarting")
        recover(why)
    }

    /// Once a second: pauses an idle engine, restarts one that stopped or stalled without telling, and retries a
    /// recovery that had to wait.
    @MainActor
    func tick() {
        guard wanted else { return }
        defer { pruneDownbeats() }
        let (active, idle, rendered) = mailbox.withLock { ($0.active, $0.idle, $0.framesRendered) }
        guard active else {
            lastRendered = -1
            if pendingRecovery && !interrupted && now() >= nextRecovery {
                pendingRecovery = false
                recover("deferred")
            }
            return
        }
        if !output.isRunning {
            watchdogRestart("engine stopped without notice")
            return
        }
        stalledTicks = rendered == lastRendered ? stalledTicks + 1 : 0
        lastRendered = rendered
        if stalledTicks >= 2 {
            stalledTicks = 0
            watchdogRestart("engine runs but renders nothing")
            return
        }
        // Headphones, Bluetooth and USB audio take a moment to wake from a paused stream, long enough to lose the
        // first notes, so only the device's own speaker is paused.
        guard idle && builtInRoute else { return }
        // Decided under the lock a post takes: a note posted from here on finds the output inactive and wakes it.
        let pause = mailbox.withLock { m -> Bool in
            guard m.idle else { return false }
            m.active = false
            return true
        }
        if pause {
            output.pause()
            lastRendered = -1
        }
    }

    @MainActor
    func status() -> Status {
        let m = mailbox.withLock { m -> Mailbox in
            let copy = m
            m.peak = 0
            return copy
        }
        return Status(wanted: wanted, active: m.active, running: output.isRunning, interrupted: interrupted, rate: m.rate,
                      framesRendered: m.framesRendered, peak: m.peak, rebuilds: rebuilds, droppedCommands: m.dropped)
    }

    // MARK: - Notes

    func noteOn(_ midi: Int, velocity: Int = 90, delayMs: Double = 0) {
        post(.start(makeVoice(midi, velocity, tag: 0), .delay(ms: delayMs)))
    }

    func noteOff(_ midi: Int, delayMs: Double = 0) {
        post(.release(midi: midi, tag: 0, .delay(ms: delayMs)))
    }

    /// Starts a note heard at `nanos` (host clock), or at once if that has passed.
    func noteOnAt(_ midi: Int, _ velocity: Int, _ nanos: Int64, tag: Int) {
        post(.start(makeVoice(midi, velocity, tag: tag), .host(nanos: nanos)))
    }

    func noteOffAt(_ midi: Int, _ nanos: Int64, tag: Int) {
        post(.release(midi: midi, tag: tag, .host(nanos: nanos)))
    }

    /// Silences every note started with `tag`, including scheduled ones that have not started.
    func cancel(_ tag: Int) { post(.cancel(tag: tag)) }

    func allNotesOff() { post(.allOff) }

    /// Plays `midis` for `durationMs`; with `stepMs` > 0 they play one after another.
    func play(_ midis: [Int], durationMs: Double, stepMs: Double = 0, velocity: Int = 90) {
        for (i, m) in midis.enumerated() {
            noteOn(m, velocity: velocity, delayMs: Double(i) * stepMs)
            noteOff(m, delayMs: Double(i) * stepMs + durationMs)
        }
    }

    /// The voice for a note, built here rather than on the render thread: picking samples allocates.
    private func makeVoice(_ midi: Int, _ velocity: Int, tag: Int) -> Voice {
        let rate = sampleRate
        guard let s = samples else {
            return Voice(kind: .synth, midi: midi, freq: Self.midiFreq(midi), gain: 0.28 * min(1, max(0.05, Float(velocity) / 127)),
                         tag: tag, releaseTau: Self.synthRelease, rate: rate)
        }
        let vel = min(1, max(0, Float(velocity) / 127))
        let loud = 0.12 + 0.88 * pow(vel, 1.6)
        let damped = midi < Self.undampedFrom
        // The dampers fall back on the strings: low strings ring on a little longer.
        var v = Voice(kind: .sampled, midi: midi, freq: 0, gain: loud * 0.9 * s.gain * Self.sampleLevel, tag: tag,
                      releaseTau: damped ? 0.06 + 0.22 * max(0, Double(72 - midi) / 51) : 0.8, rate: 0)
        v.cutoff = 1400 + 15000 * pow(Double(vel), 1.7)
        v.releaseHoldMs = damped ? 0 : 1500
        for p in s.pick(midi, vel, rate).prefix(2) {
            let part = SamplePart(pcm: p.zone.pcm.baseAddress, count: p.zone.pcm.count, step: p.step, gain: p.gain)
            if v.partCount == 0 { v.part0 = part } else { v.part1 = part }
            v.partCount += 1
        }
        v.retarget(rate)
        return v
    }

    // MARK: - Metronome

    /// `downbeat` overrides which beats are accented, for scores whose bars change length.
    func startMetronome(bpm: Double, beatsPerBar: Int, accent: Bool, downbeat: (@Sendable (Int64) -> Bool)? = nil) {
        // A tempo of 0, negative or NaN would make the beat length infinite or NaN, and the render thread trap.
        guard bpm.isFinite, bpm > 0 else {
            audioLog.error("metronome not started: bpm \(bpm)")
            return
        }
        let beatsPerBar = max(1, beatsPerBar)
        pruneDownbeats()
        let id = downbeatIds.withLock { $0 += 1; return $0 }
        var ref: Unmanaged<Downbeat>?
        if let downbeat {
            let box = Downbeat(id: id, downbeat)
            downbeats.withLock { $0.append(box) }
            ref = Unmanaged.passUnretained(box)
        }
        post(.startMetro(bpm: bpm, beatsPerBar: beatsPerBar, accent: accent, downbeat: ref, id: id))
    }

    func updateMetronome(bpm: Double, beatsPerBar: Int, accent: Bool) {
        guard bpm.isFinite, bpm > 0 else {
            audioLog.error("metronome not updated: bpm \(bpm)")
            return
        }
        let beatsPerBar = max(1, beatsPerBar)
        post(.updateMetro(bpm: bpm, beatsPerBar: beatsPerBar, accent: accent))
    }

    func stopMetronome() {
        // Cleared at once so callers stop reading beats before the render thread catches up.
        metroTiming.withLock { $0 = nil }
        post(.stopMetro)
    }

    /// Frees downbeat closures of metronomes the render thread has replaced.
    private func pruneDownbeats() {
        let started = mailbox.withLock { $0.metroStarted }
        downbeats.withLock { $0.removeAll { $0.id < started } }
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
        return c.nanos + Int64(((frame - Double(c.frame)) * 1e9 / Double(c.rate)).rounded())
    }

    /// The output frame heard at `nanos` (host clock).
    func frameAt(_ nanos: Int64) -> Double {
        guard let c = clock.withLock({ $0 }) else { return 0 }
        return Double(c.frame) + Double(nanos - c.nanos) * Double(c.rate) / 1e9
    }

    /// Queues `cmd` for the render thread: one slot written under the lock, nothing allocated. Wakes the output if
    /// it is not running (paused when idle, stopped by the system, or a start that failed and is tried again).
    private func post(_ cmd: Command) {
        let (accepted, wake) = mailbox.withLock { m -> (Bool, Bool) in
            m.idle = false
            let wake = !m.active && !m.wakeRequested
            if wake { m.wakeRequested = true }
            guard m.count < (cmd.isEssential ? Self.commandCapacity : Self.commandCapacity - Self.reservedSlots) else {
                m.dropped += 1
                return (false, wake)
            }
            ring[(m.head + m.count) % Self.commandCapacity] = cmd
            m.count += 1
            return (true, wake)
        }
        if !accepted { audioLog.error("audio command ring full; a command was dropped") }
        guard wake else { return }
        if Thread.isMainThread {
            MainActor.assumeIsolated { _ = ensureRunning("note", throttled: true) }
        } else {
            DispatchQueue.main.async { MainActor.assumeIsolated { _ = self.ensureRunning("note", throttled: true) } }
        }
    }

    // MARK: - Render thread

    // The render path loops with `while`: an unoptimised (Debug) build allocates for every step of a `for` over a
    // range, and the tests check the render thread allocates nothing in the build they run.
    private func render(_ ts: AudioTimeStamp, _ count: Int, _ abl: UnsafeMutableAudioBufferListPointer) {
        let r = state
        let wasIdle = r.pointee.idleFrames >= r.pointee.rate * 2
        var start = 0, n = 0, rate = 0, latency: Int64 = 0, reset = false
        mailbox.withLock { m in
            // The commands handed over last block are done: free their slots.
            m.head = (m.head + m.inFlight) % Self.commandCapacity
            m.count -= m.inFlight
            start = m.head
            n = m.count
            m.inFlight = n
            // Silent for two seconds up to the last block, and nothing new to do.
            if wasIdle && n == 0 { m.idle = true }
            rate = m.rate
            latency = m.latencyNanos
            reset = m.reset
            m.reset = false
            m.framesRendered = r.pointee.framesWritten
            m.peak = max(m.peak, r.pointee.peak)
            m.metroStarted = r.pointee.metroStarted
        }
        if reset {
            r.pointee.voiceCount = 0
            r.pointee.metro = nil
        }
        if rate != r.pointee.rate { switchRate(to: rate) }

        if ts.mFlags.rawValue & AudioTimeStampFlags.hostTimeValid.rawValue != 0 {
            let heard = HostClock.nanos(fromHost: ts.mHostTime) + latency
            if r.pointee.hasClock, heard - r.pointee.nextHeard > Self.gapNanos {
                r.pointee.framesWritten += Int64(Double(heard - r.pointee.nextHeard) * Double(rate) / 1e9)
            }
            let f = r.pointee.framesWritten
            r.pointee.hasClock = true
            r.pointee.clockFrame = f
            r.pointee.clockNanos = heard
            r.pointee.nextHeard = heard + Int64(count) * 1_000_000_000 / Int64(rate)
            clock.withLock { $0 = Clock(frame: f, nanos: heard, rate: rate) }
        }
        let blockStart = r.pointee.framesWritten
        var c = 0
        while c < n {
            run(ring[(start + c) % Self.commandCapacity], blockStart)
            c += 1
        }

        guard let data = abl[0].mData?.assumingMemoryBound(to: Float.self) else { return }
        let frames = min(count, Int(abl[0].mDataByteSize) / MemoryLayout<Float>.size)
        memset(data, 0, frames * MemoryLayout<Float>.size)
        let blockEnd = blockStart + Int64(frames)
        if r.pointee.metro != nil { scheduleClicks(blockStart, blockEnd) }

        let sr = Double(rate)
        var kept = 0
        var k = 0
        while k < r.pointee.voiceCount {
            defer { k += 1 }
            let v = voices + k
            var alive = true
            if v.pointee.start < blockEnd {
                let i0 = Int(max(blockStart, v.pointee.start) - blockStart)
                switch v.pointee.kind {
                case .sampled: alive = Self.renderSampled(v, data, i0, frames, blockStart, sr)
                case .synth: alive = Self.renderSynth(v, data, i0, frames, blockStart, sr)
                case .click: alive = Self.renderClick(v, data, i0, frames, blockStart, sr)
                }
            }
            if alive {
                if kept != k { voices[kept] = v.pointee }
                kept += 1
            }
        }
        r.pointee.voiceCount = kept

        var peak: Float = 0
        var i = 0
        while i < frames {
            let y = Self.softClip(data[i])
            data[i] = y
            if y > peak { peak = y } else if -y > peak { peak = -y }
            i += 1
        }
        // The source is mono; fill any other buffer the same.
        var b = 1
        while b < abl.count {
            if let other = abl[b].mData { memcpy(other, data, frames * MemoryLayout<Float>.size) }
            b += 1
        }
        r.pointee.peak = peak
        r.pointee.framesWritten = blockEnd
        if r.pointee.voiceCount == 0 && r.pointee.metro == nil {
            // Reported to `tick` at the start of the next block, under the lock taken there anyway.
            r.pointee.idleFrames += frames
        } else {
            r.pointee.idleFrames = 0
        }
    }

    /// The graph was rebuilt at another rate. The voices go (their output was cut, and their positions are in old
    /// frames); the metronome is rescaled about the current frame so its beats stay where they were.
    private func switchRate(to rate: Int) {
        let r = state
        let ratio = Double(rate) / Double(r.pointee.rate)
        let now = r.pointee.framesWritten
        r.pointee.rate = rate
        r.pointee.voiceCount = 0
        r.pointee.idleFrames = 0
        if var m = r.pointee.metro {
            m.anchorFrame = now + Int64((Double(m.anchorFrame - now) * ratio).rounded())
            m.framesPerBeat *= ratio
            r.pointee.metro = m
            publish(m)
        }
    }

    private func run(_ cmd: Command, _ now: Int64) {
        let r = state
        switch cmd {
        case .none:
            break
        case let .start(voice, when):
            var v = voice
            v.retarget(r.pointee.rate)
            let at = frame(when, now)
            releaseVoice(v.midi, at, v.tag)
            v.start = at
            if r.pointee.voiceCount == Self.voiceCapacity { removeFirstVoice() }
            voices[r.pointee.voiceCount] = v
            r.pointee.voiceCount += 1
            if r.pointee.voiceCount > Self.maxVoices { removeFirstVoice() }
        case let .release(midi, tag, when):
            releaseVoice(midi, frame(when, now), tag)
        case let .cancel(tag):
            var kept = 0
            var k = 0
            while k < r.pointee.voiceCount {
                let v = voices[k]
                k += 1
                if v.kind != .click && v.tag == tag && v.start > now { continue }
                voices[kept] = v
                kept += 1
            }
            r.pointee.voiceCount = kept
            k = 0
            while k < kept {
                if voices[k].kind != .click && voices[k].tag == tag { silence(k, now) }
                k += 1
            }
        case .allOff:
            var k = 0
            while k < r.pointee.voiceCount {
                if voices[k].kind != .click { silence(k, now) }
                k += 1
            }
        case let .startMetro(bpm, beatsPerBar, accent, downbeat, id):
            let fpb = Double(r.pointee.rate) * 60 / bpm
            // A short lead so the first click is not cut by the block boundary.
            let start = now + msToFrames(60)
            let m = Metro(bpm: bpm, beatsPerBar: beatsPerBar, accent: accent, anchorFrame: start, anchorBeat: 0, framesPerBeat: fpb, nextBeat: 0, downbeat: downbeat)
            r.pointee.metro = m
            r.pointee.metroStarted = id
            publish(m)
        case let .updateMetro(bpm, beatsPerBar, accent):
            guard var m = r.pointee.metro else { return }
            // Re-anchor at the next beat so the tempo changes without a jump.
            m.anchorFrame = beatFrame(m, m.nextBeat)
            m.anchorBeat = m.nextBeat
            m.bpm = bpm
            m.beatsPerBar = beatsPerBar
            m.accent = accent
            m.framesPerBeat = Double(r.pointee.rate) * 60 / bpm
            r.pointee.metro = m
            publish(m)
        case .stopMetro:
            r.pointee.metro = nil
            metroTiming.withLock { $0 = nil }
        }
    }

    private func publish(_ m: Metro) {
        metroTiming.withLock { $0 = MetronomeTiming(anchorFrame: m.anchorFrame, anchorBeat: m.anchorBeat, framesPerBeat: m.framesPerBeat, bpm: m.bpm, beatsPerBar: m.beatsPerBar) }
    }

    private func frame(_ when: When, _ now: Int64) -> Int64 {
        switch when {
        case let .delay(ms):
            return now + msToFrames(ms)
        case let .host(nanos):
            let r = state
            let f = r.pointee.hasClock ? Double(r.pointee.clockFrame) + Double(nanos - r.pointee.clockNanos) * Double(r.pointee.rate) / 1e9 : 0
            return max(now, Int64(f.rounded()))
        }
    }

    private func msToFrames(_ ms: Double) -> Int64 { Int64((ms * Double(state.pointee.rate) / 1000).rounded()) }

    private func beatFrame(_ m: Metro, _ beat: Int64) -> Int64 {
        m.anchorFrame + Int64((Double(beat - m.anchorBeat) * m.framesPerBeat).rounded())
    }

    private func scheduleClicks(_ blockStart: Int64, _ blockEnd: Int64) {
        let r = state
        guard var m = r.pointee.metro else { return }
        while true {
            let f = beatFrame(m, m.nextBeat)
            if f >= blockEnd { break }
            let isDown: Bool
            if let d = m.downbeat {
                let beat = m.nextBeat
                isDown = d._withUnsafeGuaranteedRef { $0.isDown(beat) }
            } else {
                isDown = floorMod(Int(m.nextBeat), m.beatsPerBar) == 0
            }
            let accent = m.accent && isDown
            if f >= blockStart {
                if r.pointee.voiceCount == Self.voiceCapacity { removeFirstVoice() }
                var v = Voice(kind: .click, midi: -1, freq: accent ? 1760 : 1175, gain: accent ? 0.55 : 0.35, tag: 0, releaseTau: Self.synthRelease, rate: r.pointee.rate)
                v.start = f
                voices[r.pointee.voiceCount] = v
                r.pointee.voiceCount += 1
            }
            m.nextBeat += 1
        }
        r.pointee.metro = m
    }

    private func removeFirstVoice() {
        let r = state
        let n = r.pointee.voiceCount
        guard n > 0 else { return }
        var k = 1
        while k < n {
            voices[k - 1] = voices[k]
            k += 1
        }
        r.pointee.voiceCount = n - 1
    }

    /// Stops a note quickly, undamped or not: the app's playback was stopped, not a key let go.
    private func silence(_ k: Int, _ now: Int64) {
        let v = voices + k
        v.pointee.release = min(v.pointee.release, now)
        v.pointee.releaseHold = 0
        v.pointee.releaseHoldMs = 0
        if Self.synthRelease < v.pointee.releaseTau {
            v.pointee.releaseTau = Self.synthRelease
            v.pointee.kRel = exp(-1 / Double(v.pointee.rate) / Self.synthRelease)
        }
    }

    private func releaseVoice(_ midi: Int, _ at: Int64, _ tag: Int) {
        var k = 0
        while k < state.pointee.voiceCount {
            let v = voices + k
            k += 1
            if v.pointee.kind != .click && v.pointee.tag == tag && v.pointee.midi == midi && v.pointee.release == .max && v.pointee.start <= at {
                v.pointee.release = at
            }
        }
    }

    // Linear up to the knee, then bends smoothly toward ±1, so a loud chord flattens instead of crackling.
    static func softClip(_ x: Float) -> Float {
        let a = abs(x)
        if a <= knee { return x }
        return (x < 0 ? -1 : 1) * (knee + (1 - knee) * tanh((a - knee) / (1 - knee)))
    }

    // The three voice kinds. Each adds the voice into `out` from index `i0` to `count` and returns false once it
    // is silent, at the sample where it falls silent. Envelopes are set exactly with `exp` at the first sample of
    // the block and multiplied by their per-sample factor after that, which matches `exp` of the elapsed time to
    // within rounding, without an `exp` per sample.

    /// The release factor at `frame`: 1 until `from`, then falling with time constant `tau`.
    private static func releaseAt(_ frame: Int64, _ from: Int64, _ tau: Double, _ sr: Double) -> Double {
        frame > from ? exp(-Double(frame - from) / sr / tau) : 1
    }

    private static func renderSampled(_ v: UnsafeMutablePointer<Voice>, _ out: UnsafeMutablePointer<Float>, _ i0: Int, _ count: Int, _ blockStart: Int64, _ sr: Double) -> Bool {
        var p0 = v.pointee.part0
        var p1 = v.pointee.part1
        let parts = v.pointee.partCount
        let gain = v.pointee.gain
        let lowpass = v.pointee.lowpass
        var lp1 = v.pointee.lp1
        var lp2 = v.pointee.lp2
        let relFrom = v.pointee.release == .max ? Int64.max : v.pointee.release &+ v.pointee.releaseHold
        let kRel = v.pointee.kRel
        var frame = blockStart + Int64(i0)
        var rel = releaseAt(frame, relFrom, v.pointee.releaseTau, sr)
        var alive = true
        var i = i0
        while i < count {
            if rel < 1e-4 {
                alive = false
                break
            }
            var x: Float = 0
            var playing = false
            if parts > 0 { take(&p0, &x, &playing) }
            if parts > 1 { take(&p1, &x, &playing) }
            if !playing {
                alive = false
                break
            }
            lp1 += lowpass * (x - lp1)
            lp2 += lowpass * (lp1 - lp2)
            out[i] += gain * Float(rel) * lp2 / 32768
            i += 1
            frame += 1
            if frame > relFrom { rel *= kRel }
        }
        v.pointee.part0 = p0
        v.pointee.part1 = p1
        v.pointee.lp1 = lp1
        v.pointee.lp2 = lp2
        return alive
    }

    @inline(__always)
    private static func take(_ p: inout SamplePart, _ x: inout Float, _ playing: inout Bool) {
        let i = Int(p.pos)
        guard i + 1 < p.count, let pcm = p.pcm else { return }
        let a = Float(pcm[i])
        x += p.gain * (a + Float(p.pos - Double(i)) * (Float(pcm[i + 1]) - a))
        p.pos += p.step
        playing = true
    }

    private static func renderSynth(_ v: UnsafeMutablePointer<Voice>, _ out: UnsafeMutablePointer<Float>, _ i0: Int, _ count: Int, _ blockStart: Int64, _ sr: Double) -> Bool {
        let start = v.pointee.start
        let gain = Double(v.pointee.gain)
        let freq = v.pointee.freq
        let relFrom = v.pointee.release
        let (kDecay, kH2, kH3, kH4, kRel) = (v.pointee.kDecay, v.pointee.kH2, v.pointee.kH3, v.pointee.kH4, v.pointee.kRel)
        var frame = blockStart + Int64(i0)
        let t0 = Double(frame - start) / sr
        var decay = exp(-t0 / v.pointee.decayTau)
        var h2 = exp(-t0 / 0.6)
        var h3 = exp(-t0 / 0.4)
        var h4 = exp(-t0 / 0.3)
        var rel = releaseAt(frame, relFrom, v.pointee.releaseTau, sr)
        var i = i0
        while i < count {
            let t = Double(frame - start) / sr
            let attack = min(1, t / 0.004)
            let env = attack * decay * rel
            if env < 1e-4 && t > 0.01 { return false }
            let w = 2 * .pi * freq * t
            // sin 2w, 3w and 4w from sin w and cos w.
            let s1 = sin(w)
            let c1 = cos(w)
            let s2 = 2 * s1 * c1
            let s3 = s1 * (3 - 4 * s1 * s1)
            let s4 = 2 * s2 * (1 - 2 * s1 * s1)
            let s = s1 + 0.45 * s2 * h2 + 0.22 * s3 * h3 + 0.1 * s4 * h4
            out[i] += Float(gain * env * s / 1.5)
            i += 1
            frame += 1
            decay *= kDecay
            h2 *= kH2
            h3 *= kH3
            h4 *= kH4
            if frame > relFrom { rel *= kRel }
        }
        return true
    }

    private static func renderClick(_ v: UnsafeMutablePointer<Voice>, _ out: UnsafeMutablePointer<Float>, _ i0: Int, _ count: Int, _ blockStart: Int64, _ sr: Double) -> Bool {
        let start = v.pointee.start
        let gain = Double(v.pointee.gain)
        let freq = v.pointee.freq
        let k = v.pointee.kClick
        var frame = blockStart + Int64(i0)
        var env = exp(-(Double(frame - start) / sr) / 0.008)
        var i = i0
        while i < count {
            let t = Double(frame - start) / sr
            if t > 0.04 { return false }
            out[i] += Float(gain * env * sin(2 * .pi * freq * t))
            i += 1
            frame += 1
            env *= k
        }
        return true
    }
}
