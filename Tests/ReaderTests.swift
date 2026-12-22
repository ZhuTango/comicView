import XCTest

final class ReaderTests: XCTestCase {
    // SplitFixture contains a red/blue spread followed by a green portrait.
    @MainActor private func openSpread(continuous: Bool = false, rtl: Bool = false) throws -> XCUIApplication {
        let app = XCUIApplication()
        XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["-comicShelf", "-continuousReading", continuous ? "YES" : "NO", "-rightToLeft", rtl ? "YES" : "NO",
                               "-4D476E52-F149-4CB1-A140-B19505920C46", "0",
                               "-4D476E52-F149-4CB1-A140-B19505920C46.second", "0"]
        app.launch()
        let volume = app.buttons.matching(NSPredicate(format: "label CONTAINS 'SplitFixture'")).firstMatch
        try XCTSkipUnless(volume.waitForExistence(timeout: 5), "需要横图分屏样本")
        volume.tap()
        return app
    }

    @MainActor func testPortraitSpread() throws {
        let app = try openSpread()
        defer { XCUIDevice.shared.orientation = .portrait }
        func expectPage(_ name: String) {
            XCTAssertTrue(app.images[name].waitForExistence(timeout: 5), name)
            let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            shot.name = name
            shot.lifetime = .keepAlways
            add(shot)
        }
        expectPage("第 1 页 右半")
        let right = app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5))
        right.tap()
        expectPage("第 1 页 左半")
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(app.images["第 1 页"].waitForExistence(timeout: 5))
        XCTAssertGreaterThan(app.images["第 1 页"].frame.width, app.images["第 1 页"].frame.height)
        expectPage("第 1 页")
        XCUIDevice.shared.orientation = .portrait
        expectPage("第 1 页 左半")
        app.swipeLeft()
        expectPage("第 2 页")
        app.swipeRight()
        expectPage("第 1 页 左半")
    }

    @MainActor func testSpreadOrderSetting() throws {
        let app = try openSpread()
        XCTAssertTrue(app.images["第 1 页 右半"].waitForExistence(timeout: 5))
        showReaderControls(app)
        for (order, part) in [("先左后右", "左半"), ("先右后左", "右半")] {
            app.buttons["阅读设置"].tap()
            let option = app.buttons[order]
            XCTAssertTrue(option.waitForExistence(timeout: 3))
            option.tap()
            XCTAssertTrue(app.images["第 1 页 " + part].waitForExistence(timeout: 5))
        }
    }

    @MainActor func testSpreadShortcut() throws {
        let app = try openSpread()
        defer { XCUIDevice.shared.orientation = .portrait }
        showReaderControls(app)
        let button = app.buttons["spreadOrder"]
        XCTAssertTrue(button.isHittable)
        XCTAssertLessThan(button.frame.midX, app.buttons["hideReaderControls"].frame.minX)
        XCTAssertEqual(button.value as? String, "先右后左")
        button.tap()
        XCTAssertTrue(app.images["第 1 页 左半"].waitForExistence(timeout: 5))
        app.terminate()
        let reopened = try openSpread()
        XCTAssertTrue(reopened.images["第 1 页 左半"].waitForExistence(timeout: 5))
        showReaderControls(reopened)
        let shortcut = reopened.buttons["spreadOrder"]
        XCTAssertEqual(shortcut.value as? String, "先左后右")
        shortcut.tap()
        XCTAssertTrue(reopened.images["第 1 页 右半"].waitForExistence(timeout: 5))
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(reopened.buttons["hideReaderControls"].waitForExistence(timeout: 5))
        XCTAssertTrue(shortcut.waitForNonExistence(timeout: 5))
    }

    @MainActor func testReverseSpread() throws {
        let app = try openSpread(rtl: true)
        XCTAssertTrue(app.images["第 1 页 右半"].waitForExistence(timeout: 5))
        app.swipeRight()
        XCTAssertTrue(app.images["第 1 页 左半"].waitForExistence(timeout: 5))
    }

    @MainActor func testContinuousSpread() throws {
        let app = try openSpread(continuous: true)
        showReaderControls(app)
        let count = app.buttons["pageCount"]
        XCTAssertTrue(count.label.contains("右半"))
        // Two measured drags cross one row without inertial scrolling to the last page.
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25))
        for _ in 0..<2 {
            start.press(forDuration: 0.1, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.4)
        }
        XCTAssertTrue(count.label.contains("左半"), count.label)
    }

    @MainActor func testSeriesFolders() throws {
        let app = XCUIApplication()
        app.launchArguments.append("-comicShelf")
        app.launch()
        let pirate = app.buttons["series-海贼王"]
        let tenjo = app.buttons["series-天上天下"]
        try XCTSkipUnless(pirate.waitForExistence(timeout: 3) && tenjo.exists, "需要两部作品的文件夹样本")
        for (folder, expected, excluded) in [(pirate, "ROMANCE DAWN", "FIGHT 1–6"), (tenjo, "FIGHT 1–6", "ROMANCE DAWN")] {
            folder.tap()
            let book = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", expected)).firstMatch
            XCTAssertTrue(book.waitForExistence(timeout: 3))
            XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", excluded)).firstMatch.exists)
            book.tap()
            showReaderControls(app)
            XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "pageCount").firstMatch.waitForExistence(timeout: 3))
            app.buttons["书架"].tap()
            app.navigationBars.buttons.firstMatch.tap()
        }
    }

    @MainActor func testEdgeTurnsAndCenterControls() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-continuousReading", "NO", "-rightToLeft", "NO"]
        app.launchArguments.append("-comicShelf")
        app.launch()
        let volume = app.buttons.matching(NSPredicate(format: "label CONTAINS 'OP_Color_Volume02'")).firstMatch
        try XCTSkipUnless(volume.exists, "需要多页样本")
        volume.tap()
        showReaderControls(app)
        let counter = app.descendants(matching: .any).matching(identifier: "pageCount").firstMatch
        XCTAssertTrue(counter.waitForExistence(timeout: 4))
        let saved = try XCTUnwrap(Int(counter.label.components(separatedBy: " / ")[0]))
        func pageIs(_ n: Int) {
            let wait = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label BEGINSWITH %@", "\(n) / "), object: counter)
            XCTAssertEqual(XCTWaiter.wait(for: [wait], timeout: 4), .completed)
        }
        let center = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let right = app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5))
        right.tap()
        pageIs(saved+1)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.5)).tap()
        pageIs(saved)
        app.buttons["hideReaderControls"].tap()
        XCTAssertTrue(counter.waitForNonExistence(timeout: 3))
        right.tap()
        center.tap()
        XCTAssertTrue(counter.waitForExistence(timeout: 4))
        pageIs(saved+1)
        center.doubleTap()
        let zoomed = app.images["第 \(saved + 1) 页"]
        let zoom = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == '已放大'"), object: zoomed)
        XCTAssertEqual(XCTWaiter.wait(for: [zoom], timeout: 4), .completed)
        center.doubleTap()
        counter.tap()
        XCTAssertTrue(app.sliders["跳转页码"].waitForExistence(timeout: 3))
        app.buttons["jumpToPage"].tap()
        XCTAssertTrue(app.alerts["跳至指定页"].waitForExistence(timeout: 3))
        app.alerts.buttons["取消"].tap()
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "阅读控件"
        attachment.lifetime = .keepAlways
        add(attachment)
        app.buttons["书架"].tap()
    }

    @MainActor private func showReaderControls(_ app: XCUIApplication) {
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(app.buttons["书架"].waitForExistence(timeout: 5))
    }

    @MainActor func testImmersiveReadingAndForcedRotation() throws {
        let app = XCUIApplication()
        XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["-continuousReading", "NO"]
        app.launchArguments.append("-comicShelf")
        app.launch()
        let volume = app.buttons.matching(NSPredicate(format: "label CONTAINS 'OP_Color_Volume02'")).firstMatch
        try XCTSkipUnless(volume.exists, "需要多页样本")
        volume.tap()
        XCTAssertFalse(app.buttons["书架"].exists)
        XCTAssertFalse(app.sliders["跳转页码"].exists)
        showReaderControls(app)
        let counter = app.buttons["pageCount"]
        let before = counter.label
        XCTAssertFalse(app.sliders["跳转页码"].exists)
        app.buttons["强制横屏"].tap()
        XCTAssertTrue(app.buttons["切换到竖屏"].waitForExistence(timeout: 8))
        let rotated = app.buttons["切换到竖屏"].frame
        if app.frame.height > app.frame.width {
            XCTAssertGreaterThan(rotated.midX, app.frame.midX)
            XCTAssertGreaterThan(rotated.midY, app.frame.midY)
        }
        XCTAssertEqual(counter.label, before)
        let hide = app.buttons["hideReaderControls"]
        counter.tap()
        XCTAssertTrue(app.sliders["跳转页码"].waitForExistence(timeout: 3))
        XCTAssertEqual(hide.label, "全屏")
        XCTAssertGreaterThanOrEqual(min(hide.frame.width, hide.frame.height), 44)
        hide.coordinate(withNormalizedOffset: CGVector(dx: 0.82, dy: 0.5)).tap()
        XCTAssertTrue(hide.waitForNonExistence(timeout: 3))
        XCTAssertFalse(app.sliders["跳转页码"].exists)
        showReaderControls(app)
        XCTAssertEqual(counter.label, before)
        app.buttons["切换到竖屏"].tap()
        XCTAssertTrue(app.buttons["强制横屏"].waitForExistence(timeout: 8))
        XCTAssertEqual(counter.label, before)
        app.buttons["hideReaderControls"].tap()
        XCTAssertTrue(counter.waitForNonExistence(timeout: 3))
        showReaderControls(app)
        app.buttons["书架"].tap()
    }

    // On a prepared simulator, place the sample volumes in the app's Files folder.
    @MainActor func testImportedVolumeReading() throws {
        let app = XCUIApplication()
        app.launchArguments.append("-comicShelf")
        app.launch()
        let title = "OP_Color_Volume02_V3.1_HS"
        let volume = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", title)).firstMatch
        if !volume.exists {
            app.buttons["导入漫画"].tap()
            let incoming = app.buttons["导入已传入的文件"]
            try XCTSkipUnless(incoming.waitForExistence(timeout: 3), "请先通过文件共享传入漫画样本")
            incoming.tap()
            XCTAssertTrue(volume.waitForExistence(timeout: 250))
        }
        volume.tap()
        showReaderControls(app)
        let counter = app.descendants(matching: .any).matching(identifier: "pageCount").firstMatch
        XCTAssertTrue(counter.waitForExistence(timeout: 8))
        let before = counter.label
        counter.tap()
        app.buttons["下一页"].tap()
        counter.tap()
        XCTAssertNotEqual(counter.label, before)
        let afterButton = counter.label
        app.swipeLeft()
        XCTAssertNotEqual(counter.label, afterButton)
        let next = counter.label
        app.buttons["阅读设置"].tap()
        app.buttons["切换为上下滚动"].tap()
        XCTAssertEqual(counter.label, next)
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.80))
        for _ in 0..<4 where counter.label == next {
            start.press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.20)))
        }
        let changed = NSPredicate(format: "label != %@", next)
        expectation(for: changed, evaluatedWith: counter)
        waitForExpectations(timeout: 8)
        app.buttons["阅读设置"].tap()
        app.buttons["切换为左右翻页"].tap()
        let saved = counter.label
        app.buttons["书架"].tap()
        app.terminate()
        app.launchArguments.append("-comicShelf")
        app.launch()
        app.buttons.matching(NSPredicate(format: "label CONTAINS '继续阅读'")).firstMatch.tap()
        showReaderControls(app)
        XCTAssertEqual(counter.label, saved)
        app.buttons["书架"].tap()
    }
}

extension ReaderTests {
    @MainActor func testJumpToPageValidation() throws {
        let app = try openPagedReader(rightToLeft: false)
        let counter = app.buttons["pageCount"]
        let current = try XCTUnwrap(counter.label.components(separatedBy: " / ").first)
        counter.tap()
        XCTAssertTrue(app.buttons["jumpToPage"].waitForExistence(timeout: 3))
        let preview = XCTAttachment(screenshot: app.screenshot())
        preview.name = "阅读进度"
        preview.lifetime = .keepAlways
        add(preview)

        let alert = openJumpAlert(app)
        let field = alert.textFields.firstMatch
        XCTAssertEqual(field.placeholderValue, "当前第 \(current) 页")
        let value = field.value as? String ?? ""
        XCTAssertTrue(value.isEmpty || value == field.placeholderValue)
        let jump = alert.buttons["跳转"]
        XCTAssertFalse(jump.isEnabled)
        field.tap()
        field.typeText("0")
        XCTAssertFalse(jump.isEnabled)
        field.typeText(XCUIKeyboardKey.delete.rawValue + "2")
        XCTAssertTrue(jump.isEnabled)
        field.typeText(XCUIKeyboardKey.return.rawValue)
        XCTAssertTrue(alert.waitForNonExistence(timeout: 3))
        assertPage(2, in: app)
        app.buttons["书架"].tap()
    }

    @MainActor func testRightToLeftEdgeTurns() throws {
        let app = try openPagedReader(rightToLeft: true)
        app.buttons["pageCount"].tap()
        let alert = openJumpAlert(app)
        alert.textFields.firstMatch.tap()
        // Tap the on-screen keys without XCTest treating the app's alert as an interruption.
        let keys = app.keyboards.firstMatch.keys
        if keys["0"].exists && keys["delete"].exists && keys["2"].exists {
            func press(_ name: String) {
                let key = keys[name].frame
                app.coordinate(withNormalizedOffset: .zero)
                    .withOffset(CGVector(dx: key.midX, dy: key.midY)).tap()
            }
            press("0")
            XCTAssertFalse(alert.buttons["跳转"].isEnabled)
            press("delete")
            press("2")
        } else {
            alert.textFields.firstMatch.typeText("2")
        }
        let jump = alert.buttons["跳转"]
        XCTAssertTrue(jump.isEnabled)
        jump.tap()
        XCTAssertTrue(alert.waitForNonExistence(timeout: 3))
        assertPage(2, in: app)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.5)).tap()
        assertPage(3, in: app)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        assertPage(2, in: app)
        app.buttons["书架"].tap()
    }

    @MainActor private func openPagedReader(rightToLeft: Bool) throws -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-continuousReading", "NO", "-rightToLeft", rightToLeft ? "YES" : "NO"]
        app.launchArguments.append("-comicShelf")
        app.launch()
        let volume = app.buttons.matching(NSPredicate(format: "label CONTAINS 'OP_Color_Volume02'")).firstMatch
        try XCTSkipUnless(volume.waitForExistence(timeout: 3), "需要多页样本")
        volume.tap()
        showReaderControls(app)
        return app
    }

    @MainActor private func openJumpAlert(_ app: XCUIApplication) -> XCUIElement {
        app.buttons["jumpToPage"].tap()
        let alert = app.alerts["跳至指定页"]
        XCTAssertTrue(alert.waitForExistence(timeout: 3))
        return alert
    }

    @MainActor private func assertPage(_ number: Int, in app: XCUIApplication) {
        let matches = NSPredicate(format: "label BEGINSWITH %@", "\(number) / ")
        let page = XCTNSPredicateExpectation(predicate: matches, object: app.buttons["pageCount"])
        XCTAssertEqual(XCTWaiter.wait(for: [page], timeout: 4), .completed)
    }
}

extension ReaderTests {
    @MainActor func testSearchAcrossSeries() throws {
        let app = XCUIApplication()
        app.launchArguments.append("-comicShelf")
        app.launch()
        try XCTSkipUnless(app.buttons["series-天上天下"].waitForExistence(timeout: 4), "需要天上天下样本")
        app.buttons["搜索漫画"].tap()
        let search = app.textFields["shelfSearchField"]
        XCTAssertTrue(search.waitForExistence(timeout: 3))
        search.tap()
        search.typeText("fight")
        let match = app.buttons.matching(NSPredicate(format: "label CONTAINS 'FIGHT 1–6'")).firstMatch
        XCTAssertTrue(match.waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["series-海贼王"].exists)
        let results = XCTAttachment(screenshot: app.screenshot())
        results.name = "跨系列搜索"
        results.lifetime = .keepAlways
        add(results)
        match.tap()
        showReaderControls(app)
        app.buttons["书架"].tap()
        XCTAssertTrue(match.waitForExistence(timeout: 3))
        app.buttons["清空搜索"].tap()
        search.typeText("no-such-volume")
        XCTAssertTrue(app.staticTexts["没有找到漫画"].waitForExistence(timeout: 3))
        app.buttons["清除关键词"].tap()
        XCTAssertTrue(match.waitForExistence(timeout: 3))
        app.buttons["endSearch"].tap()
        XCTAssertTrue(app.buttons["series-海贼王"].waitForExistence(timeout: 3))
    }
}

extension ReaderTests {
    @MainActor func testLandscapeProgressAndResume() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-continuousReading", "NO", "-rightToLeft", "NO"]
        app.launchArguments.append("-comicShelf")
        app.launch()
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        try XCTSkipUnless(app.buttons["series-海贼王"].waitForExistence(timeout: 4), "需要海贼王样本")
        let shelf = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shelf.name = "横屏书架"
        shelf.lifetime = .keepAlways
        add(shelf)
        app.buttons["series-海贼王"].tap()
        let first = app.buttons.matching(NSPredicate(format: "label CONTAINS 'ROMANCE DAWN'")).firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 3))
        first.tap()
        showReaderControls(app)
        let count = app.buttons["pageCount"]
        count.tap()
        let slider = app.sliders["跳转页码"]
        XCTAssertTrue(slider.waitForExistence(timeout: 3))
        slider.adjust(toNormalizedSliderPosition: 0.5)
        // SwiftUI publishes the committed page after the slider releases its thumb.
        let midpoint = NSPredicate { element, _ in
            guard let count = element as? XCUIElement else { return false }
            let parts = count.label.components(separatedBy: " / ")
            guard parts.count == 2, let page = Double(parts[0]), let total = Double(parts[1]),
                  total > 1 else { return false }
            return abs((page - 1) / (total - 1) - 0.5) <= 0.12
        }
        let updated = XCTNSPredicateExpectation(predicate: midpoint, object: count)
        XCTAssertEqual(XCTWaiter.wait(for: [updated], timeout: 4), .completed)
        let current = count.label
        let page = try XCTUnwrap(Int(current.components(separatedBy: " / ").first ?? ""))
        let panel = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        panel.name = "横屏进度"
        panel.lifetime = .keepAlways
        add(panel)
        app.buttons["书架"].tap()
        let resume = app.buttons["resumeBook"]
        XCTAssertTrue(resume.waitForExistence(timeout: 4))
        XCTAssertTrue(resume.label.contains("第 \(page) 页"))
        resume.tap()
        showReaderControls(app)
        XCTAssertEqual(count.label, current)
        app.buttons["书架"].tap()
    }
}

extension ReaderTests {
    @MainActor func testNextVolumeAndReturn() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-continuousReading", "NO", "-rightToLeft", "NO"]
        app.launchArguments.append("-comicShelf")
        app.launch()
        let series = app.buttons["series-海贼王"]
        try XCTSkipUnless(series.waitForExistence(timeout: 4), "需要同系列样本")
        series.tap()
        func matching(_ title: String) -> XCUIElement {
            app.buttons.matching(NSPredicate(format: "label CONTAINS %@", title)).firstMatch
        }
        try XCTSkipUnless(matching("SUNRISE").waitForExistence(timeout: 3), "需要第二卷样本")
        matching("ROMANCE DAWN").tap()
        showReaderControls(app)
        let count = app.buttons["pageCount"]
        let total = try XCTUnwrap(Int(count.label.components(separatedBy: " / ").last ?? ""))
        count.tap()
        app.sliders["跳转页码"].adjust(toNormalizedSliderPosition: 1)
        assertPage(total, in: app)
        count.tap()
        let next = app.buttons["nextVolume"]
        XCTAssertTrue(next.waitForExistence(timeout: 3))
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "卷末接读"
        shot.lifetime = .keepAlways
        add(shot)
        next.tap()
        XCTAssertTrue(count.waitForNonExistence(timeout: 3))
        showReaderControls(app)
        let saved = count.label
        app.buttons["阅读设置"].tap()
        matching("上一卷 · 01 ROMANCE DAWN").tap()
        showReaderControls(app)
        assertPage(total, in: app)
        next.tap()
        showReaderControls(app)
        XCTAssertEqual(count.label, saved)
        app.buttons["书架"].tap()
        XCTAssertTrue(app.buttons["resumeBook"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons["resumeBook"].label.contains("SUNRISE"))
    }
}
