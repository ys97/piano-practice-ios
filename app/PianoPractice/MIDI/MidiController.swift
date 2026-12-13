import CoreMIDI
import Foundation
import Observation
import Synchronization
import os

private let midiLog = Logger(subsystem: "com.nimrc.piano", category: "MIDI")

/// The app's one clock, in nanoseconds of host time: the clock CoreMIDI stamps events with
/// and the audio render callback reports, so key presses compare directly with beats.
enum HostClock {
    private static let timebase: (numer: UInt64, denom: UInt64) = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return (UInt64(info.numer), UInt64(info.denom))
    }()

    static func now() -> Int64 { nanos(fromHost: mach_absolute_time()) }

    static func nanos(fromHost ticks: UInt64) -> Int64 { Int64(ticks * timebase.numer / timebase.denom) }

    static func host(fromNanos nanos: Int64) -> UInt64 { UInt64(max(0, nanos)) * timebase.denom / timebase.numer }
}

enum Transport: String, Sendable {
    case usb, bluetooth, virtual
    var zh: String {
        switch self {
        case .usb: "USB"
        case .bluetooth: "蓝牙"
        case .virtual: "虚拟"
        }
    }
}

struct DeviceSummary: Identifiable, Equatable, Sendable {
    let id: MIDIUniqueID
    let name: String
    /// What fits in the top bar: the product without the maker, e.g. "P-Series".
    let short: String
    let transport: Transport
    /// Sources that send to us: the keys.
    let outputs: Int
    /// Destinations we can send to: the keyboard's own sound.
    let inputs: Int
}

enum ConnectionStatus: Sendable { case noDevice, connecting, connected, lost }

struct MidiState: Equatable, Sendable {
    var supported = true
    var devices: [DeviceSummary] = []
    var connected: DeviceSummary?
    var status: ConnectionStatus = .noDevice
    /// The device that went away, while waiting for it to come back.
    var lost: String?
    var error: String?

    var canSend: Bool { (connected?.inputs ?? 0) > 0 }
}

/// Turns CoreMIDI's MIDI 1.0 Universal MIDI Packets back into the byte stream a keyboard
/// sends, then into messages through `MidiParser`. Every input (keyboard or test) goes through it.
struct MidiInput {
    private var parser = MidiParser()

    mutating func feed(words: some Sequence<UInt32>, _ out: (MidiMessage) -> Void) {
        for w in words {
            // Message type 2: MIDI 1.0 channel voice; the rest (utility, system, SysEx) the app ignores.
            guard w >> 28 == 0x2 else { continue }
            let status = UInt8((w >> 16) & 0xFF)
            let d1 = UInt8((w >> 8) & 0x7F)
            let d2 = UInt8(w & 0x7F)
            let kind = status & 0xF0
            parser.feed(kind == 0xC0 || kind == 0xD0 ? [status, d1] : [status, d1, d2], out)
        }
    }

    mutating func feed(bytes: [UInt8], _ out: (MidiMessage) -> Void) { parser.feed(bytes, out) }
}

/// `MidiInput` shared with CoreMIDI's receive thread.
final class LockedInput: Sendable {
    private let state = Mutex(MidiInput())
    func feed(words: some Sequence<UInt32>, _ out: (MidiMessage) -> Void) {
        state.withLock { $0.feed(words: words, out) }
    }
    func feed(bytes: [UInt8], _ out: (MidiMessage) -> Void) {
        state.withLock { $0.feed(bytes: bytes, out) }
    }
}

/// Finds MIDI keyboards through CoreMIDI, connects to one automatically, and reconnects when
/// one is plugged back in. Class-compliant USB keyboards need no driver or permission prompt.
@MainActor
@Observable
final class MidiController {
    private(set) var state = MidiState()

    @ObservationIgnored nonisolated private let onMessage: @Sendable (MidiMessage, Int64) -> Void
    @ObservationIgnored private var client = MIDIClientRef()
    @ObservationIgnored private var inPort = MIDIPortRef()
    @ObservationIgnored private var outPort = MIDIPortRef()
    @ObservationIgnored private var sources: [MIDIEndpointRef] = []
    @ObservationIgnored private var destination: MIDIEndpointRef?
    @ObservationIgnored private var started = false
    @ObservationIgnored nonisolated private let input = LockedInput()

    init(onMessage: @escaping @Sendable (MidiMessage, Int64) -> Void) {
        self.onMessage = onMessage
    }

    func start() {
        if started { return }
        if client == 0 && !createClient() {
            state.supported = false
            return
        }
        started = true
        refreshDevices()
        autoConnect()
    }

    func stop() {
        if !started { return }
        started = false
        close()
        state.connected = nil
        state.status = .noDevice
    }

    func connect(_ id: MIDIUniqueID) {
        guard let device = endpointsByDevice()[id] else { return }
        attach(id, device.sources, device.destinations)
    }

    /// Sends raw bytes to the keyboard. False when it has no MIDI in.
    @discardableResult
    nonisolated func send(_ bytes: [UInt8], port: MIDIPortRef, to dest: MIDIEndpointRef) -> Bool {
        guard bytes.count >= 2 else { return false }
        let word = (UInt32(0x2) << 28) | (UInt32(bytes[0]) << 16) | (UInt32(bytes[1]) << 8) | UInt32(bytes.count > 2 ? bytes[2] : 0)
        var list = MIDIEventList()
        let packet = MIDIEventListInit(&list, ._1_0)
        var w = word
        _ = MIDIEventListAdd(&list, MemoryLayout<MIDIEventList>.size, packet, 0, 1, &w)
        return MIDISendEventList(port, dest, &list) == noErr
    }

    /// Feeds MIDI 1.0 UMP words through the same parser and callback as a connected keyboard.
    nonisolated func inject(words: [UInt32], time: Int64 = HostClock.now()) {
        let deliver = onMessage
        input.feed(words: words) { deliver($0, time) }
    }

    /// Where `send` goes right now: nil when the keyboard has no MIDI in.
    var sendTarget: (MIDIPortRef, MIDIEndpointRef)? {
        guard let d = destination, state.canSend else { return nil }
        return (outPort, d)
    }

    // MARK: - Setup

    private func createClient() -> Bool {
        let changed: @Sendable () -> Void = { [weak self] in Task { @MainActor in self?.devicesChanged() } }
        guard MIDIClientCreateWithBlock("PianoPractice" as CFString, &client, Self.notifyBlock(changed)) == noErr,
              MIDIInputPortCreateWithProtocol(client, "in" as CFString, ._1_0, &inPort, Self.receiveBlock(input, onMessage)) == noErr
        else { return false }
        return MIDIOutputPortCreate(client, "out" as CFString, &outPort) == noErr
    }

    // CoreMIDI calls these on its own threads, so they are built outside the main actor.
    nonisolated private static func notifyBlock(_ changed: @escaping @Sendable () -> Void) -> MIDINotifyBlock {
        { note in
            let id = note.pointee.messageID
            if id == .msgSetupChanged || id == .msgObjectAdded || id == .msgObjectRemoved { changed() }
        }
    }

    nonisolated private static func receiveBlock(_ input: LockedInput, _ deliver: @escaping @Sendable (MidiMessage, Int64) -> Void) -> MIDIReceiveBlock {
        { list, _ in
            for packet in list.unsafeSequence() {
                let ticks = packet.pointee.timeStamp
                let time = ticks == 0 ? HostClock.now() : HostClock.nanos(fromHost: ticks)
                input.feed(words: packet.words()) { deliver($0, time) }
            }
        }
    }

    private func devicesChanged() {
        guard started else { return }
        refreshDevices()
        if let current = state.connected, !state.devices.contains(where: { $0.id == current.id }) {
            close()
            state.connected = nil
            state.status = .lost
            state.lost = current.name
            autoConnect()
        } else if state.connected == nil {
            autoConnect()
        }
    }

    private func autoConnect() {
        let candidates = state.devices.filter { $0.outputs > 0 && $0.name != "Network Session 1" }
        let rank: (Transport) -> Int = { $0 == .usb ? 0 : $0 == .bluetooth ? 1 : 2 }
        guard let best = candidates.min(by: { rank($0.transport) < rank($1.transport) }) else { return }
        connect(best.id)
    }

    private func attach(_ id: MIDIUniqueID, _ srcs: [MIDIEndpointRef], _ dests: [MIDIEndpointRef]) {
        close()
        guard let summary = state.devices.first(where: { $0.id == id }) else { return }
        state.status = .connecting
        state.error = nil
        guard !srcs.isEmpty else {
            state.status = .noDevice
            midiLog.warning("\(summary.name, privacy: .public) has no MIDI sources")
            state.error = "\(summary.name) 没有送出琴键信号，换一台试试。"
            return
        }
        for s in srcs where MIDIPortConnectSource(inPort, s, nil) == noErr { sources.append(s) }
        if sources.isEmpty {
            state.status = .noDevice
            midiLog.warning("could not connect to any source of \(summary.name, privacy: .public)")
            state.error = "连不上 \(summary.name)，拔掉再插上试试。"
            return
        }
        destination = dests.first
        state.connected = summary
        state.status = .connected
        state.lost = nil
    }

    private func close() {
        for s in sources { MIDIPortDisconnectSource(inPort, s) }
        sources = []
        destination = nil
    }

    private func refreshDevices() {
        let byDevice = endpointsByDevice()
        state.devices = byDevice.values.sorted { $0.order < $1.order }.map(\.summary)
        // Keep the connected entry current (e.g. a renamed device).
        if let c = state.connected, let fresh = state.devices.first(where: { $0.id == c.id }) { state.connected = fresh }
    }

    private struct Endpoints {
        var summary: DeviceSummary
        var sources: [MIDIEndpointRef]
        var destinations: [MIDIEndpointRef]
        var order: Int
    }

    /// Online sources and destinations grouped by the device that owns them; a virtual
    /// endpoint with no device is its own entry.
    private func endpointsByDevice() -> [MIDIUniqueID: Endpoints] {
        var out: [MIDIUniqueID: Endpoints] = [:]
        func add(_ e: MIDIEndpointRef, isSource: Bool, order: Int) {
            if intProp(e, kMIDIPropertyOffline) == 1 { return }
            var entity = MIDIEntityRef()
            var device = MIDIDeviceRef()
            let owner: MIDIObjectRef
            if MIDIEndpointGetEntity(e, &entity) == noErr, entity != 0, MIDIEntityGetDevice(entity, &device) == noErr, device != 0 {
                owner = device
            } else {
                owner = e
            }
            let id = intProp(owner, kMIDIPropertyUniqueID).map { MIDIUniqueID($0) } ?? MIDIUniqueID(bitPattern: owner)
            var entry = out[id] ?? Endpoints(summary: summarize(owner, id), sources: [], destinations: [], order: order)
            if isSource { entry.sources.append(e) } else { entry.destinations.append(e) }
            entry.summary = DeviceSummary(
                id: id, name: entry.summary.name, short: entry.summary.short, transport: entry.summary.transport,
                outputs: entry.sources.count, inputs: entry.destinations.count,
            )
            out[id] = entry
        }
        for i in 0..<MIDIGetNumberOfSources() { add(MIDIGetSource(i), isSource: true, order: i) }
        for i in 0..<MIDIGetNumberOfDestinations() { add(MIDIGetDestination(i), isSource: false, order: 10_000 + i) }
        return out
    }

    private func summarize(_ obj: MIDIObjectRef, _ id: MIDIUniqueID) -> DeviceSummary {
        let name = stringProp(obj, kMIDIPropertyDisplayName) ?? stringProp(obj, kMIDIPropertyName)
            ?? [stringProp(obj, kMIDIPropertyManufacturer), stringProp(obj, kMIDIPropertyModel)].compactMap { $0 }.joined(separator: " ")
        let full = name.isEmpty ? "MIDI 键盘" : name
        let model = stringProp(obj, kMIDIPropertyModel).flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }
        let driver = stringProp(obj, kMIDIPropertyDriverOwner) ?? ""
        let transport: Transport = driver.contains("USB") ? .usb : driver.contains("Bluetooth") ? .bluetooth : .virtual
        return DeviceSummary(id: id, name: full, short: model ?? full, transport: transport, outputs: 0, inputs: 0)
    }

    private func stringProp(_ obj: MIDIObjectRef, _ key: CFString) -> String? {
        var value: Unmanaged<CFString>?
        guard MIDIObjectGetStringProperty(obj, key, &value) == noErr, let v = value?.takeRetainedValue() else { return nil }
        return v as String
    }

    private func intProp(_ obj: MIDIObjectRef, _ key: CFString) -> Int32? {
        var value: Int32 = 0
        return MIDIObjectGetIntegerProperty(obj, key, &value) == noErr ? value : nil
    }
}
