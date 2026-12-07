import XCTest
import CoreTransferable
import UniformTypeIdentifiers
#if os(iOS)
@testable import SideCueMobile
#else
@testable import SideCue
#endif

@MainActor
final class InterviewPracticeTests: XCTestCase {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var archive: URL { folder.appendingPathComponent("interviews.json") }
    private let settings = ModelSettings()

    override func tearDown() async throws {
        if FileManager.default.fileExists(atPath: folder.path) { try FileManager.default.removeItem(at: folder) }
    }

    private func makeStore(generate: InterviewPracticeStore.Generate? = nil) -> InterviewPracticeStore {
        // Allow synthetic fixtures to be reopened on a locked build machine.
        InterviewPracticeStore(url: archive, fileProtection: .completeFileProtectionUntilFirstUserAuthentication,
                               generate: generate)
    }

    private func wait(_ store: InterviewPracticeStore, _ id: UUID) async throws {
        let deadline = Date().addingTimeInterval(3)
        while store.busy.contains(id) && Date() < deadline { try await Task.sleep(nanoseconds: 2_000_000) }
        XCTAssertFalse(store.busy.contains(id))
    }

    private func review(quote: String, turn: Int) throws -> String {
        let findings = InterviewPrompts.dimensions.map {
            InterviewReport.Finding(dimension: $0, score: 4, turn: turn, quote: quote, reason: "说明了实际行动。", action: "再给出验收依据。")
        }
        return String(decoding: try JSONEncoder().encode(InterviewReport(findings: findings)), as: UTF8.self)
    }

    func testPracticeFollowsActualAnswersAndResumesAcrossRestart() async throws {
        var prompts: [String] = []
        let result = try review(quote: "周五上线", turn: 2)
        let generate: InterviewPracticeStore.Generate = { _, instructions, prompt in
            prompts.append(prompt)
            if instructions == InterviewPrompts.reviewer { return result }
            return prompts.count == 1 ? "说说金丝雀发布。" : "为什么选择周五上线？"
        }
        let store = makeStore(generate: generate)
        let preparation = SessionPreparation(topic: "平台工程师", background: "请讨论金丝雀发布")
        let id = try XCTUnwrap(store.start(focus: "项目深挖", target: 2, preparation: preparation, locale: "zh-CN", settings: settings))
        try await wait(store, id)
        XCTAssertTrue(try XCTUnwrap(prompts.first).contains("金丝雀发布"))
        let first = try XCTUnwrap(store.practice(id)?.pendingQuestion?.id)
        store.saveDraft("周五上", id: id, question: first)
        let reloaded = makeStore(generate: generate)
        XCTAssertEqual(reloaded.practice(id)?.draft, "周五上")
        XCTAssertTrue(reloaded.submit("周五上线", id: id, question: first, settings: settings))
        try await wait(reloaded, id)
        XCTAssertTrue(try XCTUnwrap(prompts.dropFirst().first).contains("周五上线"))
        let second = try XCTUnwrap(reloaded.practice(id)?.pendingQuestion?.id)
        XCTAssertFalse(reloaded.submit("旧窗口", id: id, question: first, settings: settings))
        reloaded.saveDraft("旧草稿", id: id, question: first)
        XCTAssertEqual(reloaded.practice(id)?.draft, "")
        XCTAssertTrue(reloaded.submit("当天有人值班。", id: id, question: second, settings: settings))
        try await wait(reloaded, id)
        let last = makeStore(generate: generate)
        XCTAssertEqual(last.practice(id)?.turns.count, 4)
        XCTAssertEqual(last.practice(id)?.report?.mean, 4)
        XCTAssertTrue(try XCTUnwrap(prompts.dropFirst(2).first).contains("当天有人值班"))
    }

    func testReviewUsesOnlyActualSpeechAndRejectsHallucinatedOrWrongSpeakerEvidence() async throws {
        var conversation = Conversation()
        let question = SpokenTurn(speaker: .other, text: "哪天开始？")
        conversation.turns = [question, SpokenTurn(speaker: .me, text: "星期五开始。")]
        conversation.cues = [Cue(questionID: question.id, text: "星期一开始。", state: .ready)]
        let outputs = [try review(quote: "星期一", turn: 2), try review(quote: "哪天", turn: 1), try review(quote: "星期五", turn: 2)]
        var count = 0
        let store = makeStore { _, _, prompt in
            XCTAssertFalse(prompt.contains("星期一"))
            defer { count += 1 }
            return outputs[count]
        }
        for _ in 0..<2 {
            store.reviewConversation(conversation, settings: settings)
            try await wait(store, conversation.id)
            XCTAssertNil(store.review(for: conversation))
            XCTAssertNotNil(store.errors[conversation.id])
        }
        store.reviewConversation(conversation, settings: settings)
        try await wait(store, conversation.id)
        XCTAssertEqual(store.review(for: conversation)?.findings.first?.quote, "星期五")
        let reopened = makeStore()
        XCTAssertNotNil(reopened.review(for: conversation))
        conversation.turns[1].text = "星期三开始。"
        XCTAssertNil(reopened.review(for: conversation))
    }

    func testCancelAndRetryPreserveSubmittedAnswer() async throws {
        var requests = 0
        let store = makeStore { _, _, _ in
            requests += 1
            if requests == 2 { try await Task.sleep(nanoseconds: 10_000_000_000) }
            return requests == 1 ? "第一题？" : "第二题？"
        }
        let id = try XCTUnwrap(store.start(focus: "", target: 2, preparation: SessionPreparation(), locale: "zh-CN", settings: settings))
        try await wait(store, id)
        let first = try XCTUnwrap(store.practice(id)?.pendingQuestion?.id)
        XCTAssertTrue(store.submit("我决定拆分部署。", id: id, question: first, settings: settings))
        while requests < 2 { await Task.yield() }
        store.cancel(id)
        try await wait(store, id)
        XCTAssertEqual(store.practice(id)?.turns.count, 2)
        XCTAssertNil(store.practice(id)?.pendingQuestion)
        store.nextQuestion(id, settings: settings)
        try await wait(store, id)
        XCTAssertEqual(store.practice(id)?.answerCount, 1)
        XCTAssertEqual(store.practice(id)?.pendingQuestion?.text, "第二题？")
    }

    func testSessionDeletionRecoversInterruptedReviewCleanupAndCancelsLateReview() async throws {
        let source = SessionArchive(url: folder.appendingPathComponent("conversations.json"))
        let defaults = try XCTUnwrap(UserDefaults(suiteName: UUID().uuidString))
        let generated = try review(quote: "周五", turn: 1)
        var responseDelay = false
        var requestStarted = false
        let reviews = makeStore { _, _, _ in
            requestStarted = true
            if responseDelay { try? await Task.sleep(nanoseconds: 5_000_000_000) }
            return generated
        }
        let first = Conversation(turns: [SpokenTurn(speaker: .me, text: "我决定周五上线。")])
        let other = Conversation(turns: [SpokenTurn(speaker: .me, text: "周五复盘。")])
        for item in [first, other] {
            reviews.reviewConversation(item, settings: settings)
            try await wait(reviews, item.id)
            XCTAssertNotNil(reviews.review(for: item))
        }
        // Simulate an app exit immediately after saving the transcript deletion.
        try source.save([other], nextPreparation: SessionPreparation(), pendingReviewDeletions: [first.id])
        let store = SessionStore(archive: source, defaults: defaults, reviewStore: reviews)
        XCTAssertNil(reviews.review(for: first))
        XCTAssertNotNil(reviews.review(for: other))
        XCTAssertNil(try source.loadSnapshot().pendingReviewDeletions)

        responseDelay = true
        requestStarted = false
        reviews.reviewConversation(other, settings: settings)
        while !requestStarted { await Task.yield() }
        try store.deleteSession(other.id)
        try await wait(reviews, other.id)
        XCTAssertTrue(try source.load().isEmpty)
        XCTAssertNil(makeStore().review(for: other))
    }

    func testDeletionDuringGenerationDoesNotResurrectRecord() async throws {
        var entered = false
        let store = makeStore { _, _, _ in
            entered = true
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            return "迟到的问题"
        }
        let id = try XCTUnwrap(store.start(focus: "误开的练习", target: 3, preparation: SessionPreparation(), locale: "zh-CN", settings: settings))
        while !entered { await Task.yield() }
        store.deletePractice(id)
        try await wait(store, id)
        XCTAssertNil(store.practice(id))
        XCTAssertNil(makeStore().practice(id))
    }

    func testLongReviewKeepsAnActualAnswerAndFlagsExcerptedMaterial() throws {
        var turns = (0..<150).map { SpokenTurn(speaker: .other, text: "话题 \($0)") }
        turns[77] = SpokenTurn(speaker: .me, text: "我的实际决定")
        let lines = InterviewPrompts.lines(turns, forReview: true)
        let output = try review(quote: "实际决定", turn: 78)
        let report = try InterviewPrompts.report(output, turns: turns, lines: lines)
        XCTAssertTrue(report.sampled)
        XCTAssertTrue(lines.contains { $0.turn == 78 })
    }
}

final class PreparationPackageTests: XCTestCase {
    func testReadableRecordPairsActualSpeechWithMatchingCuesAndOmitsPrivateMaterials() throws {
        let first = SpokenTurn(speaker: .other, text: "如何选分区？")
        let reply = SpokenTurn(speaker: .me, text: "我根据流量扩容。")
        let second = SpokenTurn(speaker: .other, text: "如何回退？")
        var session = Conversation(title: "技术面试", turns: [first, reply, second], cues: [
            Cue(questionID: second.id, text: "回滚建议", state: .interrupted),
            Cue(questionID: first.id, text: "分区建议", state: .ready),
            Cue(questionID: second.id, text: "服务诊断内容", state: .failed)
        ])
        session.preparation = SessionPreparation(documents: [PreparationDocument(name: "私有简历", text: "项目内部资料")])
        let record = session.readableRecord()
        let positions = try [first.text, "【AI 建议回答】", "分区建议", reply.text, second.text, "【AI 建议回答 · 未完成】", "回滚建议"]
            .map { try XCTUnwrap(record.range(of: $0)?.lowerBound) }
        XCTAssertEqual(positions, positions.sorted())
        XCTAssertTrue(record.contains("【我的原话"))
        XCTAssertTrue(record.contains("【对方原话"))
        for privateContent in ["私有简历", "项目内部资料", "服务诊断内容"] {
            XCTAssertFalse(record.contains(privateContent))
        }
    }

    func testSystemShareCanMaterializeAFileForTheReceivingApp() async throws {
        let input = SessionPreparation(topic: "跨端预览")
        let provider = NSItemProvider()
        provider.register(PreparationPackage(preparation: input))
        let type = PreparationPackage.contentType.identifier
        XCTAssertTrue(provider.hasItemConformingToTypeIdentifier(type))
        let delivered: Data = try await withCheckedThrowingContinuation { continuation in
            _ = provider.loadFileRepresentation(forTypeIdentifier: type) { url, error in
                do {
                    if let error { throw error }
                    guard let url else { throw CocoaError(.fileReadUnknown) }
                    continuation.resume(returning: try Data(contentsOf: url))
                } catch { continuation.resume(throwing: error) }
            }
        }
        XCTAssertEqual(try PreparationPackage(data: delivered).preparation, input)
    }

    func testSharedFileRoundTripsOnlyPreparationAndSupportsUnicode() throws {
        var prep = SessionPreparation(topic: "支付团队面试", background: "准备系统设计题", documents: [
            PreparationDocument(name: "个人简历.md", text: "我维护 Kafka 集群。", purpose: .resume)
        ])
        prep.interview.roleTitle = "后端工程师"
        prep.interview.jobDescription = "熟悉分布式系统"
        prep.interview.preparedAnswers = [PreparedAnswer(question: "如何扩容？", answer: "先检查分区负载。")]
        prep.interview.answerLanguage = .custom
        prep.interview.customAnswerLanguage = "巴西葡萄牙语"

        let bytes = try PreparationPackage(preparation: prep).encoded()
        let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        XCTAssertEqual(Set(fields.keys), ["format", "version", "preparation"])
        let payload = try XCTUnwrap(fields["preparation"] as? [String: Any])
        XCTAssertEqual(Set(payload.keys), ["topic", "background", "documents", "interview"])

        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            .appendingPathExtension(PreparationPackage.fileExtension)
        defer { try? FileManager.default.removeItem(at: url) }
        try bytes.write(to: url)
        XCTAssertEqual(try PreparationPackage(data: PreparationImporter.readFile(url)).preparation, prep)
    }

    func testUnsupportedAndMalformedFilesCannotBecomeEmptyPreparation() throws {
        let original = SessionPreparation(topic: "技术面试")
        let bytes = try PreparationPackage(preparation: original).encoded()
        var envelope = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        envelope["version"] = 2
        XCTAssertThrowsError(try PreparationPackage(data: JSONSerialization.data(withJSONObject: envelope))) {
            XCTAssertTrue($0.localizedDescription.contains("版本"))
        }
        XCTAssertThrowsError(try PreparationPackage(data: JSONEncoder().encode(original)))
        XCTAssertThrowsError(try PreparationPackage(data: Data(repeating: 0, count: PreparationImporter.maxBytes + 1)))

        let document = PreparationDocument(name: "JD", text: "岗位")
        let duplicate = SessionPreparation(documents: [document, document])
        envelope["version"] = 1
        envelope["preparation"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(duplicate))
        XCTAssertThrowsError(try PreparationPackage(data: JSONSerialization.data(withJSONObject: envelope)))
    }
}

@MainActor
final class ConversationTransferTests: XCTestCase {
    private func fixture() -> (Conversation, InterviewReport) {
        let other = SpokenTurn(speaker: .other, text: "介绍一次系统扩容？")
        let me = SpokenTurn(speaker: .me, text: "我按分区吞吐量重新分配了流量。")
        var session = Conversation(title: "系统面试", turns: [other, me], cues: [
            Cue(questionID: other.id, text: "说明流量基线与验证方法。", state: .ready),
            Cue(questionID: other.id, text: "服务端秘密诊断", state: .failed)
        ])
        session.preparation = SessionPreparation(documents: [PreparationDocument(name: "机密材料", text: "隐藏附件")])
        let report = InterviewReport(findings: InterviewPrompts.dimensions.map {
            InterviewReport.Finding(dimension: $0, score: 4, turn: 2, quote: "分区吞吐量", reason: "有具体依据", action: "给出前后指标")
        })
        return (session, report)
    }

    func testImportPersistsWithReviewAndHandlesConflictsAndRepeatedFiles() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let archive = SessionArchive(url: folder.appendingPathComponent("conversations.json"))
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let reviewStore = InterviewPracticeStore(url: folder.appendingPathComponent("interviews.json"))
        func load() -> SessionStore { SessionStore(archive: archive, defaults: defaults, reviewStore: reviewStore) }
        var (source, review) = fixture()
        let bytes = try ConversationPackage(session: source, review: review).encoded()
        let serialized = String(decoding: bytes, as: UTF8.self)
        for secret in ["机密材料", "隐藏附件", "服务端秘密诊断", "preparation"] { XCTAssertFalse(serialized.contains(secret)) }
        let first = try ConversationPackage(data: bytes)
        let store = load()
        try store.savePreparation(SessionPreparation(topic: "下次面试"), for: nil)
        XCTAssertEqual(try store.importRecord(first), .added)
        XCTAssertEqual(try store.importRecord(first), .alreadyPresent)
        let restored = load()
        let session = try XCTUnwrap(restored.sessions.first)
        XCTAssertNil(session.preparation)
        XCTAssertEqual(session.turns.map(\.text), source.turns.map(\.text))
        XCTAssertEqual(session.cues.map(\.questionID), [source.turns[0].id])
        XCTAssertEqual(reviewStore.review(for: session)?.findings.first?.quote, "分区吞吐量")
        XCTAssertEqual(restored.nextPreparation.topic, "下次面试")
        var changed = session
        changed.turns[1].text = "原话后来更正了。"
        XCTAssertNil(reviewStore.review(for: changed))

        source.turns.append(SpokenTurn(speaker: .other, text: "如何验证？"))
        let second = try ConversationPackage(data: ConversationPackage(session: source, review: review).encoded())
        XCTAssertEqual(try restored.importRecord(second), .differentVersion)
        XCTAssertEqual(restored.sessions.count, 1)
        XCTAssertEqual(try restored.importRecord(second, allowCopy: true), .added)
        let reloaded = load()
        XCTAssertEqual(reloaded.sessions.count, 2)
        XCTAssertEqual(try reloaded.importRecord(second), .alreadyPresent)
        let copy = try XCTUnwrap(reloaded.sessions.first(where: { $0.id != source.id }))
        XCTAssertEqual(try ConversationPackage(session: copy, review: reviewStore.review(for: copy)).fingerprint(),
                       try second.fingerprint())
        XCTAssertEqual(reloaded.sessions.first(where: { $0.id == source.id })?.turns.count, 2)
    }

    func testRejectsInvalidCueReferencesDuplicateTurnsAndReviewEvidence() throws {
        let (source, review) = fixture()
        let original = try ConversationPackage(session: source, review: review).encoded()
        let originalJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: original) as? [String: Any])
        let record = try XCTUnwrap(originalJSON["record"] as? [String: Any])
        func reject(_ field: String, _ replacement: Any) throws {
            var modified = record
            modified[field] = replacement
            var envelope = originalJSON
            envelope["record"] = modified
            let data = try JSONSerialization.data(withJSONObject: envelope)
            XCTAssertThrowsError(try ConversationPackage(data: data))
        }
        let turns = try XCTUnwrap(record["turns"] as? [[String: Any]])
        try reject("turns", [turns[0], turns[0]])
        var brokenCue = try XCTUnwrap((record["cues"] as? [[String: Any]])?.first)
        brokenCue["questionID"] = source.turns[1].id.uuidString
        try reject("cues", [brokenCue])
        var findings = try XCTUnwrap((record["review"] as? [String: Any])?["findings"] as? [[String: Any]])
        findings[0]["turn"] = -12
        try reject("review", ["findings": findings, "sampled": false])
        XCTAssertThrowsError(try ConversationPackage(data: Data(repeating: 0, count: PreparationImporter.maxBytes + 1)))
    }
}
