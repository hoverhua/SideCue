import XCTest

final class AttachmentReaderUITests: XCTestCase {
    func testReadBothFilesDuringCaptureAndFromArchivedConversation() throws {
        #if DEBUG && targetEnvironment(simulator)
        continueAfterFailure = false
        let id = UUID().uuidString
        let prefix = String(id.prefix(5))
        let notes = (name: "ISR-" + prefix + ".md", text: (1...24).map {
            "演练记录 \($0) · 检查分区各副本的日志末端偏移量，并记录落后副本重新进入 ISR 的时刻。"
        }.joined(separator: "\n"))
        let brief = (name: "账务-" + prefix + ".txt", text: "支付事件平台\n\n同一笔支付的重复通知只能产生一笔账务流水。\n验收用例 PAY-2049。")
        let files = [notes, brief]
        let localStorage = try localFilesDirectory()
        var created: [URL] = []
        defer { for url in created { try? FileManager.default.removeItem(at: url) } }
        for file in files {
            let url = localStorage.appendingPathComponent(file.name)
            try Data(file.text.utf8).write(to: url, options: .withoutOverwriting)
            created.append(url)
        }

        let app = XCUIApplication()
        app.launchEnvironment["SIDECUE_TEST_DEFAULTS_SUITE"] = "SideCueAttachments." + id
        app.launchEnvironment["SIDECUE_TEST_ARCHIVE_ID"] = id
        app.launchEnvironment["SIDECUE_TEST_PARTIAL"] = "Discussing the design."
        app.launchArguments = ["-SideCueSyntheticListening"]
        app.launch()
        app.buttons["home.listen"].tap()
        app.buttons["prep.import"].tap()
        pickFiles(named: files.map(\.name), in: app)
        for (name, _) in files {
            XCTAssertTrue(app.staticTexts[name].waitForExistence(timeout: 8))
        }
        app.buttons["listen.start"].tap()
        let stop = app.buttons["session.stop"]
        XCTAssertTrue(stop.waitForExistence(timeout: 8))
        let count = app.staticTexts["session.attachments"]
        XCTAssertEqual(count.label, "参考文件，共 2 份")
        captureScreenshot("Live with reference files", app)
        for (name, contents) in files {
            readFile(name, expecting: contents, in: app, capturePreview: name == notes.name)
            XCTAssertTrue(stop.waitForExistence(timeout: 8))
            XCTAssertTrue(stop.label.contains("停止聆听"))
            XCTAssertTrue(app.buttons["listen.other"].exists)
        }

        app.buttons["session.back"].tap()
        let record = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "home.record.")).firstMatch
        XCTAssertTrue(record.waitForExistence(timeout: 8))
        for url in created { try FileManager.default.removeItem(at: url) }
        created.removeAll()
        app.terminate()
        app.launch()
        app.buttons["home.history"].tap()
        let saved = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "history.record.")).firstMatch
        saved.tap()
        XCTAssertTrue(app.staticTexts["会话回看"].waitForExistence(timeout: 8))
        XCTAssertEqual(count.label, "参考文件，共 2 份")
        for (name, contents) in files {
            readFile(name, expecting: contents, in: app)
            XCTAssertTrue(app.staticTexts["会话回看"].exists)
            XCTAssertFalse(stop.exists)
        }
        #else
        throw XCTSkip("使用独立模拟器上的本地文件与模拟音频。")
        #endif
    }

    #if DEBUG && targetEnvironment(simulator)
    private func localFilesDirectory() throws -> URL {
        // Stage only this run's fixtures in the simulator's On My iPhone / On My iPad location.
        // The application reads them through the system document picker and its security-scoped URLs.
        let manager = FileManager.default
        let container = URL(filePath: NSHomeDirectory(), directoryHint: .isDirectory)
        let groups = container.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Shared/AppGroup")
        let group = try XCTUnwrap(try manager.contentsOfDirectory(at: groups, includingPropertiesForKeys: nil).first { folder in
            let metadata = folder.appendingPathComponent(".com.apple.mobile_container_manager.metadata.plist")
            guard let data = try? Data(contentsOf: metadata),
                  let fields = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return false }
            return fields["MCMMetadataIdentifier"] as? String == "group.com.apple.FileProvider.LocalStorage"
        }, "Simulator local Files storage is unavailable.")
        let directory = group.appendingPathComponent("File Provider Storage", isDirectory: true)
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private func pickFiles(named names: [String], in app: XCUIApplication) {
        let picker = app.otherElements["Browse View (Picker)"]
        XCTAssertTrue(picker.waitForExistence(timeout: 25))
        let browse = app.buttons.matching(NSPredicate(format: "label IN %@", ["Browse", "浏览"])).firstMatch
        if browse.exists { browse.tap() }
        let location = app.cells.matching(NSPredicate(format: "label IN %@",
            ["On My iPhone", "我的iPhone", "我的 iPhone", "On My iPad", "我的iPad", "我的 iPad"])).firstMatch
        if location.waitForExistence(timeout: 2) { location.tap() }
        for name in names {
            let stem = (name as NSString).deletingPathExtension
            let file = picker.cells.matching(NSPredicate(format: "label BEGINSWITH %@", stem)).firstMatch
            XCTAssertTrue(file.waitForExistence(timeout: 10), name)
            file.tap()
        }
        let open = picker.buttons.matching(NSPredicate(format: "label IN %@", ["Open", "打开", "Done", "完成"])).firstMatch
        XCTAssertTrue(open.isEnabled)
        open.tap()
    }

    private func readFile(_ name: String, expecting contents: String, in app: XCUIApplication, capturePreview: Bool = false) {
        let button = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label == %@",
                                                      "session.attachment.", name)).firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 8))
        button.tap()
        let body = app.staticTexts["reader.text"]
        XCTAssertTrue(body.waitForExistence(timeout: 8))
        XCTAssertEqual(app.staticTexts["reader.filename"].label, name)
        XCTAssertEqual(body.label, contents)
        if capturePreview { captureScreenshot("Reference file preview", app) }
        app.buttons["reader.close"].tap()
        XCTAssertTrue(body.waitForNonExistence(timeout: 5))
    }

    private func captureScreenshot(_ title: String, _ app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = title
        attachment.lifetime = .keepAlways
        add(attachment)
    }
    #endif
}
