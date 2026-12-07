import XCTest
import Network

final class ModelSettingsTests: XCTestCase {
    func testTestAndSaveUsesAReplyAndPersistsVerifiedReadiness() throws {
        #if DEBUG && targetEnvironment(simulator)
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        let networkQueue = DispatchQueue(label: "SideCueTests.probe")
        defer { listener.cancel() }
        let started = expectation(description: "Local fixture is listening")
        listener.stateUpdateHandler = { if case .ready = $0 { started.fulfill() } }
        listener.newConnectionHandler = { connection in
            connection.start(queue: networkQueue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 64_000) { _, _, _, error in
                guard error == nil else { connection.cancel(); return }
                let event = #"data: {"choices":[{"delta":{"content":"收到"},"finish_reason":"stop"}]}"# + "\n\n"
                let response = "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nContent-Length: \(event.utf8.count)\r\nConnection: close\r\n\r\n" + event
                connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in connection.cancel() })
            }
        }
        listener.start(queue: networkQueue)
        wait(for: [started], timeout: 5)
        let port = try XCTUnwrap(listener.port)
        let app = XCUIApplication()
        app.launchEnvironment["SIDECUE_TEST_DEFAULTS_SUITE"] = "SideCueReadiness." + UUID().uuidString
        app.launch()
        let entry = app.buttons["home.modelSettings"]
        XCTAssertTrue(entry.waitForExistence(timeout: 10))
        XCTAssertEqual(entry.label, "设置回答提示")
        entry.tap()
        app.buttons["settings.model"].tap()
        app.buttons["自定义模型服务"].tap()
        let address = app.textFields["settings.url"]
        address.tap()
        address.typeText("http://127.0.0.1:\(port.rawValue)/v1")
        let model = app.textFields["settings.customModel"]
        model.tap()
        model.typeText("fixture-model")
        let save = app.buttons["settings.testAndSave"]
        if !save.isHittable { app.swipeUp() }
        save.tap()
        XCTAssertTrue(entry.waitForExistence(timeout: 10))
        XCTAssertTrue(entry.label.contains("fixture-model") && entry.label.contains("测试通过"), entry.label)
        app.terminate()
        app.launch()
        XCTAssertTrue(entry.waitForExistence(timeout: 10))
        XCTAssertTrue(entry.label.contains("测试通过"), entry.label)
        #else
        throw XCTSkip("在独立的 iPhone 模拟器中验证本机流式服务。")
        #endif
    }

    func testOpenAIModelAndEffortPersistAfterRelaunch() throws {
        #if DEBUG && targetEnvironment(simulator)
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["SIDECUE_TEST_DEFAULTS_SUITE"] = "SideCueModelChoice." + UUID().uuidString
        app.launch()
        let settings = app.buttons["home.settings"]
        settings.tap()
        app.buttons["settings.model"].tap()
        app.buttons["ChatGPT（OpenAI）"].tap()
        let key = app.secureTextFields["settings.key"]
        XCTAssertTrue(key.waitForExistence(timeout: 5))
        try XCTSkipUnless(key.placeholderValue == "输入 API 密钥", "只在没有已存 OpenAI 密钥的模拟器运行。")

        let model = app.buttons["settings.openAIModel"]
        let effort = app.buttons["settings.openAIEffort"]
        func expectSelection(_ picker: XCUIElement, _ choice: String) {
            XCTAssertTrue(picker.label.contains(choice) || (picker.value as? String) == choice, picker.debugDescription)
        }
        expectSelection(model, "GPT-6.1 Sol")
        expectSelection(effort, "快速")
        model.tap()
        app.buttons["GPT-6.2 Astra"].tap()
        effort.tap()
        app.buttons["深思"].tap()

        key.tap()
        key.typeText("sidecue-ui-test-only")
        app.buttons["settings.save"].tap()
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        app.terminate()
        app.launch()
        settings.tap()
        XCTAssertTrue(model.waitForExistence(timeout: 5))
        expectSelection(model, "GPT-6.2 Astra")
        expectSelection(effort, "深思")
        XCTAssertEqual(key.placeholderValue, "********")

        let remove = app.switches["移除此地址的已存密钥"]
        if !remove.isHittable { app.swipeUp() }
        remove.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        XCTAssertEqual(remove.value as? String, "1")
        app.buttons["settings.save"].tap()
        #else
        throw XCTSkip("使用独立模拟器验证模型选项。")
        #endif
    }

    func testNewInstallationOffersPresetsAndCustomServiceAndKeepsKeysSeparate() throws {
        #if DEBUG && targetEnvironment(simulator)
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["SIDECUE_TEST_DEFAULTS_SUITE"] = "SideCueCloudChoice." + UUID().uuidString
        app.launch()
        app.buttons["home.modelSettings"].tap()
        let picker = app.buttons["settings.model"]
        XCTAssertTrue(picker.label.contains("未配置") || (picker.value as? String) == "未配置")
        picker.tap()
        for title in ["ChatGPT（OpenAI）", "Claude", "Kimi", "MiniMax", "DeepSeek", "GLM（智谱）"] {
            XCTAssertTrue(app.buttons[title].exists, title)
        }
        XCTAssertFalse(app.buttons["内置 Qwen"].exists)
        XCTAssertFalse(app.buttons["Apple 设备端模型"].exists)
        XCTAssertTrue(app.buttons["自定义模型服务"].exists)
        app.collectionViews.buttons["Kimi"].tap()
        let key = app.secureTextFields["settings.key"]
        try XCTSkipUnless(key.placeholderValue == "输入 API 密钥", "使用空白模拟器测试密钥。")
        let model = app.textFields["settings.cloudModel"]
        XCTAssertTrue(model.exists)
        let initialModel = try XCTUnwrap(model.value as? String)
        XCTAssertFalse(initialModel.isEmpty)
        key.tap()
        key.typeText("sidecue-ui-fixture")
        func saveAndReopen() {
            app.buttons["settings.save"].tap()
            XCTAssertTrue(app.buttons["home.settings"].waitForExistence(timeout: 6))
            app.terminate()
            app.launch()
            app.buttons["home.settings"].tap()
            XCTAssertTrue(key.waitForExistence(timeout: 6))
        }
        saveAndReopen()
        XCTAssertEqual(model.value as? String, initialModel)
        XCTAssertEqual(key.placeholderValue, "********")
        picker.tap()
        app.buttons["Claude"].tap()
        XCTAssertEqual(key.placeholderValue, "输入 API 密钥")
        picker.tap()
        app.collectionViews.buttons["Kimi"].tap()
        XCTAssertEqual(key.placeholderValue, "********")
        let remove = app.switches["移除此地址的已存密钥"]
        if !remove.isHittable { app.swipeUp() }
        remove.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        XCTAssertEqual(remove.value as? String, "1")
        app.buttons["settings.save"].tap()
        #else
        throw XCTSkip("使用独立的 iPhone 模拟器测试云服务。")
        #endif
    }

    func testCustomServiceDropsDraftKeyWhenURLChangesAndSavesWithoutAKey() throws {
        #if DEBUG && targetEnvironment(simulator)
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["SIDECUE_TEST_DEFAULTS_SUITE"] = "SideCueCustomModel." + UUID().uuidString
        app.launch()
        app.buttons["home.settings"].tap()
        app.buttons["settings.model"].tap()
        app.buttons["自定义模型服务"].tap()
        let base = app.textFields["settings.url"]
        let model = app.textFields["settings.customModel"]
        let key = app.secureTextFields["settings.key"]
        let address = "https://" + UUID().uuidString.lowercased().prefix(8) + ".invalid/v1"
        base.tap()
        base.typeText(address)
        model.tap()
        model.typeText("my-model")
        key.tap()
        key.typeText("draft-test-only")
        base.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5)).tap()
        base.typeText("/team")
        let editedAddress = try XCTUnwrap(base.value as? String)
        XCTAssertNotEqual(editedAddress, address)
        XCTAssertTrue([nil, "", key.placeholderValue].contains(key.value as? String))
        app.buttons["settings.save"].tap()
        XCTAssertTrue(app.buttons["home.settings"].waitForExistence(timeout: 5))
        app.terminate()
        app.launch()
        app.buttons["home.settings"].tap()
        XCTAssertEqual(base.value as? String, editedAddress)
        XCTAssertEqual(model.value as? String, "my-model")
        XCTAssertEqual(key.placeholderValue, "服务无需认证时留空")
        #else
        throw XCTSkip("使用独立模拟器验证自定义服务。")
        #endif
    }

    func testOfficialPresetCanBeTestedBeforeSaving() throws {
        #if DEBUG && targetEnvironment(simulator)
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["SIDECUE_TEST_DEFAULTS_SUITE"] = "SideCueModelSettings." + UUID().uuidString
        app.launch()
        app.buttons["home.settings"].tap()

        let picker = app.buttons["settings.model"]
        XCTAssertTrue(picker.waitForExistence(timeout: 10))
        picker.tap()
        app.buttons["ChatGPT（OpenAI）"].tap()
        let preset = app.descendants(matching: .any).matching(identifier: "settings.openAIModel").firstMatch
        XCTAssertTrue(preset.waitForExistence(timeout: 8))
        XCTAssertFalse(app.textFields["settings.url"].exists)

        // An explicitly empty draft avoids reading any existing device credential.
        let removeKey = app.switches["移除此地址的已存密钥"]
        if removeKey.exists && (removeKey.value as? String) != "1" {
            removeKey.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        }
        let test = app.buttons["settings.testConnection"]
        if !test.isHittable { app.swipeUp() }
        test.tap()
        let status = app.staticTexts["settings.testResult"]
        let missing = NSPredicate(format: "label CONTAINS %@", "密钥")
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: missing, object: status)], timeout: 10), .completed)
        app.buttons["关闭"].tap()
        XCTAssertTrue(app.buttons["home.listen"].waitForExistence(timeout: 6))
        #else
        throw XCTSkip("使用独立的 iPhone 模拟器设置测试模型输入。")
        #endif
    }
}
