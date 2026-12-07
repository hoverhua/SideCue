import XCTest

final class ReadingLayoutTests: XCTestCase {
    func testWideSessionKeepsAnswerBesideTranscript() throws {
        #if DEBUG && targetEnvironment(simulator)
        continueAfterFailure = false
        let app = XCUIApplication()
        let id = UUID().uuidString
        app.launchEnvironment["SIDECUE_TEST_DEFAULTS_SUITE"] = "ReadingLayout." + id
        app.launchEnvironment["SIDECUE_TEST_ARCHIVE_ID"] = id
        app.launch()
        try XCTSkipIf(app.windows.firstMatch.frame.width < 720, "需要宽屏 iPad 窗口")
        let demo = app.buttons["home.demo"]
        XCTAssertTrue(demo.waitForExistence(timeout: 10))
        if !demo.isHittable { app.swipeUp() }
        demo.tap()
        app.buttons.matching(identifier: "demo.kafka").firstMatch.tap()
        let header = app.staticTexts["示例回答"]
        let transcript = app.staticTexts["session.transcript"]
        XCTAssertTrue(header.waitForExistence(timeout: 6))
        XCTAssertTrue(transcript.exists)
        XCTAssertLessThan(header.frame.maxX, transcript.frame.minX)
        #else
        throw XCTSkip("使用模拟器验证自适应布局")
        #endif
    }
}
