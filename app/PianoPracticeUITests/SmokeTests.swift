import XCTest

/// The short pass: the app starts, every page opens, the shared sheets open. Runs on iPhone and on iPad.
final class SmokeTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    /// Each page with something only it shows.
    private let pages = [
        ("live", "live_note_title"), ("sight", "sight_feedback"), ("score", "score_piece"),
        ("course", "course_continue"), ("interval", "interval_prompt"), ("metronome", "metronome_bpm"),
    ]

    @MainActor
    func testEveryPageOpens() {
        let app = launchApp()
        require(app.element("live_note_title"), "实时, the first page")
        // Nothing played yet: the big "--" is read as words.
        XCTAssertEqual(app.element("live_note_title").label, "还没弹")
        for (tab, marker) in pages {
            let item = app.element("tab_\(tab)")
            require(item, "the rail's \(tab) item")
            item.tap()
            require(app.element(marker), "the \(tab) page")
            XCTAssertTrue(item.isSelected, "\(tab) is marked as the current page")
            if tab == "score" { waitForScore(app) }
            assertBarHoldsItsItems(app, tab)
            app.keepScreenshot("page-\(tab)", in: self)
        }
    }

    /// VoiceOver can name every control on every page, and their traits fit what they do.
    @MainActor
    func testEveryPageDescribesItsControls() throws {
        let app = launchApp()
        require(app.element("live_note_title"), "实时, the first page")
        for (tab, marker) in pages {
            app.element("tab_\(tab)").tap()
            require(app.element(marker), "the \(tab) page")
            if tab == "score" { waitForScore(app) }
            try app.performAccessibilityAudit(for: [.sufficientElementDescription, .trait, .elementDetection])
        }
    }

    @MainActor
    func testMidiDevicesSheetOpens() {
        let app = launchApp()
        let status = app.element("midi_status")
        require(status, "MIDI status")
        status.tap()
        require(app.navigationBars["MIDI 设备"], "the MIDI devices sheet")
        XCTAssertTrue(app.element("devices_bluetooth").exists, "the Bluetooth MIDI row")
        app.keepScreenshot("sheet-devices", in: self)
        app.element("sheet_done").tap()
        waitUntil("the sheet closes") { !app.navigationBars["MIDI 设备"].exists }
    }

    @MainActor
    func testSettingsSheetOpens() {
        let app = launchApp()
        let settings = app.element("settings")
        require(settings, "设置")
        settings.tap()
        require(app.navigationBars["设置"], "the settings sheet")
        XCTAssertTrue(app.element("settings_naming").exists, "the note-naming setting")
        app.keepScreenshot("sheet-settings", in: self)
        app.element("sheet_done").tap()
        waitUntil("the sheet closes") { !app.navigationBars["设置"].exists }
    }
}
