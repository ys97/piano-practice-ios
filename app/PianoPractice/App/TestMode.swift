import SwiftUI

/// UI-test mode, set by launch arguments. `-uitest` keeps settings and practice data in a store of the
/// tests' own, so a run never touches the real ones, and draws drill questions from a fixed seed. The app
/// also plays no sound and ignores MIDI devices then (see `AudioEngine.start`, `AppState.onForeground`).
/// `-uitest-reset` empties that store first.
enum TestMode {
    static let isOn = ProcessInfo.processInfo.arguments.contains("-uitest")

    private static let domains = ["settings", "sight_prefs", "interval_prefs", "metronome_prefs", "course_prefs"]
    private static let prefix = "uitest."

    // Runs once, before the first read.
    private static let prepared: Void = {
        guard isOn, ProcessInfo.processInfo.arguments.contains("-uitest-reset") else { return }
        for d in domains { UserDefaults.standard.removePersistentDomain(forName: prefix + d) }
        try? FileManager.default.removeItem(at: URL.applicationSupportDirectory.appending(path: "uitest"))
    }()

    /// The preferences domain `name`, or the tests' copy of it. "settings" is the app's own domain.
    static func defaults(_ name: String) -> UserDefaults {
        _ = prepared
        if isOn { return UserDefaults(suiteName: prefix + name)! }
        return name == "settings" ? .standard : UserDefaults(suiteName: name)!
    }

    /// Where practice records and course packs live.
    static var dataDir: URL {
        _ = prepared
        return isOn ? URL.applicationSupportDirectory.appending(path: "uitest") : URL.applicationSupportDirectory
    }

    /// The drills' source of questions.
    static func random() -> any RandomNumberGenerator {
        isOn ? SeededRandom(seed: 1) : SystemRandomNumberGenerator()
    }
}
