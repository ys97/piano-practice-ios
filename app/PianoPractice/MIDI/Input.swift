import Foundation
import Observation

enum InputSource: Sendable { case midi, screen }

enum InputEvent: Sendable, Equatable {
    case noteOn(midi: Int, velocity: Int, timeNanos: Int64, source: InputSource)
    case noteOff(midi: Int, timeNanos: Int64, source: InputSource)
    case pedal(down: Bool, timeNanos: Int64)

    var timeNanos: Int64 {
        switch self {
        case .noteOn(_, _, let t, _), .noteOff(_, let t, _), .pedal(_, let t): t
        }
    }
}

/// Merges MIDI and on-screen keys into one stream and tracks what sounds. Screens subscribe
/// while visible; events arrive on the main actor.
@MainActor
@Observable
final class InputHub {
    private(set) var sounding: Set<Int> = []
    private(set) var pedal = false
    @ObservationIgnored private var held = HeldNotes()
    @ObservationIgnored private var listeners: [UUID: (InputEvent) -> Void] = [:]

    func emit(_ e: InputEvent) {
        switch e {
        case .noteOn(let m, _, _, _): held.noteOn(m)
        case .noteOff(let m, _, _): held.noteOff(m)
        case .pedal(let down, _): held.sustain(down ? 127 : 0)
        }
        if sounding != held.sounding { sounding = held.sounding }
        if pedal != held.pedal { pedal = held.pedal }
        for l in listeners.values { l(e) }
    }

    func reset() {
        held.clear()
        sounding = []
        pedal = false
    }

    /// Calls `f` for every event until the returned token is cancelled.
    func subscribe(_ f: @escaping (InputEvent) -> Void) -> InputSubscription {
        let id = UUID()
        listeners[id] = f
        return InputSubscription { [weak self] in self?.listeners[id] = nil }
    }
}

@MainActor
final class InputSubscription {
    private var cancelFn: (() -> Void)?
    init(_ cancel: @escaping () -> Void) { cancelFn = cancel }
    func cancel() {
        cancelFn?()
        cancelFn = nil
    }
}
