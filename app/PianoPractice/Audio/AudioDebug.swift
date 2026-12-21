#if DEBUG
import Foundation

/// DEBUG builds only: shows `AudioEngine` recovering on a simulator, where no route ever changes.
///
/// - `PIANO_AUDIO_DEBUG=log` (environment) or `-audio-debug` (argument): logs the engine's state every second
///   (category Audio, "audio status …"): running, rate, frames rendered and the loudest sample since the last line.
/// - `PIANO_AUDIO_DEBUG=scenario` or `-audio-debug-scenario`: also plays a note every two seconds and, on the way,
///   sends the engine a configuration change to 44.1 kHz, an interruption, a media-services reset and a route
///   change, so the log shows it rebuilt, running and making sound after each.
@MainActor
enum AudioDebug {
    private static let mode: String? = {
        let p = ProcessInfo.processInfo
        if p.arguments.contains("-audio-debug-scenario") { return "scenario" }
        if p.arguments.contains("-audio-debug") { return "log" }
        return p.environment["PIANO_AUDIO_DEBUG"]
    }()
    private static var began = false

    static func started(_ audio: AudioEngine) {
        guard let mode, !began else { return }
        began = true
        audioLog.notice("audio debug: \(mode, privacy: .public)")
        Task { @MainActor [weak audio] in
            var t = 0
            while let audio {
                try? await Task.sleep(for: .seconds(1))
                t += 1
                let s = audio.status()
                audioLog.notice("audio status t=\(t) wanted=\(s.wanted) active=\(s.active) running=\(s.running) interrupted=\(s.interrupted) rate=\(s.rate) frames=\(s.framesRendered) peak=\(s.peak) rebuilds=\(s.rebuilds)")
                if mode == "scenario" { step(audio, t) }
            }
        }
    }

    private static func step(_ audio: AudioEngine, _ t: Int) {
        let cycle = t % 20
        if cycle % 2 == 1 {
            audioLog.notice("audio debug t=\(t): note")
            audio.noteOn(60, velocity: 100)
            audio.noteOff(60, delayMs: 600)
        }
        switch cycle {
        case 4:
            audioLog.notice("audio debug t=\(t): configuration change to 44100 Hz")
            audio.debugForcedRate = 44_100
            audio.handle(.configurationChange)
        case 8:
            audioLog.notice("audio debug t=\(t): interruption began")
            audio.handle(.interruptionBegan)
        case 10:
            audioLog.notice("audio debug t=\(t): interruption ended, should resume")
            audio.handle(.interruptionEnded(shouldResume: true))
        case 14:
            audioLog.notice("audio debug t=\(t): media services reset, back to the hardware rate")
            audio.debugForcedRate = nil
            audio.handle(.mediaServicesReset)
        case 18:
            audioLog.notice("audio debug t=\(t): route change")
            audio.handle(.routeChange(reason: 1))
        default:
            break
        }
    }
}
#endif
