import XCTest
@testable import SideCue

final class PreparationTests: XCTestCase {
    @MainActor func testResumeMatchOnlyUsesJobAndResumeAndRequiresConfiguredInputs() async throws {
        var prep = SessionPreparation(topic: "未公开的会话主题", documents: [
            PreparationDocument(name: "我的简历.pdf", text: "我搭建了跨境退款对账系统", purpose: .resume),
            PreparationDocument(name: "岗位.txt", text: "需要支付对账经验", purpose: .jobDescription),
            PreparationDocument(name: "其他人资料.txt", text: "不相关的参考发言")
        ])
        do {
            _ = try await ResumeMatchCheck.run(prep, settings: ModelSettings()) { _, _, _ in
                XCTFail("未配置模型时不应发送资料")
                return ""
            }
            XCTFail("未配置时应提示")
        } catch { XCTAssertTrue(error.localizedDescription.contains("模型设置")) }
        var settings = ModelSettings()
        settings.kind = .compatible
        let report = try await ResumeMatchCheck.run(prep, settings: settings) { _, instructions, prompt in
            XCTAssertTrue(instructions.contains("简历依据"))
            XCTAssertTrue(prompt.contains("我的简历.pdf"))
            XCTAssertTrue(prompt.contains("跨境退款对账"))
            XCTAssertTrue(prompt.contains("需要支付对账经验"))
            XCTAssertFalse(prompt.contains("未公开"))
            XCTAssertFalse(prompt.contains("不相关"))
            return "这条是由模型提出的练习建议"
        }
        prep.interview.resumeReview = report
        let restored = try JSONDecoder().decode(SessionPreparation.self, from: JSONEncoder().encode(prep))
        XCTAssertEqual(restored.interview.resumeReview, report)
        XCTAssertFalse(restored.reference(question: "准备面试", recent: "", limit: 2400).contains(report))
        prep.documents.removeAll { $0.purpose == .resume }
        do {
            _ = try await ResumeMatchCheck.run(prep, settings: settings) { _, _, _ in
                XCTFail("缺少简历时不应发送资料")
                return ""
            }
            XCTFail("缺少简历时应提示")
        } catch { XCTAssertTrue(error.localizedDescription.contains("填写简历")) }
    }

    func testOldPreparationAndDocumentsLoadWithOriginalDefaults() throws {
        let json = #"{"topic":"交接","background":"二期上线","documents":[{"id":"0D70D6DC-6F74-4977-A4B6-B70D685152B4","name":"提纲.txt","text":"周二交接"}]}"#
        let prep = try JSONDecoder().decode(SessionPreparation.self, from: Data(json.utf8))
        XCTAssertEqual(prep.interview, InterviewPreparation())
        XCTAssertNil(prep.documents.first?.purpose)
        XCTAssertEqual(prep.displayTitle, "交接")
        XCTAssertEqual(try JSONDecoder().decode(SessionPreparation.self, from: JSONEncoder().encode(prep)), prep)
    }

    func testInterviewSourcesAndPresetsAreSavedAndUsedAlongsideSpokenHistory() throws {
        var prep = SessionPreparation(documents: [PreparationDocument(name: "经历.pdf", text: "负责退款对账。", purpose: .resume)])
        prep.interview = InterviewPreparation(
            roleTitle: "支付架构师", jobDescription: "负责支付系统容灾", resumeSummary: "我带过支付平台迁移",
            preparedAnswers: [
                PreparedAnswer(question: "你选哪一天发布？", answer: "我准备选周一。"),
                PreparedAnswer(question: "红外探测器", answer: "无关的设备参考")
            ], answerLanguage: .english, answerLength: .short)
        let restored = try JSONDecoder().decode(SessionPreparation.self, from: JSONEncoder().encode(prep))
        XCTAssertEqual(restored, prep)
        let question = SpokenTurn(speaker: .other, text: "你选哪一天发布？")
        let spoken = SpokenTurn(speaker: .me, text: "我已经选了周三。")
        let prompt = try CueProvider.makePrompt(history: [spoken, question], questionID: question.id, limit: 3000, preparation: restored)
        let data = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(prompt.utf8)) as? [String: Any])
        let reference = try XCTUnwrap(data["参考资料"] as? String)
        for expected in ["目标岗位：支付架构师", "岗位描述", "支付系统容灾", "简历摘要", "支付平台迁移", "简历 《经历.pdf》", "我准备选周一。"] {
            XCTAssertTrue(reference.contains(expected), expected)
        }
        XCTAssertFalse(reference.contains("无关的设备参考"))
        XCTAssertEqual((data["实际发言"] as? [[String: String]])?.compactMap { $0["text"] }, [spoken.text, question.text])
    }

    func testPreferencesAloneArePersistableAndChangeProviderInstructions() {
        var prep = SessionPreparation()
        XCTAssertTrue(prep.isEmpty)
        XCTAssertTrue(CueProvider.liveInstructions(for: prep.interview).contains("通常一至三句"))
        prep.interview.answerLanguage = .english
        prep.interview.answerLength = .detailed
        XCTAssertFalse(prep.isEmpty)
        let instructions = CueProvider.liveInstructions(for: prep.interview)
        XCTAssertTrue(instructions.contains("English"))
        XCTAssertTrue(instructions.contains("四至六句"))
        XCTAssertFalse(instructions.contains("与本轮问题相同的语言"))
    }

    func testCustomOutputLanguageRemainsUserDataAndRequiresAName() throws {
        var prep = SessionPreparation()
        prep.interview.answerLanguage = .custom
        prep.interview.customAnswerLanguage = "  \n"
        let question = SpokenTurn(speaker: .other, text: "请介绍一下这个项目。")
        XCTAssertNotNil(prep.interview.languageValidationError)
        XCTAssertThrowsError(try CueProvider.makePrompt(history: [question], questionID: question.id, limit: 1200, preparation: prep))
        prep.interview.customAnswerLanguage = " 葡萄牙语（巴西） "
        let restored = try JSONDecoder().decode(SessionPreparation.self, from: JSONEncoder().encode(prep))
        let prompt = try CueProvider.makePrompt(history: [question], questionID: question.id, limit: 1200, preparation: restored)
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(prompt.utf8)) as? [String: Any])
        XCTAssertNil(restored.interview.languageValidationError)
        XCTAssertEqual(payload["回答语言"] as? String, "葡萄牙语（巴西）")
        XCTAssertEqual((payload["实际发言"] as? [[String: String]])?.first?["text"], question.text)
        XCTAssertFalse(CueProvider.liveInstructions(for: restored.interview).contains("葡萄牙语"))
    }
    func testNotesSelectALateMatchingExcerptAndRemainOutsideSpokenHistory() throws {
        let text = String(repeating: "例行巡检记录正常。", count: 340) + "极光试点的验收口令是苍鹭十九号。"
        let notes = SessionPreparation(topic: "项目复盘", background: "技术对接会", documents: [
            PreparationDocument(name: "纪要.txt", text: text)
        ])
        let spoken = SpokenTurn(speaker: .me, text: "我决定改到周三验收。")
        let question = SpokenTurn(speaker: .other, text: "极光试点的验收口令是什么？")
        let prompt = try CueProvider.makePrompt(history: [spoken, question], questionID: question.id, limit: 2300, preparation: notes)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(prompt.utf8)) as? [String: Any])
        let reference = try XCTUnwrap(json["参考资料"] as? String)
        XCTAssertEqual(json["背景提示词"] as? String, "技术对接会")
        XCTAssertFalse(reference.contains("技术对接会"))
        XCTAssertTrue(reference.contains("苍鹭十九号"))
        XCTAssertLessThanOrEqual(reference.count, 920)
        let dialogue = try XCTUnwrap(json["实际发言"] as? [[String: String]])
        XCTAssertEqual(dialogue.compactMap { $0["text"] }, [spoken.text, question.text])
    }

    @MainActor func testPreparationSurvivesDemoRelaunchAndNeverLeaksToNextConversation() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let archive = SessionArchive(url: folder.appendingPathComponent("history.json"))
        let defaults = try XCTUnwrap(UserDefaults(suiteName: UUID().uuidString))
        var legacy = Conversation()
        legacy.record(SpokenTurn(speaker: .me, text: "以前的对话"))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONEncoder().encode([legacy]).write(to: archive.url)
        let store = SessionStore(archive: archive, defaults: defaults)
        XCTAssertEqual(store.sessions.first?.turns.first?.text, "以前的对话")
        let notes = SessionPreparation(topic: "北岸演练", documents: [PreparationDocument(name: "提纲.md", text: "周三")])
        try store.savePreparation(notes, for: nil)
        store.startDemo()
        XCTAssertNil(store.current?.preparation)
        store.stop()
        let restored = SessionStore(archive: archive, defaults: defaults)
        XCTAssertEqual(restored.nextPreparation, notes)
        restored.newSession()
        let firstID = try XCTUnwrap(restored.selectedID)
        XCTAssertEqual(restored.current?.title, notes.topic)
        XCTAssertEqual(restored.current?.preparation, notes)
        XCTAssertTrue(try archive.loadSnapshot().nextPreparation.isEmpty)
        restored.newSession()
        XCTAssertNil(restored.current?.preparation)
        restored.select(firstID)
        XCTAssertEqual(restored.current?.preparation, notes)
        restored.addText("我确认周四", speaker: .me)
        try restored.savePreparation(SessionPreparation(), for: firstID)
        XCTAssertEqual(restored.current?.title, "我确认周四")
        XCTAssertNil(try archive.load().first(where: { $0.id == firstID })?.preparation)
    }
}
