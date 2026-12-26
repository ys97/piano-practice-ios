import Foundation
import Testing
@testable import PianoPractice

@MainActor
struct SettingsTests {
    /// 谱面大小 says when the score is drawn smaller than asked, and by how much; it says nothing otherwise.
    @Test func zoomNoteOnlyWhenTheScoreIsDrawnSmaller() {
        #expect(Settings.zoomNote(asked: 180, shown: nil) == nil)
        #expect(Settings.zoomNote(asked: 180, shown: 180) == nil)
        #expect(Settings.zoomNote(asked: 100, shown: 100) == nil)
        #expect(Settings.zoomNote(asked: 180, shown: 70) == "屏幕放不下 180% 的一整行谱，已自动缩小到 70%")
        #expect(Settings.zoomNote(asked: 100, shown: 90) == "屏幕放不下 100% 的一整行谱，已自动缩小到 90%")
    }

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
