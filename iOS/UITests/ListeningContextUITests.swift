import XCTest

final class ListeningContextUITests: XCTestCase {
    func testCancelledBackgroundDoesNotCreateARecordAndStartedBackgroundSurvivesRelaunch() throws {
        #if DEBUG && targetEnvironment(simulator)
        continueAfterFailure = false
        let app = XCUIApplication()
        let id = UUID().uuidString
        let words = "Listening now"
        let background = "Review partition leadership."
        app.launchEnvironment["SIDECUE_TEST_DEFAULTS_SUITE"] = "SideCueContext." + id
        app.launchEnvironment["SIDECUE_TEST_ARCHIVE_ID"] = id
        app.launchEnvironment["SIDECUE_TEST_PARTIAL"] = words
        app.launchArguments = ["-SideCueSyntheticListening"]
        app.launch()

        let home = app.buttons["home.listen"]
        let field = app.descendants(matching: .any).matching(identifier: "prep.background").firstMatch
        let start = app.buttons["listen.start"]
        let cancel = app.buttons["listen.cancel"]
        home.tap()
        app.buttons["prep.import"].tap()
        let dismissPicker = app.otherElements["Browse View (Picker)"].buttons.matching(
            NSPredicate(format: "label IN %@", ["Cancel", "取消", "Close", "关闭"])
        ).firstMatch
        XCTAssertTrue(dismissPicker.waitForExistence(timeout: 25))
        dismissPicker.tap()
        XCTAssertTrue(start.waitForExistence(timeout: 6))
        XCTAssertFalse(app.buttons["session.stop"].exists)
        field.tap()
        field.typeText("Discard this draft.")
        cancel.tap()
        XCTAssertTrue(home.waitForExistence(timeout: 6))
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "home.record.")).count, 0)
        home.tap()
        XCTAssertFalse((field.value as? String)?.contains("Discard") == true)

        field.tap()
        field.typeText(background)
        start.tap()
        XCTAssertTrue(app.buttons["session.stop"].waitForExistence(timeout: 8))
        app.buttons["session.back"].tap()
        let record = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "home.record.")).firstMatch
        XCTAssertTrue(record.waitForExistence(timeout: 8))
        app.terminate()
        app.launch()
        record.tap()
        XCTAssertTrue(app.staticTexts[words].waitForExistence(timeout: 8))
        app.buttons["session.listen"].tap()
        XCTAssertTrue(field.waitForExistence(timeout: 6))
        XCTAssertEqual(field.value as? String, background)
        XCTAssertFalse(app.buttons["session.stop"].exists)
        cancel.tap()
        XCTAssertTrue(app.staticTexts["会话回看"].waitForExistence(timeout: 5))
        #else
        throw XCTSkip("在独立的模拟器中测试会话背景。")
        #endif
    }
}
