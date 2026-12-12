import XCTest

/// Launches the app in test mode: settings and practice data in a store of the tests' own, emptied first
/// unless `keepData`, drill questions from a fixed seed, no sound, no MIDI devices.
@MainActor
func launchApp(tab: String? = nil, keepData: Bool = false) -> XCUIApplication {
    // The phone app is landscape only; an iPad follows the device.
    XCUIDevice.shared.orientation = .landscapeLeft
    let app = XCUIApplication()
    app.launchArguments = ["-uitest"] + (keepData ? [] : ["-uitest-reset"]) + (tab.map { ["-tab", $0] } ?? [])
    app.launch()
    return app
}

extension XCUIApplication {
    /// The element with this accessibility identifier, whatever its type.
    func element(_ id: String) -> XCUIElement {
        descendants(matching: .any).matching(identifier: id).firstMatch
    }

    /// The on-screen keys the page marks as the next notes to play.
    var hintedKeys: XCUIElementQuery {
        buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'key_' AND value CONTAINS '提示'"))
    }

    /// Keeps a picture of the screen in the test report.
    func keepScreenshot(_ name: String, in test: XCTestCase) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        test.add(shot)
    }
}

extension XCUIElement {
    var text: String { value as? String ?? "" }
}

/// Fails unless the element appears. The limits are generous: the first launch on a new simulator is slow,
/// and a wait that ends early costs nothing.
@MainActor
func require(_ e: XCUIElement, _ what: String, timeout: TimeInterval = 60, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertTrue(e.waitForExistence(timeout: timeout), "\(what) did not appear", file: file, line: line)
}

/// Polls until `condition` holds; fails with `what` when it never does.
@MainActor
func waitUntil(_ what: String, timeout: TimeInterval = 30, file: StaticString = #filePath, line: UInt = #line, _ condition: () -> Bool) {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition() {
        if Date() > deadline {
            XCTFail("timed out waiting until \(what)", file: file, line: line)
            return
        }
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
    }
}

/// Fails if the page's bar could not hold its items and pushed some into the system's 更多 menu.
/// The bar settles a moment after the page appears, so this watches for a short while.
@MainActor
func assertBarHoldsItsItems(_ app: XCUIApplication, _ page: String, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertFalse(app.buttons["TopOverflowBarButtonItem"].waitForExistence(timeout: 2), "the bar on \(page) pushed items into 更多", file: file, line: line)
    XCTAssertTrue(app.element("midi_status").isHittable, "MIDI status on \(page)", file: file, line: line)
    XCTAssertTrue(app.element("settings").isHittable, "设置 on \(page)", file: file, line: line)
}

/// Picks an option of a bar picker: segments where the bar is wide, a menu on a smaller phone.
@MainActor
func choose(_ option: String, in id: String, _ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
    let segments = app.segmentedControls[id]
    if segments.exists {
        segments.buttons[option].tap()
        waitUntil("\(option) is chosen", file: file, line: line) { segments.buttons[option].isSelected }
    } else {
        let menu = app.element(id)
        menu.tap()
        let item = app.buttons[option]
        require(item, "\(option) in the \(id) menu", timeout: 10, file: file, line: line)
        item.tap()
        waitUntil("\(option) is chosen", file: file, line: line) { menu.text == option }
    }
}

/// Waits for 跟弹 to show its score. The score is drawn by a web page; on a cold simulator that takes a while.
@MainActor
func waitForScore(_ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
    let feedback = app.element("feedback_line")
    waitUntil("the score has loaded", timeout: 120, file: file, line: line) { feedback.exists && feedback.label == "弹出光标处的音" }
}
