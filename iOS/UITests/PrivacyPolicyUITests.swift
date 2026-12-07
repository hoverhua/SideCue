import XCTest

final class PrivacyPolicyUITests: XCTestCase {
    func testPolicyOpensFromSettingsAndIncludesPrivacyContact() {
        let app = XCUIApplication()
        app.launchEnvironment["SIDECUE_TEST_DEFAULTS_SUITE"] = "SideCuePrivacy." + UUID().uuidString
        app.launch()
        app.buttons["home.settings"].tap()
        let policy = app.buttons["settings.privacy"]
        if !policy.isHittable { app.swipeUp() }
        policy.tap()
        let document = app.webViews.firstMatch
        XCTAssertTrue(document.waitForExistence(timeout: 8))
        let contact = document.links["huafangxiang@qq.com"]
        XCTAssertTrue(contact.waitForExistence(timeout: 8), "The bundled policy must expose the support email offline.")
    }
}
