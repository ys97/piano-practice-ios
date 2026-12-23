import Foundation
import Testing
@testable import PianoPractice

@MainActor
struct SettingsTests {
    @Test func teacherTogglesDefaultOffAndIgnoreOldKeys() {
        let suite = "settings-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.set(true, forKey: "showTeacher")
        defaults.set(false, forKey: "teacherMuted")
        defaults.set(55, forKey: "teacherVolume")
        let state = AppState(defaults: defaults, dataDir: tempDir(), loadSamples: false)
        #expect(state.settings.teacherShown == false)
        #expect(state.settings.teacherSound == false)
        #expect(state.settings.teacherVolume == 55)
        #expect(state.settings.mix.teacher == 0)
    }

    @Test func newTeacherKeysRoundTripAndKeepVolume() {
        let suite = "settings-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let first = AppState(defaults: defaults, dataDir: tempDir(), loadSamples: false)
        first.updateSettings {
            $0.teacherShown = true
            $0.teacherSound = true
            $0.teacherVolume = 40
        }
        #expect(defaults.object(forKey: "teacherShown") as? Bool == true)
        #expect(defaults.object(forKey: "teacherSound") as? Bool == true)
        #expect(defaults.integer(forKey: "teacherVolume") == 40)
        let again = AppState(defaults: defaults, dataDir: tempDir(), loadSamples: false)
        #expect(again.settings.teacherShown)
        #expect(again.settings.teacherSound)
        #expect(again.settings.teacherVolume == 40)
        #expect(abs(again.settings.mix.teacher - 0.4) < 1e-6)
        again.updateSettings { $0.teacherSound = false }
        #expect(again.settings.mix.teacher == 0)
        #expect(again.settings.teacherVolume == 40)
    }

    @Test func holdFullBeatsDefaultsOnAndIgnoresTheOldKey() {
        let suite = "settings-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.set(false, forKey: "checkDuration")
        let state = AppState(defaults: defaults, dataDir: tempDir(), loadSamples: false)
        #expect(state.settings.checkDuration == true)
        state.updateSettings { $0.checkDuration = false }
        #expect(defaults.object(forKey: "holdFullBeats") as? Bool == false)
        #expect(defaults.object(forKey: "checkDuration") as? Bool == false)
        let again = AppState(defaults: defaults, dataDir: tempDir(), loadSamples: false)
        #expect(again.settings.checkDuration == false)
    }
}
