import XCTest

final class PhoneWorkspaceTests: XCTestCase {
    func testFirstListenWaitsForExplicitStartAndSupportsSpeakerSelection() throws {
        #if DEBUG && targetEnvironment(simulator)
        continueAfterFailure = false
        let app = listeningApp()
        app.launch()
        let home = app.buttons["home.listen"]
        XCTAssertTrue(home.waitForExistence(timeout: 12))
        for removed in ["home.practice", "home.preparation", "home.manual"] {
            XCTAssertFalse(app.buttons[removed].exists)
        }
        home.tap()

        let start = app.buttons["listen.start"]
        let enroll = app.buttons["voiceSetup.enroll"]
        let stop = app.buttons["session.stop"]
        XCTAssertTrue(start.waitForExistence(timeout: 6))
        XCTAssertTrue(start.isEnabled)
        XCTAssertFalse(stop.exists)
        XCTAssertFalse(enroll.exists)
        start.tap()
        XCTAssertTrue(stop.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["session.manual"].exists)
        let me = app.buttons["listen.me"]
        me.tap()
        XCTAssertTrue(me.isSelected)
        app.buttons["session.back"].tap()

        app.terminate()
        app.launch()
        home.tap()
        XCTAssertTrue(start.waitForExistence(timeout: 6))
        XCTAssertFalse(stop.exists)
        start.tap()
        XCTAssertTrue(stop.waitForExistence(timeout: 8))
        XCTAssertFalse(enroll.exists)
        #else
        throw XCTSkip("使用模拟音频和独立的模拟器设置。")
        #endif
    }

    func testLiveTranscriptIsSavedOnBackAndCanBeResumed() throws {
        #if DEBUG && targetEnvironment(simulator)
        continueAfterFailure = false
        let app = listeningApp()
        let words = "Saved " + UUID().uuidString.prefix(8)
        app.launchEnvironment["SIDECUE_TEST_PARTIAL"] = words
        app.launch()
        app.buttons["home.listen"].tap()
        app.buttons["listen.start"].tap()
        let stop = app.buttons["session.stop"]
        XCTAssertTrue(stop.waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["session.attachments"].exists)
        let transcript = app.staticTexts[words].firstMatch
        XCTAssertFalse(transcript.exists)
        let toggle = app.buttons["session.toggleMine"]
        toggle.tap()
        XCTAssertTrue(transcript.waitForExistence(timeout: 5))
        toggle.tap()
        XCTAssertFalse(transcript.exists)
        app.buttons["session.back"].tap()

        let recent = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@",
                                                     "home.record.", words)).firstMatch
        XCTAssertTrue(recent.waitForExistence(timeout: 8))
        app.terminate()
        app.launch()
        app.buttons["home.history"].tap()
        let record = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@",
                                                     "history.record.", words)).firstMatch
        record.tap()
        XCTAssertTrue(app.staticTexts["会话回看"].waitForExistence(timeout: 6))
        XCTAssertTrue(transcript.exists)
        XCTAssertFalse(app.staticTexts["session.attachments"].exists)
        app.buttons["session.listen"].tap()
        XCTAssertFalse(stop.exists)
        app.buttons["listen.start"].tap()
        XCTAssertTrue(stop.waitForExistence(timeout: 8))
        XCTAssertFalse(transcript.exists)
        XCTAssertFalse(app.buttons["session.manual"].exists)
        app.buttons["session.back"].tap()
        XCTAssertTrue(recent.waitForExistence(timeout: 8))
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "home.record.")).count, 1)
        #else
        throw XCTSkip("使用模拟器测试转写收尾和会话继续。")
        #endif
    }

    private func listeningApp() -> XCUIApplication {
        let app = XCUIApplication()
        let id = UUID().uuidString
        app.launchArguments = ["-SideCueSyntheticListening"]
        app.launchEnvironment["SIDECUE_TEST_DEFAULTS_SUITE"] = "SideCueListen." + id
        app.launchEnvironment["SIDECUE_TEST_ARCHIVE_ID"] = id
        return app
    }
}
