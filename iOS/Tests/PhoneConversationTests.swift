import XCTest
@testable import SideCueMobile

@MainActor
final class PhoneConversationTests: XCTestCase {
    func testFollowUpPromptUsesTheAnswerActuallySpoken() async throws {
        XCTAssertTrue(RoomVoiceProfile.available)
        let id = UUID().uuidString
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(id)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: id))
        defer {
            defaults.removePersistentDomain(forName: id)
            try? FileManager.default.removeItem(at: folder)
        }
        let archive = SessionArchive(url: folder.appendingPathComponent("history.json"))
        var prompt = ""
        let store = SessionStore(archive: archive, defaults: defaults) { turns, question, _, preparation, emit in
            if turns.filter({ $0.speaker == .other }).count == 1 {
                emit("我们周一开始。")
            } else {
                prompt = try CueProvider.makePrompt(history: turns, questionID: question, limit: 12000, preparation: preparation)
                emit("收到")
            }
        }
        XCTAssertEqual(store.mode, .room)
        XCTAssertEqual(store.settings.kind, .unconfigured)
        store.addText("我们什么时候开始试用？", speaker: .other)
        try await waitForAnswer(store)
        store.addText("我已经定好了，周五下午开始。", speaker: .me)
        store.addText("刚才定的是哪一天？", speaker: .other)
        try await waitForAnswer(store)
        let saved = try XCTUnwrap(archive.load().first)
        XCTAssertEqual(saved.turns.count, 3)
        XCTAssertEqual(saved.cues.count, 2)
        XCTAssertTrue(prompt.contains("周五下午"), prompt)
        XCTAssertFalse(prompt.contains("周一"), prompt)
        XCTAssertFalse(saved.turns.contains { $0.text.contains("周一") })
    }

    func testPreparedDocumentGroundsFirstRecommendation() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("交付纪要.md")
        try "蓝港项目的交付代号是 LANTERN-472。".write(to: file, atomically: true, encoding: .utf8)
        var prompt = ""
        let store = SessionStore(archive: SessionArchive(url: folder.appendingPathComponent("history.json")),
                                 defaults: try XCTUnwrap(UserDefaults(suiteName: UUID().uuidString))) { turns, question, _, preparation, emit in
            prompt = try CueProvider.makePrompt(history: turns, questionID: question, limit: 12000, preparation: preparation)
            emit("收到")
        }
        try store.savePreparation(SessionPreparation(topic: "旧版待用资料"), for: nil)
        let draft = SessionPreparation(background: "直接回答交付代号", documents: [try PreparationImporter.read(file)])
        store.newSession(preparation: draft)
        let sessionID = try XCTUnwrap(store.selectedID)
        store.receive(SpeechEvent(speaker: .other, text: "蓝港项目的交付代号是什么？", isFinal: true, id: UUID()), sessionID: sessionID)
        try await waitForAnswer(store)
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(prompt.utf8)) as? [String: Any])
        XCTAssertEqual(payload["背景提示词"] as? String, draft.background)
        XCTAssertTrue((payload["参考资料"] as? String)?.contains("LANTERN-472") == true)
        XCTAssertFalse(prompt.contains("旧版待用资料"))
        XCTAssertEqual(store.current?.turns.count, 1)
        store.newSession(preparation: SessionPreparation())
        XCTAssertNil(store.current?.preparation)
    }

    private func waitForAnswer(_ store: SessionStore) async throws {
        let until = Date().addingTimeInterval(90)
        while store.current?.cues.last?.state == .generating && Date() < until {
            try await Task.sleep(nanoseconds: 60_000_000)
        }
        XCTAssertEqual(store.current?.cues.last?.state, .ready, store.current?.cues.last?.text ?? "没有提示")
    }
}
