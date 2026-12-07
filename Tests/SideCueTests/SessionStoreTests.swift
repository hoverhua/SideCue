import XCTest
@testable import SideCue

@MainActor
final class SessionStoreTests: XCTestCase {
    private var temp: URL!
    private var archive: SessionArchive!
    private var defaults: UserDefaults!

    override func setUp() async throws {
        temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        archive = SessionArchive(url: temp.appendingPathComponent("archive.json"))
        defaults = UserDefaults(suiteName: UUID().uuidString)
    }

    override func tearDown() async throws {
        if FileManager.default.fileExists(atPath: temp.path) { try FileManager.default.removeItem(at: temp) }
    }

    private func waitForCue(_ store: SessionStore) async throws {
        for _ in 0..<300 {
            if store.current?.cues.last?.state == .ready { return }
            if store.current?.cues.last?.state == .failed { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTFail("Cue did not finish: " + (store.current?.cues.last?.text ?? "missing"))
    }

    func testModelReadinessFollowsTheSavedAndTestedConfiguration() throws {
        let store = SessionStore(archive: archive, defaults: defaults)
        XCTAssertEqual(store.modelReadiness, .needsSetup)
        var config = ModelSettings()
        config.kind = .compatible
        config.baseURL = "https://test.invalid/v1"
        config.serviceModel = "test-model"
        try store.saveSettings(config, key: nil, locale: "zh-CN")
        XCTAssertEqual(store.modelReadiness, .configured)

        let date = Date(timeIntervalSince1970: 10_000)
        try store.saveSettings(config, key: nil, locale: "zh-CN", verifiedAt: date)
        let reopened = SessionStore(archive: archive, defaults: defaults)
        XCTAssertEqual(reopened.modelReadiness, .verified(date))
        try reopened.saveSettings(config, key: nil, locale: "en-US")
        XCTAssertEqual(reopened.modelReadiness, .verified(date))

        var changed = reopened.settings
        changed.serviceModel = "different-model"
        reopened.recordSavedModelTest(changed, keyChanged: false, passedAt: nil)
        reopened.recordSavedModelTest(config, keyChanged: true, passedAt: nil)
        XCTAssertEqual(reopened.modelReadiness, .verified(date))
        reopened.recordSavedModelTest(config, keyChanged: false, passedAt: nil)
        XCTAssertEqual(reopened.modelReadiness, .configured)
        reopened.recordSavedModelTest(config, keyChanged: false, passedAt: date)
        try reopened.saveSettings(changed, key: nil, locale: "en-US")
        XCTAssertEqual(reopened.modelReadiness, .configured)

        config.kind = .openAI
        config.verifiedAt = date
        XCTAssertEqual(ModelReadiness(settings: config, hasKey: false), .needsSetup)
    }

    func testDeletingAnOldSessionPersistsAndPreservesCurrentSessionAndPreparation() throws {
        let store = SessionStore(archive: archive, defaults: defaults)
        store.addText("第一份笔记", speaker: .me)
        let old = try XCTUnwrap(store.selectedID)
        store.newSession()
        store.addText("另一场会话", speaker: .me)
        let kept = try XCTUnwrap(store.selectedID)
        let future = SessionPreparation(topic: "下一次面试")
        try store.savePreparation(future, for: nil)
        try store.deleteSession(old)
        try store.deleteSession(old)
        XCTAssertEqual(store.selectedID, kept)
        XCTAssertEqual(try archive.load().map(\.id), [kept])
        XCTAssertEqual(try archive.loadSnapshot().nextPreparation, future)
        try store.deleteSession(kept)
        XCTAssertNil(store.selectedID)
        XCTAssertTrue(try archive.load().isEmpty)
        XCTAssertNil(try archive.loadSnapshot().pendingReviewDeletions)
        store.addText("新笔记", speaker: .me)
        XCTAssertEqual(store.current?.preparation, future)
    }

    func testExamplesImmediatelyPairEachQuestionWithItsCueAndKeepRepliesSeparate() throws {
        let store = SessionStore(archive: archive, defaults: defaults) { _, _, _, _, _ in
            XCTFail("Opening an example must not contact the model")
        }
        let draft = SessionPreparation(background: "留给自己的下一场对话")
        try store.savePreparation(draft, for: nil)
        for example in ConversationExample.bundled {
            store.startDemo(example)
            let session = try XCTUnwrap(store.current)
            let questions = session.turns.filter { $0.speaker == .other }
            let replies = session.turns.filter { $0.speaker == .me }
            XCTAssertTrue(session.isExample)
            XCTAssertFalse(store.isListening || store.isStarting || store.isFinishing)
            XCTAssertEqual(questions.map(\.text), example.exchanges.map(\.question))
            XCTAssertEqual(session.cues.map(\.questionID), questions.map(\.id))
            XCTAssertEqual(session.cues.map(\.text), example.exchanges.map(\.suggestion))
            XCTAssertTrue(session.cues.allSatisfy { $0.state == .ready })
            XCTAssertEqual(replies.map(\.text), example.exchanges.compactMap(\.spokenReply))
            XCTAssertEqual(session.turns.map(\.speaker), [.other, .me, .other, .me, .other])
            XCTAssertTrue(Set(replies.map(\.text)).isDisjoint(with: session.cues.map(\.text)))
            XCTAssertNil(session.preparation)
            XCTAssertEqual(store.nextPreparation, draft)
        }
        let restored = try archive.load()
        XCTAssertEqual(restored.count, ConversationExample.bundled.count)
        XCTAssertTrue(restored.allSatisfy { $0.cues.count == 3 })
    }

    func testCanDeleteStaticExampleAndFailedArchiveWriteKeepsSelection() throws {
        let store = SessionStore(archive: archive, defaults: defaults)
        store.startDemo()
        let demo = try XCTUnwrap(store.selectedID)
        XCTAssertTrue(store.canDeleteSession(demo))
        try store.deleteSession(demo)
        XCTAssertNil(store.selectedID)
        store.addText("保留这句话", speaker: .me)
        let id = try XCTUnwrap(store.selectedID)
        // Replace the test archive with a directory to make an atomic file write fail.
        try FileManager.default.removeItem(at: archive.url)
        try FileManager.default.createDirectory(at: archive.url, withIntermediateDirectories: false)
        XCTAssertThrowsError(try store.deleteSession(id))
        XCTAssertEqual(store.current?.id, id)
        XCTAssertEqual(store.current?.turns.last?.text, "保留这句话")
    }

    func testSpokenQuestionsWithoutPunctuation() {
        for text in ["我们哪天开会", "你选了星期几", "周几开始", "请重复一下日期", "下午几点出发", "好请问你审问时候可以开始工作", "想请教您一个项目问题"] {
            XCTAssertTrue(QuestionDetector.matches(text), text)
        }
        for text in ["我介绍一下项目背景", "我们没什么问题", "今天很开心"] {
            XCTAssertFalse(QuestionDetector.matches(text), text)
        }
    }

    func testInterrogativeMarksAndCommonSpokenFormsAcrossLanguages() {
        for phrase in ["متى يبدأ الاجتماع؟", "¿Cuándo empieza", "ご経験を教えていただけますか", "어떻게 생각하십니까",
                       "هل يمكننا البدء", "Est-ce que vous avez un exemple", "Können Sie das erklären"] {
            XCTAssertTrue(QuestionDetector.matches(phrase), phrase)
        }
        for phrase in ["明日は月曜日です。", "Este proyecto ya está completo.", "Wir arbeiten zusammen."] {
            XCTAssertFalse(QuestionDetector.matches(phrase), phrase)
        }
    }

    func testSpokenReplyWhileGeneratingGroundsNextQuestion() async throws {
        var requests: [[SpokenTurn]] = []
        let store = SessionStore(archive: archive, defaults: defaults) { history, _, _, _, emit in
            requests.append(history)
            emit("建议周二发布")
            try await Task.sleep(nanoseconds: 60_000_000)
        }
        store.addText("我们先讨论排期。", speaker: .other)
        store.addText("能听见我吗？", speaker: .me)
        XCTAssertTrue(store.current!.cues.isEmpty)
        store.addText("预计哪天发布？", speaker: .other)
        while requests.isEmpty { await Task.yield() }
        store.addText("定在周五上午。", speaker: .me)
        XCTAssertEqual(store.current?.cues.last?.state, .generating)
        try await waitForCue(store)
        store.addText("具体是哪天？", speaker: .other)
        try await waitForCue(store)
        XCTAssertEqual(requests.count, 2)
        XCTAssertEqual(requests[1].suffix(2).map(\.text), ["定在周五上午。", "具体是哪天？"])
        XCTAssertFalse(requests.flatMap { $0 }.contains { $0.text == "建议周二发布" })
        let disk = try archive.load()
        XCTAssertEqual(disk[0].turns.count, 5)
        XCTAssertEqual(disk[0].cues.count, 2)
    }

    func testManualCuesPersistAndCanBeRequestedExplicitly() async throws {
        let store = SessionStore(archive: archive, defaults: defaults) { _, _, _, _, emit in emit("回答") }
        store.automaticallySuggests = false
        store.addText("怎么确定预算？", speaker: .other)
        XCTAssertEqual(store.current?.cues.count, 0)
        let question = try XCTUnwrap(store.current?.turns.first)
        store.requestCue(for: question.id)
        try await waitForCue(store)
        XCTAssertEqual(store.current?.cues.last?.text, "回答")
        XCTAssertFalse(SessionStore(archive: archive, defaults: defaults).automaticallySuggests)
    }

    func testReadAloudBecomesAnActualTurnOnlyAfterSpeech() async throws {
        var histories: [[String]] = []
        let store = SessionStore(archive: archive, defaults: defaults) { history, _, _, _, emit in
            histories.append(history.map(\.text))
            emit("我会先看三个用户的反馈。")
        }
        store.addText("你下一步怎么做？", speaker: .other)
        try await waitForCue(store)
        XCTAssertEqual(store.current!.turns.count, 1)
        let myWords = store.current!.cues[0].text
        store.addText(myWords, speaker: .me)
        store.addText("那要看多少人？", speaker: .other)
        try await waitForCue(store)
        XCTAssertEqual(histories[1].filter { $0 == myWords }.count, 1)
    }

    func testOverlappingFinalsAndPartialsAreOrderedAndDeduplicated() async throws {
        var latest: [String] = []
        let store = SessionStore(archive: archive, defaults: defaults) { history, _, _, _, emit in
            latest = history.map(\.text)
            emit("收到")
        }
        store.newSession()
        let session = store.selectedID!, answer = UUID(), question = UUID()
        let now = Date()
        store.receive(.init(speaker: .me, text: "实际预算五万", isFinal: false, id: answer, date: now), sessionID: session)
        let questionEvent = SpeechEvent(speaker: .other, text: "预算多少？", isFinal: true, id: question, date: now.addingTimeInterval(1))
        store.receive(questionEvent, sessionID: session)
        store.receive(questionEvent, sessionID: session)
        try await waitForCue(store)
        XCTAssertEqual(latest, ["实际预算五万", "预算多少？"])
        store.receive(.init(speaker: .me, text: "实际预算五万元。", isFinal: true, id: answer, date: now), sessionID: session)
        XCTAssertEqual(store.current!.turns.map(\.id), [answer, question])
        XCTAssertEqual(store.current!.cues.count, 1)
        XCTAssertTrue(store.partials.isEmpty)
        store.changeSpeaker(for: question, to: .me)
        XCTAssertTrue(store.current!.cues.isEmpty)
        XCTAssertEqual(store.current!.turns.last?.speaker, .me)
    }

    func testLateSpokenAnswerAndManualCorrectionRefreshFollowUp() async throws {
        var history: [SpokenTurn] = []
        let store = SessionStore(archive: archive, defaults: defaults) { turns, _, _, _, emit in
            history = turns
            emit(turns.last(where: { $0.speaker == .me })?.text ?? "尚未听到答复")
        }
        store.newSession()
        let session = try XCTUnwrap(store.selectedID)
        let now = Date(), answer = UUID(), follow = UUID()
        store.receive(.init(speaker: .other, text: "哪个版本？", isFinal: true, id: follow, date: now), sessionID: session)
        try await waitForCue(store)
        store.receive(.init(speaker: .me, text: "版本三", isFinal: true, id: answer, date: now.addingTimeInterval(-3)), sessionID: session)
        try await waitForCue(store)
        XCTAssertEqual(history.map(\.text), ["版本三", "哪个版本？"])
        store.correctText(for: answer, to: "版本四")
        try await waitForCue(store)
        XCTAssertEqual(store.current!.cues.count, 1)
        XCTAssertEqual(store.current!.cues.last?.text, "版本四")
        XCTAssertEqual(try archive.load().first?.turns.first?.text, "版本四")
    }

    func testNewSessionRejectsLateStreamCallbacksAndSpeech() async throws {
        var sent = false
        let store = SessionStore(archive: archive, defaults: defaults) { _, _, _, _, emit in
            sent = true
            try? await Task.sleep(nanoseconds: 80_000_000)
            emit("过期的提示")
        }
        store.addText("什么时候开始？", speaker: .other)
        while !sent { await Task.yield() }
        let old = store.selectedID!
        store.newSession()
        store.receive(.init(speaker: .me, text: "迟到的转写", isFinal: true, id: UUID()), sessionID: old)
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertTrue(store.current!.turns.isEmpty)
        XCTAssertTrue(store.current!.cues.isEmpty)
        let archived = store.sessions.first { $0.id == old }
        XCTAssertEqual(archived?.cues.first?.state, .interrupted)
        XCTAssertTrue(archived!.cues.first!.text.isEmpty)
    }

    func testUnconfiguredProviderPreservesTranscriptAndAsksForSetup() async throws {
        let store = SessionStore(archive: archive, defaults: defaults)
        XCTAssertEqual(store.settings.kind, .unconfigured)
        store.addText("我们何时开始？", speaker: .other)
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(5)
        while store.current?.cues.last?.state == .generating, clock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        let session = try XCTUnwrap(archive.load().first)
        XCTAssertEqual(session.turns.first?.text, "我们何时开始？")
        XCTAssertEqual(session.cues.last?.state, .failed)
        XCTAssertTrue(session.cues.last?.text.contains("设置") == true)
    }
}
