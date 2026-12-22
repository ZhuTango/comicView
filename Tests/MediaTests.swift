import XCTest

@MainActor
final class MediaTests: XCTestCase {
    private func launch() -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-sampleMedia"]
        app.launch()
        return app
    }
    func shot(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }
    func testReadAndListen() throws {
        let app = launch()
        try XCTSkipUnless(app.buttons["work-秋日来信"].waitForExistence(timeout: 8), "先执行 scripts/media-fixtures")
        shot("首页")
        app.buttons["work-秋日来信"].tap()
        XCTAssertTrue(app.buttons["outline"].waitForExistence(timeout: 6))
        shot("读书")
        app.buttons["outline"].tap()
        XCTAssertTrue(app.buttons["第一章 远山"].waitForExistence(timeout: 5))
        app.buttons["第二章 归途"].tap()
        app.buttons["readAloud"].tap()
        XCTAssertTrue(app.buttons["toggleAudio"].waitForExistence(timeout: 6))
        shot("朗读")
        app.buttons["切换到阅读"].tap()
        XCTAssertTrue(app.buttons["closeText"].waitForExistence(timeout: 5))
        app.buttons["closeText"].tap()
        XCTAssertTrue(app.buttons["closeText"].waitForNonExistence(timeout: 5))
        app.buttons["关闭收听"].tap()
        app.buttons["work-山海行记"].tap()
        XCTAssertTrue(app.buttons["outline"].waitForExistence(timeout: 5))
        app.buttons["closeText"].tap()
        app.buttons["work-云端"].tap()
        XCTAssertTrue(app.buttons["closeText"].waitForExistence(timeout: 5))
        app.buttons["closeText"].tap()
    }
    func testAudioVideo() throws {
        let app = launch()
        try XCTSkipUnless(app.buttons["work-轻音"].waitForExistence(timeout: 6), "先执行 scripts/media-fixtures")
        app.buttons["work-轻音"].tap()
        XCTAssertTrue(app.buttons["toggleAudio"].waitForExistence(timeout: 6))
        app.buttons["toggleAudio"].tap()
        app.buttons["结束收听"].tap()
        app.buttons["work-光影"].tap()
        XCTAssertTrue(app.buttons["closeVideo"].waitForExistence(timeout: 5))
        sleep(2)
        XCTAssertFalse(app.staticTexts["未能播放"].exists)
        shot("视频")
        app.buttons["enterFullscreen"].tap()
        XCTAssertTrue(app.buttons["exitFullscreen"].waitForExistence(timeout: 2))
        XCTAssertFalse(app.buttons["closeVideo"].exists)
        XCTAssertTrue(app.buttons["exitFullscreen"].waitForNonExistence(timeout: 5))
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.4)).tap()
        app.buttons["exitFullscreen"].tap()
        XCTAssertTrue(app.staticTexts["videoPlaying"].waitForExistence(timeout: 3))
        app.buttons["closeVideo"].tap()
    }
    func testHorizontalReading() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-sampleMedia", "-horizontalText", "YES", "-spreadText", "YES"]
        app.launch()
        try XCTSkipUnless(app.buttons["work-山海行记"].waitForExistence(timeout: 8), "先执行 scripts/media-fixtures")
        app.buttons["work-山海行记"].tap()
        XCTAssertTrue(app.buttons["outline"].waitForExistence(timeout: 6))
        // Other reading tests can leave this fixture in chapter two.
        app.sliders.firstMatch.adjust(toNormalizedSliderPosition: 0)
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        let paragraph = app.staticTexts.matching(NSPredicate(format: "label CONTAINS '蜿蜒'")).firstMatch
        XCTAssertTrue(paragraph.waitForExistence(timeout: 8))
        shot("横屏阅读")
        app.swipeLeft()
        XCTAssertTrue(app.buttons["outline"].exists)
        app.buttons["closeText"].tap()
    }
    func testLargeBook() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-sampleMedia", "-horizontalText", "NO"]
        app.launch()
        let book = app.buttons["work-长篇样本"]
        try XCTSkipUnless(book.waitForExistence(timeout: 12), "需要 LARGE_BOOK=1 scripts/media-fixtures")
        continueAfterFailure = false
        book.tap()
        XCTAssertTrue(app.buttons["outline"].waitForExistence(timeout: 6))
        let slider = app.sliders.firstMatch
        XCTAssertTrue(slider.waitForExistence(timeout: 5))
        slider.adjust(toNormalizedSliderPosition: 0.5)
        let middle = NSPredicate(format: "label BEGINSWITH '路标2' OR label BEGINSWITH '路标3'")
        XCTAssertTrue(app.staticTexts.matching(middle).firstMatch.waitForExistence(timeout: 5))
        app.swipeUp()
        app.buttons["outline"].tap()
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 4))
        search.tap()
        search.typeText("59801")
        let match = NSPredicate(format: "label CONTAINS '59801'")
        let result = app.buttons.matching(match).firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 6))
        result.tap()
        let paragraph = app.staticTexts.matching(match).firstMatch
        XCTAssertTrue(paragraph.wait(for: \.isHittable, toEqual: true, timeout: 5))
        if !app.buttons["bookmark.fill"].exists { app.buttons["收藏段落"].tap() }
        app.buttons["closeText"].tap()
        book.tap()
        XCTAssertTrue(paragraph.wait(for: \.isHittable, toEqual: true, timeout: 5))
        app.buttons["bookmark.fill"].tap()
        XCTAssertTrue(result.waitForExistence(timeout: 4))
        result.tap()
        app.buttons["closeText"].tap()
        app.terminate()
        app.launchArguments = ["-sampleMedia", "-horizontalText", "YES"]
        app.launch()
        book.tap()
        XCTAssertTrue(paragraph.wait(for: \.isHittable, toEqual: true, timeout: 5))
        app.swipeLeft()
        XCTAssertTrue(paragraph.wait(for: \.isHittable, toEqual: false, timeout: 5))
        app.swipeRight()
        XCTAssertTrue(paragraph.wait(for: \.isHittable, toEqual: true, timeout: 5))
        app.buttons["closeText"].tap()
    }
    func testVerticalScrollResume() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-sampleMedia", "-horizontalText", "NO"]
        app.launch()
        let book = app.buttons["work-长篇样本"]
        try XCTSkipUnless(book.waitForExistence(timeout: 12), "需要 LARGE_BOOK=1 scripts/media-fixtures")
        book.tap()
        let slider = app.sliders.firstMatch
        XCTAssertTrue(slider.waitForExistence(timeout: 5))
        slider.adjust(toNormalizedSliderPosition: 0.5)

        func firstVisibleMarker() throws -> Int {
            let scroll = app.scrollViews.firstMatch
            XCTAssertTrue(scroll.waitForExistence(timeout: 5))
            let snapshot = try scroll.snapshot()
            // The lazy stack also exposes cached paragraphs above the viewport.
            var pending = [snapshot]
            var rows: [XCUIElementSnapshot] = []
            while let element = pending.popLast() {
                if element.label.hasPrefix("路标"), snapshot.frame.contains(element.frame) {
                    rows.append(element)
                }
                pending += element.children
            }
            let row = try XCTUnwrap(rows.min { $0.frame.minY < $1.frame.minY })
            return try XCTUnwrap(Int(row.label.dropFirst(2).prefix(5)))
        }

        let start = try firstVisibleMarker()
        XCTAssertTrue((20000..<40000).contains(start))
        let speed = XCUIGestureVelocity(rawValue: 5600)
        let options = XCTMeasureOptions()
        options.iterationCount = 2
        let metrics = [XCTOSSignpostMetric.scrollingAndDecelerationMetric, XCTCPUMetric(application: app)]
        measure(metrics: metrics, options: options) {
            app.swipeUp(velocity: speed)
        }
        let later = try firstVisibleMarker()
        XCTAssertGreaterThan(later, start)
        app.swipeDown(velocity: speed)
        let stopped = try firstVisibleMarker()
        XCTAssertLessThan(stopped, later)
        app.buttons["closeText"].tap()
        book.tap()
        XCTAssertLessThanOrEqual(abs(try firstVisibleMarker() - stopped), 3)
        app.buttons["closeText"].tap()
    }
    func testListeningHighlightsSentences() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-sampleMedia", "-narratorVoice", "女声 1", "-horizontalText", "NO"]
        app.launch()
        let book = app.buttons["work-山海行记"]
        try XCTSkipUnless(book.waitForExistence(timeout: 8), "先执行 scripts/media-fixtures")
        book.tap()
        XCTAssertTrue(app.buttons["outline"].waitForExistence(timeout: 6))
        app.buttons["outline"].tap()
        XCTAssertTrue(app.buttons["第一章 山谷"].waitForExistence(timeout: 5))
        app.buttons["第一章 山谷"].tap()
        app.buttons["readAloud"].tap()

        let text = app.tables["listeningText"]
        func verifyHighlight(_ sentence: String, _ name: String) {
            let match = NSPredicate(format: "identifier == 'spokenSentence' AND value == %@", sentence)
            XCTAssertTrue(text.staticTexts.matching(match).firstMatch.waitForExistence(timeout: 20))
            shot(name)
        }
        verifyHighlight("一条蜿蜒的小路穿过林间，通向远处的海岸。", "听书首句")
        verifyHighlight("微风吹过松树，溪流渐渐清晰。", "听书次句")
        app.buttons["toggleAudio"].tap()
        let neighbors = text.staticTexts.matching(identifier: "listeningParagraph")
        XCTAssertTrue(neighbors.element(boundBy: 1).isHittable)
        text.swipeUp()
        let follow = app.buttons["回到朗读位置"]
        XCTAssertTrue(follow.waitForExistence(timeout: 5))
        follow.tap()
        XCTAssertTrue(text.staticTexts["spokenSentence"].wait(for: \.isHittable, toEqual: true, timeout: 5))
        app.buttons["结束收听"].tap()
    }
    func testListeningLargeBook() throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        addTeardownBlock { @MainActor in XCUIDevice.shared.orientation = .portrait }
        let app = XCUIApplication()
        app.launchArguments = ["-sampleMedia", "-narratorVoice", "女声 1", "-horizontalText", "NO",
                               "-paper", "3", "-fontSize", "28", "-indent", "YES"]
        app.launch()
        let book = app.buttons["work-长篇样本"]
        try XCTSkipUnless(book.waitForExistence(timeout: 12), "需要 LARGE_BOOK=1 scripts/media-fixtures")
        book.tap()
        XCTAssertTrue(app.buttons["readAloud"].waitForExistence(timeout: 6))
        app.buttons["readAloud"].tap()
        let table = app.tables["listeningText"]
        XCTAssertTrue(table.waitForExistence(timeout: 6))
        let slider = app.sliders["朗读进度"]
        slider.adjust(toNormalizedSliderPosition: 0.5)
        let spoken = table.staticTexts["spokenSentence"]
        let middle = NSPredicate(format: "identifier == 'spokenSentence' AND (label BEGINSWITH '路标2' OR label BEGINSWITH '路标3')")
        XCTAssertTrue(table.staticTexts.matching(middle).firstMatch.waitForExistence(timeout: 45))
        app.buttons["toggleAudio"].tap()
        XCTAssertLessThan(app.frame.width, app.frame.height)
        XCTAssertTrue(spoken.wait(for: \.isHittable, toEqual: true, timeout: 5))
        shot("长篇听书")
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertGreaterThan(app.frame.width, app.frame.height)
        XCTAssertTrue(spoken.wait(for: \.isHittable, toEqual: true, timeout: 5))
        shot("横屏听书")
        slider.adjust(toNormalizedSliderPosition: 0.9)
        XCTAssertFalse(spoken.exists)
        app.buttons["toggleAudio"].tap()
        XCTAssertTrue(spoken.wait(for: \.isHittable, toEqual: true, timeout: 45))
        XCTAssertTrue(spoken.label.hasPrefix("路标5"))
        app.buttons["结束收听"].tap()
    }
    func testNeuralSpeech() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-sampleMedia"]
        app.launch()
        try XCTSkipUnless(app.buttons["work-山海行记"].waitForExistence(timeout: 8), "先执行 scripts/media-fixtures")
        app.buttons["work-山海行记"].tap()
        XCTAssertTrue(app.buttons["readAloud"].waitForExistence(timeout: 5))
        app.buttons["readAloud"].tap()
        XCTAssertTrue(app.staticTexts["neuralAudio"].waitForExistence(timeout: 45))
        shot("离线朗读")
        app.buttons["结束收听"].tap()
    }
    func testCinema() throws {
        let app = launch()
        app.buttons["go-影视"].tap()
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 8))
        field.tap()
        field.typeText("三体\n")
        let series = app.buttons["film-74543"]
        XCTAssertTrue(series.waitForExistence(timeout: 25))
        sleep(3)
        shot("搜索")
        series.tap()
        let first = app.buttons.matching(NSPredicate(format: "label CONTAINS '三体_01'")).firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 25))
        shot("选集")
        first.tap()
        XCTAssertTrue(app.secureTextFields.firstMatch.waitForExistence(timeout: 4))
    }
}

extension MediaTests {
    func testHiddenLibrary() throws {
        let app = launch()
        let titles = ["秋日来信", "光影"]
        func enterLibrary() {
            app.buttons["设置"].tap()
            let count = app.descendants(matching: .any)["comicCount"].firstMatch
            XCTAssertTrue(count.waitForExistence(timeout: 4))
            count.press(forDuration: 1.3)
            XCTAssertTrue(app.navigationBars["已隐藏"].waitForExistence(timeout: 4))
        }
        for title in titles {
            let card = app.buttons["work-" + title]
            try XCTSkipUnless(card.waitForExistence(timeout: 5), "需要 scripts/media-fixtures 示例")
            card.press(forDuration: 0.9)
            app.buttons["隐藏"].tap()
            XCTAssertTrue(card.waitForNonExistence(timeout: 4))
        }
        app.terminate()
        app.launch()
        XCTAssertTrue(app.buttons["设置"].waitForExistence(timeout: 5))
        for title in titles { XCTAssertFalse(app.buttons["work-" + title].exists) }
        enterLibrary()
        app.buttons["秋日来信"].tap()
        XCTAssertTrue(app.buttons["closeText"].waitForExistence(timeout: 5))
        app.buttons["closeText"].tap()
        app.buttons["光影"].tap()
        XCTAssertTrue(app.buttons["closeVideo"].waitForExistence(timeout: 5))
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 5))
        shot("隐藏视频切到后台")
        app.activate()
        XCTAssertTrue(app.buttons["设置"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["closeVideo"].exists)
        XCTAssertFalse(app.navigationBars["已隐藏"].exists)
        enterLibrary()
        for title in titles {
            app.buttons["restore-" + title].tap()
            app.buttons["确认取消隐藏"].tap()
        }
        app.buttons["完成"].tap()
        for title in titles { XCTAssertTrue(app.buttons["work-" + title].waitForExistence(timeout: 4)) }
    }
}
