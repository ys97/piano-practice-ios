import XCTest

/// 设置 → 意见反馈 opens AirFeedback's form. The tests never send: a sent report would reach the app's owner.
final class FeedbackTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testFeedbackFormOpensAndCancels() {
        let app = launchApp()
        let settings = app.element("settings")
        require(settings, "设置")
        settings.tap()
        require(app.navigationBars["设置"], "the settings sheet")

        // 关于 is the last section, below the sheet's fold; the form only builds rows as they scroll in.
        let row = app.element("settings_feedback")
        let form = app.collectionViews.firstMatch
        var swipes = 0
        while !(row.exists && row.isHittable) && swipes < 12 {
            if form.exists { form.swipeUp() } else { app.swipeUp() }
            swipes += 1
        }
        require(row, "意见反馈 in 关于", timeout: 5)
        row.tap()

        require(app.navigationBars["意见反馈"], "the feedback form")
        XCTAssertTrue(app.element("feedback_message").exists, "the message field")
        let send = app.element("feedback_send")
        XCTAssertTrue(send.exists, "发送")
        XCTAssertFalse(send.isEnabled, "发送 waits for a message or a screenshot")
        XCTAssertTrue(app.element("feedback_photos").exists, "添加截图")
        app.keepScreenshot("sheet-feedback", in: self)

        app.element("feedback_cancel").tap()
        waitUntil("the form closes") { !app.navigationBars["意见反馈"].exists }
        require(app.navigationBars["设置"], "the settings sheet, under the form")
        app.element("sheet_done").tap()
        waitUntil("the settings sheet closes") { !app.navigationBars["设置"].exists }
    }
}
