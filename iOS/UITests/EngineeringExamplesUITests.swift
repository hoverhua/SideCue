import XCTest

final class EngineeringExamplesUITests: XCTestCase {
    func testBothEngineeringExamplesHaveReadyAnswersAndLeadToAnIdlePersonalSession() throws {
        #if DEBUG && targetEnvironment(simulator)
        continueAfterFailure = false
        let app = XCUIApplication()
        let id = UUID().uuidString
        app.launchEnvironment["SIDECUE_TEST_DEFAULTS_SUITE"] = "SideCueExamples." + id
        app.launchEnvironment["SIDECUE_TEST_ARCHIVE_ID"] = id
        app.launch()
        for (choice, question) in [
            ("demo.kafka", "Kafka 的高可用是如何实现的？"),
            ("demo.paymentEvents", "支付事件平台的设计思路是什么？")
        ] {
            app.buttons["home.demo"].tap()
            app.buttons.matching(identifier: choice).firstMatch.tap()
            let shownQuestion = app.staticTexts["example.question"]
            XCTAssertTrue(shownQuestion.waitForExistence(timeout: 8))
            XCTAssertEqual(shownQuestion.label, question)
            let answer = app.descendants(matching: .any).matching(identifier: "session.cueText").firstMatch
            let previous = app.buttons["example.previous"]
            let next = app.buttons["example.next"]
            var questions = [question]
            var answers: [String] = []
            for position in 1...3 {
                XCTAssertTrue(app.staticTexts["\(position)/3"].exists)
                XCTAssertTrue(answer.exists)
                let visibleAnswer = answer.label
                XCTAssertFalse(visibleAnswer.isEmpty || answers.contains(visibleAnswer))
                answers.append(visibleAnswer)
                XCTAssertEqual(previous.isEnabled, position > 1)
                XCTAssertEqual(next.isEnabled, position < 3)
                if position < 3 {
                    next.tap()
                    let nextQuestion = shownQuestion.label
                    XCTAssertFalse(nextQuestion.isEmpty || questions.contains(nextQuestion))
                    questions.append(nextQuestion)
                }
            }
            previous.tap()
            XCTAssertEqual(shownQuestion.label, questions[1])
            XCTAssertEqual(answer.label, answers[1])
            previous.tap()
            XCTAssertEqual(shownQuestion.label, question)
            XCTAssertEqual(answer.label, answers[0])
            let personal = app.buttons["session.listen"]
            XCTAssertTrue(personal.waitForExistence(timeout: 10))
            personal.tap()
            XCTAssertTrue(app.buttons["listen.start"].waitForExistence(timeout: 5))
            XCTAssertFalse(app.buttons["session.stop"].exists)
            app.buttons["listen.cancel"].tap()
            app.buttons["session.back"].tap()
        }
        #else
        throw XCTSkip("在独立的模拟器中体验工程示例。")
        #endif
    }
}
