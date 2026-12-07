import XCTest

final class ConversationDeletionUITests: XCTestCase {
    func testCancellingThenConfirmingDeletionPreservesOnlyTheOtherRecordAfterRelaunch() throws {
        #if DEBUG && targetEnvironment(simulator)
        continueAfterFailure = false
        let app = XCUIApplication()
        let run = UUID().uuidString
        app.launchEnvironment["SIDECUE_TEST_DEFAULTS_SUITE"] = "SideCueHistoryDeletion." + run
        app.launchEnvironment["SIDECUE_TEST_ARCHIVE_ID"] = run

        let removedTitle = "Drop " + run.prefix(8)
        let keptTitle = "Keep " + run.prefix(8)
        record(removedTitle, in: app)
        record(keptTitle, in: app)

        let homeTarget = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@",
                                                        "home.record.", removedTitle)).firstMatch
        XCTAssertTrue(homeTarget.waitForExistence(timeout: 8))
        let targetID = String(homeTarget.identifier.dropFirst("home.record.".count))
        XCTAssertNotNil(UUID(uuidString: targetID))
        let homeDelete = app.buttons["home.delete." + targetID]
        for _ in 0..<3 where !homeDelete.isHittable { app.swipeUp() }
        XCTAssertTrue(homeDelete.isHittable)
        homeDelete.tap()
        let dialog = app.alerts["删除这次会话？"]
        XCTAssertTrue(dialog.waitForExistence(timeout: 5))
        XCTAssertTrue(dialog.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", removedTitle)).firstMatch.exists)
        dialog.buttons.matching(identifier: "record.delete.cancel").firstMatch.tap()

        openHistory(in: app)
        let target = app.buttons["history.record." + targetID]
        let survivor = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@",
                                                      "history.record.", keptTitle)).firstMatch
        XCTAssertTrue(target.waitForExistence(timeout: 5))
        XCTAssertTrue(survivor.exists)
        XCTAssertEqual(historyRows(in: app).count, 2)
        let keptIdentifier = survivor.identifier

        app.buttons["history.delete." + targetID].tap()
        XCTAssertTrue(dialog.waitForExistence(timeout: 5))
        XCTAssertTrue(dialog.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", removedTitle)).firstMatch.exists)
        dialog.buttons.matching(identifier: "record.delete.confirm").firstMatch.tap()
        XCTAssertTrue(target.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.buttons[keptIdentifier].exists)
        XCTAssertEqual(historyRows(in: app).count, 1)

        app.terminate()
        app.launch()
        openHistory(in: app)
        XCTAssertTrue(app.buttons[keptIdentifier].waitForExistence(timeout: 5))
        XCTAssertFalse(target.exists)
        XCTAssertEqual(historyRows(in: app).count, 1)
        app.buttons[keptIdentifier].tap()
        XCTAssertTrue(app.staticTexts["会话回看"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts[keptTitle].exists)
        #else
        throw XCTSkip("历史删除测试使用独立的 iPhone 模拟器会话档案。")
        #endif
    }

    private func record(_ title: String, in app: XCUIApplication) {
        if app.state != .notRunning { app.terminate() }
        app.launchArguments = ["-SideCueSyntheticListening"]
        app.launchEnvironment["SIDECUE_TEST_PARTIAL"] = title
        app.launch()
        app.buttons["home.listen"].tap()
        app.buttons["listen.start"].tap()
        XCTAssertTrue(app.buttons["session.stop"].waitForExistence(timeout: 10))
        app.buttons["session.back"].tap()
        let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@",
                                                  "home.record.", title)).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 8))
    }

    private func openHistory(in app: XCUIApplication) {
        let history = app.buttons["home.history"]
        XCTAssertTrue(history.waitForExistence(timeout: 12))
        history.tap()
        XCTAssertTrue(app.navigationBars["会话记录"].waitForExistence(timeout: 5))
    }

    private func historyRows(in app: XCUIApplication) -> XCUIElementQuery {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "history.record."))
    }
}
