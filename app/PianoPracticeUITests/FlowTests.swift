import XCTest

/// The main flow of every page, with notes played on the on-screen keys.
final class FlowTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    // MARK: - 识谱

    @MainActor
    func testSightReadingAnswersAQuestion() {
        let app = launchApp(tab: "sight")
        let stats = app.element("sight_stats")
        require(stats, "识谱")
        XCTAssertTrue(stats.text.contains("✓ 正确 0"), stats.text)

        // 显示音名 marks the key to play.
        app.element("sight_hint").tap()
        let key = app.hintedKeys.firstMatch
        require(key, "the hinted key")
        XCTAssertEqual(app.hintedKeys.count, 1, "one note asked, one key hinted")
        app.keepScreenshot("sight-hint", in: self)
        key.tap()

        waitUntil("the answer counts") { stats.text.contains("✓ 正确 1") }
        let feedback = app.element("sight_feedback")
        XCTAssertTrue(feedback.label.hasPrefix("正确"), feedback.label)
        XCTAssertEqual(feedback.text, "正确")
        app.keepScreenshot("sight-answered", in: self)

        // 跳过 moves on without counting.
        app.element("sight_skip").tap()
        XCTAssertTrue(stats.text.contains("✓ 正确 1"), stats.text)
    }

    @MainActor
    func testSightReadingOptionsAndClef() {
        let app = launchApp(tab: "sight")
        require(app.element("sight_clef"), "the clef picker")
        let staff = app.otherElements.matching(NSPredicate(format: "label BEGINSWITH '五线谱'")).firstMatch
        require(staff, "the staff")
        let treble = staff.label
        choose("低音", in: "sight_clef", app)
        waitUntil("a bass-clef question replaces the treble one") { staff.label != treble }

        app.element("sight_options").tap()
        require(app.navigationBars["识谱选项"], "the options sheet")
        app.keepScreenshot("sheet-sight-options", in: self)
        app.element("sheet_done").tap()
        waitUntil("the sheet closes") { !app.navigationBars["识谱选项"].exists }
    }

    // MARK: - 跟弹

    @MainActor
    func testFollowABuiltInPiece() {
        let app = launchApp(tab: "score")
        let piece = app.element("score_piece")
        require(piece, "跟弹")

        piece.tap()
        let row = app.element("piece_ode-to-joy.musicxml")
        require(row, "欢乐颂 in the 曲目 sheet")
        app.keepScreenshot("sheet-pieces", in: self)
        row.tap()
        waitUntil("欢乐颂 is the piece") { piece.text == "欢乐颂" }
        app.element("sheet_done").tap()
        waitUntil("the 曲目 sheet closes") { !app.element("sheet_done").exists }

        waitForScore(app)
        let progress = app.element("score_progress")
        require(progress, "the progress readout")

        choose("右手", in: "score_hands", app)
        app.element("score_main").tap()
        XCTAssertTrue(progress.text.hasPrefix("第 1 小节"), progress.text)
        app.keepScreenshot("score-start", in: self)

        // 按足拍数 holds each step; tap is too short. Press long enough for a quarter at the slow tempo.
        var taps = 0
        while !progress.text.hasPrefix("第 2 小节") {
            XCTAssertLessThan(taps, 40, "the cursor never reached measure 2; progress: \(progress.text)")
            let key = app.hintedKeys.firstMatch
            require(key, "a hinted key", timeout: 10)
            key.press(forDuration: 1.2)
            taps += 1
        }
        XCTAssertNotEqual(app.element("feedback_line").text, "错误", "a hinted key was wrong")
        app.keepScreenshot("score-progress", in: self)

        app.element("score_options").tap()
        require(app.navigationBars["练习选项"], "the practice options sheet")
        app.keepScreenshot("sheet-score-options", in: self)
        app.element("sheet_done").tap()
        waitUntil("the sheet closes") { !app.navigationBars["练习选项"].exists }
    }

    /// 跟弹 is left while its score is still loading, and comes back to the score drawn.
    @MainActor
    func testScoreLoadsAfterLeavingWhileItLoads() {
        let app = launchApp()
        require(app.element("live_note_title"), "实时, the first page")
        app.element("tab_score").tap()
        let feedback = app.element("feedback_line")
        require(feedback, "跟弹")
        let loading = feedback.label == "正在加载乐谱…"
        app.element("tab_course").tap()
        require(app.element("course_continue"), "教程")
        XCTContext.runActivity(named: loading ? "Left 跟弹 while its score was loading" : "Left 跟弹 after its score had loaded") { _ in }
        // Time for the load to finish while the page is away.
        RunLoop.current.run(until: Date().addingTimeInterval(5))

        app.element("tab_score").tap()
        assertScoreIsDrawn(app)
        app.keepScreenshot("score-back-after-leaving-while-loading", in: self)
    }

    /// 跟弹 left after its score has loaded comes back to the score drawn, not to a blank page under the cursor.
    @MainActor
    func testScoreIsDrawnWhenThePageComesBack() {
        let app = launchApp(tab: "score")
        assertScoreIsDrawn(app)
        app.element("tab_course").tap()
        require(app.element("course_continue"), "教程")
        app.element("tab_score").tap()
        assertScoreIsDrawn(app)
        app.keepScreenshot("score-back", in: self)
    }

    // MARK: - 教程

    @MainActor
    func testCourseOpensALesson() {
        let app = launchApp(tab: "course")
        require(app.element("course_continue"), "教程")

        // The book: a tap on a segment, at its centre, chooses it.
        let book = app.segmentedControls["course_book"]
        require(book, "the book picker")
        XCTAssertTrue(book.buttons["拜厄"].isSelected)
        book.buttons["小汤1"].tap()
        waitUntil("小汤1 is chosen") { book.buttons["小汤1"].isSelected }
        app.keepScreenshot("course-book-thompson", in: self)
        book.buttons["小汤2"].tap()
        waitUntil("小汤2 is chosen") { book.buttons["小汤2"].isSelected }
        assertBarHoldsItsItems(app, "教程 with 小汤2")
        app.keepScreenshot("course-book-thompson2", in: self)
        let thompson2Lesson = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'course_entry_'")).firstMatch
        require(thompson2Lesson, "a 小汤2 lesson")
        let thompson2Name = thompson2Lesson.label
        thompson2Lesson.tap()
        let thompson2Piece = app.element("score_piece")
        require(thompson2Piece, "跟弹 with the 小汤2 lesson")
        XCTAssertTrue(thompson2Name.contains(thompson2Piece.text), "opened \(thompson2Piece.text), tapped \(thompson2Name)")
        waitForScore(app)
        app.keepScreenshot("course-lesson-thompson2", in: self)
        app.element("tab_course").tap()
        require(app.element("course_continue"), "教程 after the 小汤2 lesson")
        book.buttons["拜厄"].tap()
        waitUntil("拜厄 is chosen again") { book.buttons["拜厄"].isSelected }

        let lessons = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'course_entry_'"))
        require(lessons.firstMatch, "the lesson list")

        // 目录 lists the book's sections.
        app.element("course_jump").tap()
        let section = app.element("course_section_0")
        require(section, "the 目录 sheet")
        app.keepScreenshot("sheet-course-sections", in: self)
        section.tap()
        waitUntil("the 目录 sheet closes") { !section.exists }

        // A lesson opens in 跟弹.
        let lesson = lessons.firstMatch
        let name = lesson.label
        lesson.tap()
        let piece = app.element("score_piece")
        require(piece, "跟弹 with the lesson")
        XCTAssertTrue(app.element("tab_score").isSelected)
        XCTAssertFalse(piece.text.isEmpty)
        XCTAssertTrue(name.contains(piece.text), "opened \(piece.text), tapped \(name)")
        waitForScore(app)
        // A lesson's name is long; the bar still holds everything.
        assertBarHoldsItsItems(app, "跟弹 with a long piece name")
        app.keepScreenshot("course-lesson-open", in: self)

        // Back in 教程 the list is where it was left.
        app.element("tab_course").tap()
        require(app.element("course_continue"), "教程 again")
    }

    // MARK: - 音程

    @MainActor
    func testIntervalRound() throws {
        let app = launchApp(tab: "interval")
        let prompt = app.element("interval_prompt")
        require(prompt, "音程")
        let stats = app.element("interval_stats")
        XCTAssertTrue(stats.text.contains("✓ 正确 0"), stats.text)

        // 弹出第二个音, the first drill: the prompt names the root, the direction and the interval.
        choose("弹出第二个音", in: "interval_mode", app)
        let first = prompt.label
        let answer = try XCTUnwrap(secondNote(of: first), "cannot read the question: \(first)")
        let key = app.buttons["key_\(answer)"]
        require(key, "key \(answer) for \(first)", timeout: 10)
        key.tap()

        waitUntil("the answer counts") { stats.text.contains("✓ 正确 1") }
        let feedback = app.element("interval_feedback")
        XCTAssertTrue(feedback.label.hasPrefix("正确"), feedback.label)
        app.keepScreenshot("interval-answered", in: self)

        // 下一题 asks another one.
        let second = prompt.label
        app.element("interval_next").tap()
        waitUntil("a new question") { prompt.label != second }
        XCTAssertFalse(feedback.exists, "the last answer's feedback is cleared")
    }

    /// The key that answers "从 C5 上行弹一个 增四度".
    private func secondNote(of prompt: String) -> Int? {
        let names = ["小二度", "大二度", "小三度", "大三度", "纯四度", "增四度", "纯五度", "小六度", "大六度", "小七度", "大七度", "纯八度"]
        guard let m = prompt.wholeMatch(of: /从 ([A-G])(\d) (上行|下行)弹一个 (.+)/),
              let semitones = names.firstIndex(of: String(m.4)), let octave = Int(m.2) else { return nil }
        let pitchClass = ["C": 0, "D": 2, "E": 4, "F": 5, "G": 7, "A": 9, "B": 11][String(m.1)]!
        let root = 12 * (octave + 1) + pitchClass
        return m.3 == "上行" ? root + semitones + 1 : root - semitones - 1
    }

    // MARK: - 节拍器

    @MainActor
    func testMetronome() {
        let app = launchApp(tab: "metronome")
        let bpm = app.element("metronome_bpm")
        require(bpm, "节拍器")
        XCTAssertEqual(bpm.label, "80")

        XCTAssertEqual(app.element("metronome_tap").label, "打拍测速")

        // Tempo: a fine step, then a preset.
        app.element("metronome_step_1").tap()
        XCTAssertEqual(bpm.label, "81")
        app.element("metronome_preset_100").tap()
        XCTAssertEqual(bpm.label, "100")

        // Time signature.
        let signature = app.segmentedControls["metronome_signature"]
        signature.buttons["3/4"].tap()
        waitUntil("3/4 is chosen") { signature.buttons["3/4"].isSelected }
        XCTAssertTrue(app.element("metronome_meter").label.contains("3/4"))
        XCTAssertTrue(app.element("metronome_beats").text.contains("共 3 拍"), app.element("metronome_beats").text)

        // Start and stop.
        let toggle = app.element("metronome_toggle")
        XCTAssertEqual(toggle.label, "开始")
        toggle.tap()
        waitUntil("the metronome runs") { toggle.label == "停止" }
        waitUntil("the beats advance") { app.element("metronome_beats").text.hasPrefix("第 ") }
        app.keepScreenshot("metronome-running", in: self)
        toggle.tap()
        waitUntil("the metronome stops") { toggle.label == "开始" }

        app.element("metronome_options").tap()
        require(app.navigationBars["节拍器选项"], "the options sheet")
        app.element("sheet_done").tap()
        waitUntil("the sheet closes") { !app.navigationBars["节拍器选项"].exists }
    }

    // MARK: - 设置

    @MainActor
    func testSettingsSurviveARelaunch() {
        var app = launchApp()
        require(app.buttons["key_60"], "the on-screen keys")
        XCTAssertEqual(app.buttons["key_60"].label, "C4")

        app.element("settings").tap()
        var naming = app.segmentedControls["settings_naming"]
        require(naming, "the settings sheet")
        naming.buttons["do re mi"].tap()
        waitUntil("solfège names are chosen") { naming.buttons["do re mi"].isSelected }
        app.element("sheet_done").tap()
        waitUntil("the keys take the new names") { app.buttons["key_60"].label != "C4" }
        let name = app.buttons["key_60"].label

        // A new process, the same store.
        app.terminate()
        app = launchApp(keepData: true)
        require(app.buttons["key_60"], "the on-screen keys after the relaunch")
        XCTAssertEqual(app.buttons["key_60"].label, name)
        app.element("settings").tap()
        naming = app.segmentedControls["settings_naming"]
        require(naming, "the settings sheet after the relaunch")
        XCTAssertTrue(naming.buttons["do re mi"].isSelected, "the setting was not kept")
        app.element("sheet_done").tap()
    }
}
