import XCTest

@MainActor final class PlaybackTests: XCTestCase {
    func testQwenSpeech() throws {
        let app = XCUIApplication()
        continueAfterFailure = false
        app.launchArguments = ["-sampleMedia", "-narratorVoice", "Serena 女声", "-voiceFixture"]
        app.launch()
        XCTAssertTrue(app.buttons["work-山海行记"].waitForExistence(timeout: 12))
        app.buttons["work-山海行记"].tap()
        XCTAssertTrue(app.buttons["readAloud"].waitForExistence(timeout: 6))
        app.buttons["readAloud"].tap()
        let status = app.staticTexts["neuralAudio"]
        for (i, label) in ["Serena 女声 · 4bit", "Uncle Fu 男声 · 4bit", "Serena 女声 · 8bit", "Uncle Fu 男声 · 8bit"].enumerated() {
            if i > 0 {
                app.buttons["narratorVoice"].tap()
                app.buttons[label].tap()
            }
            XCTAssertTrue(status.waitForExistence(timeout: 240))
            XCTAssertTrue(status.label.contains(i < 2 ? "1.7B · 4bit" : "1.7B · 8bit"))
            XCTAssertTrue(status.label.contains(String(label.prefix(6))))
        }
        app.buttons["结束收听"].tap()
    }

    func testKokoroSpeech() throws {
        let app = XCUIApplication()
        continueAfterFailure = false
        app.launchArguments = ["-sampleMedia", "-narratorVoice", "女声 1", "-voiceFixture"]
        app.launch()
        try XCTSkipUnless(app.buttons["work-山海行记"].waitForExistence(timeout: 6), "需要朗读样本")
        app.buttons["work-山海行记"].tap()
        XCTAssertTrue(app.buttons["readAloud"].waitForExistence(timeout: 6))
        app.buttons["readAloud"].tap()
        let status = app.staticTexts["neuralAudio"]
        XCTAssertTrue(status.waitForExistence(timeout: 45))
        XCTAssertTrue(status.label.contains("Kokoro 1.1"))
        let selected = status.label
        let voices = ["女声 1", "女声 2", "男声 1", "男声 2"]
        for nextVoice in voices.filter({ !selected.contains($0) }) + voices.filter({ selected.contains($0) }) {
            app.buttons["narratorVoice"].tap()
            app.buttons[nextVoice].tap()
            XCTAssertTrue(status.waitForExistence(timeout: 35))
            XCTAssertTrue(status.label.contains(nextVoice))
        }
        for (voice, model) in [("柔和女声", "Fish Speech 1.5"), ("醇厚男声", "Fish Speech 1.5"), ("女声 1", "Kokoro 1.1")] {
            app.buttons["narratorVoice"].tap()
            app.buttons[voice].tap()
            XCTAssertTrue(status.waitForExistence(timeout: 100))
            XCTAssertTrue(status.label.contains(model) && status.label.contains(voice))
        }
        let toggle = app.buttons["toggleAudio"]
        toggle.tap()
        XCTAssertEqual(toggle.label, "播放")
        app.buttons["前进"].tap()
        toggle.tap()
        XCTAssertTrue(status.waitForExistence(timeout: 35))
        XCTAssertEqual(toggle.label, "暂停")
        app.buttons["后退"].tap()
        app.buttons["前进"].tap()
        XCTAssertTrue(status.waitForExistence(timeout: 35))
        app.buttons["结束收听"].tap()
    }
}

extension PlaybackTests {
    func testOnlineEpisode() throws {
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["CV_LIVE"] == "1" || CommandLine.arguments.contains("-live"),
            "需要设备上已登录的账号")
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        app.buttons["go-影视"].tap()
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.typeText("三体\n")
        let series = app.buttons["film-74543"]
        XCTAssertTrue(series.waitForExistence(timeout: 25))
        series.tap()
        let first = app.buttons.matching(NSPredicate(format: "label CONTAINS '三体_01'")).firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 25))
        first.tap()
        for _ in 0..<40 {
            if app.secureTextFields.firstMatch.exists {
                XCTFail("需要在 iPad 上登录")
                return
            }
            if app.buttons["closeVideo"].exists { break }
            if let text = app.staticTexts.allElementsBoundByIndex.map({ $0.label }).first(where: {
                $0.contains("无法获取") || $0.contains("未取得") || $0.contains("无效")
            }) {
                XCTFail(text)
                return
            }
            sleep(1)
        }
        XCTAssertTrue(app.buttons["closeVideo"].exists)
        XCTAssertTrue(app.staticTexts["videoPlaying"].waitForExistence(timeout: 45))
        app.buttons["closeVideo"].tap()
    }
}

extension PlaybackTests {
    func testMatroskaPlayback() async throws {
        let health = URLRequest(url: URL(string: "http://127.0.0.1:38178/health")!, timeoutInterval: 2)
        let result = try? await URLSession.shared.data(for: health)
        try XCTSkipUnless((result?.1 as? HTTPURLResponse)?.statusCode == 204, "请先运行 scripts/playback-fixture")
        let app = XCUIApplication()
        app.launchArguments = ["-fixturePlayback", "-mkv"]
        app.launch()
        continueAfterFailure = false
        XCTAssertTrue(app.staticTexts["videoPlaying"].waitForExistence(timeout: 25))
        XCTAssertTrue(app.staticTexts["兼容播放"].exists)
        app.buttons["暂停"].tap()
        app.buttons["播放"].tap()
        app.buttons["enterFullscreen"].tap()
        XCTAssertTrue(app.buttons["exitFullscreen"].waitForNonExistence(timeout: 6))
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.4)).tap()
        app.buttons["exitFullscreen"].tap()
        XCTAssertTrue(app.staticTexts["videoPlaying"].waitForExistence(timeout: 3))
        app.buttons["closeVideo"].tap()
        XCTAssertTrue(app.buttons["closeVideo"].waitForNonExistence(timeout: 6))
    }
    func testRangePlayback() async throws {
        try await playFixture(cache: false)
    }
    func testCachedPlayback() async throws {
        try await playFixture(cache: true)
    }
    func testRouteToggle() async throws {
        let health = URLRequest(url: URL(string: "http://127.0.0.1:38178/health")!, timeoutInterval: 2)
        let result = try? await URLSession.shared.data(for: health)
        let response = result?.1 as? HTTPURLResponse
        try XCTSkipUnless(
            response?.statusCode == 204 && response?.value(forHTTPHeaderField: "X-Fixture-Reject-Cache") == nil,
            "请运行正常播放测试服务")
        let app = XCUIApplication()
        app.launchArguments = ["-fixturePlayback"]
        app.launch()
        continueAfterFailure = false
        let route = app.buttons["playbackRoute"]
        XCTAssertTrue(app.staticTexts["videoPlaying"].waitForExistence(timeout: 20))
        let original = route.label
        for target in [original == "直连" ? "缓存加速" : "直连", original] {
            route.tap()
            let toggle = app.descendants(matching: .any).matching(NSPredicate(format: "label == '本机缓存加速'"))
                .firstMatch
            XCTAssertTrue(toggle.waitForExistence(timeout: 5))
            toggle.tap()
            XCTAssertTrue(app.staticTexts["videoPlaying"].waitForExistence(timeout: 20))
            XCTAssertEqual(route.label, target)
        }
        app.buttons["closeVideo"].tap()
    }
    private func playFixture(cache: Bool) async throws {
        let health = URLRequest(url: URL(string: "http://127.0.0.1:38178/health")!, timeoutInterval: 2)
        let result = try? await URLSession.shared.data(for: health)
        try XCTSkipUnless((result?.1 as? HTTPURLResponse)?.statusCode == 204, "请先运行 scripts/playback-fixture")
        let app = XCUIApplication()
        app.launchArguments = ["-fixturePlayback", "-onlineVideoCache", cache ? "YES" : "NO"]
        app.launch()
        XCTAssertTrue(app.buttons["closeVideo"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["videoPlaying"].waitForExistence(timeout: 15))
        XCTAssertFalse(app.staticTexts["未能播放"].exists)
        let route = app.buttons["playbackRoute"]
        XCTAssertTrue(route.exists)
        let rejected = (result?.1 as? HTTPURLResponse)?.value(forHTTPHeaderField: "X-Fixture-Reject-Cache") == "1"
        XCTAssertEqual(route.label, cache && !rejected ? "缓存加速" : "直连")
        app.buttons["closeVideo"].tap()
    }
}

#if targetEnvironment(simulator)
    extension PlaybackTests {
        func testCloudOptIn() throws {
            let app = XCUIApplication()
            app.launchArguments = ["-previewCloud"]
            app.launch()
            continueAfterFailure = false
            XCTAssertTrue(app.staticTexts["授权预览"].waitForExistence(timeout: 12))
            app.buttons["阿里云盘授权"].tap()
            let consent = app.switches["cloudConsent"]
            XCTAssertTrue(consent.waitForExistence(timeout: 6))
            XCTAssertFalse(app.buttons["cloudIssue"].exists)
            XCTAssertFalse(app.images["cloudQR"].exists)
            consent.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5)).withOffset(CGVector(dx: -28, dy: 0))
                .tap()
            let issue = app.buttons["cloudIssue"]
            XCTAssertTrue(issue.waitForExistence(timeout: 5))
            XCTAssertFalse(app.buttons["cloudSubmit"].exists)
            issue.tap()
            XCTAssertTrue(app.images["cloudQR"].waitForExistence(timeout: 25))
            XCTAssertTrue(app.buttons["cloudSubmit"].exists)
            consent.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5)).withOffset(CGVector(dx: -28, dy: 0))
                .tap()
            XCTAssertTrue(app.images["cloudQR"].waitForNonExistence(timeout: 5))
            XCTAssertFalse(app.buttons["cloudSubmit"].exists)
        }
    }
#endif
