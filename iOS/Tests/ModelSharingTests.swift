import XCTest
@testable import SideCueMobile

@MainActor
final class ModelSharingTests: XCTestCase {
    func testExistingConfigurationNeedsPermissionForConversationText() async throws {
        let legacy = Data(#"{"kind":"compatible","baseURL":"http://127.0.0.1:1/v1","model":"fixture"}"#.utf8)
        let settings = try JSONDecoder().decode(ModelSettings.self, from: legacy)
        XCTAssertFalse(settings.allowsConversationSharing)
        let question = SpokenTurn(speaker: .other, text: "测试问题？")
        do {
            try await CueProvider.stream(history: [question], questionID: question.id, settings: settings) { _ in }
            XCTFail("A real-time request requires consent")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("允许发送会话文本"), error.localizedDescription)
        }
        do {
            _ = try await CueProvider.complete(settings: settings, instructions: "测试", prompt: "测试复盘")
            XCTFail("A review request requires consent")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("允许发送会话文本"), error.localizedDescription)
        }
    }

    func testConsentIsBoundToOneRecipientAndCanBeRevoked() throws {
        var settings = ModelSettings()
        settings.kind = .compatible
        settings.baseURL = "https://MODEL.example:443/team/v1"
        settings.allowsConversationSharing = true
        settings = try JSONDecoder().decode(ModelSettings.self, from: JSONEncoder().encode(settings))
        settings.baseURL = "https://model.example/team/v1/chat/completions"
        XCTAssertTrue(settings.allowsConversationSharing)
        settings.baseURL = "https://model.example/other/v1"
        XCTAssertFalse(settings.allowsConversationSharing)
        settings.kind = .claude
        XCTAssertFalse(settings.allowsConversationSharing)
        settings.allowsConversationSharing = true
        XCTAssertTrue(settings.allowsConversationSharing)
        settings.kind = .compatible
        settings.baseURL = ProviderKind.claude.officialAddress
        XCTAssertFalse(settings.allowsConversationSharing)
        settings.kind = .claude
        settings.allowsConversationSharing = false
        XCTAssertFalse(settings.allowsConversationSharing)
    }

    func testVerifiedServiceWithoutConsentKeepsTranscribingWithoutCueOrReview() throws {
        let id = UUID().uuidString
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(id)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: id))
        defer {
            defaults.removePersistentDomain(forName: id)
            try? FileManager.default.removeItem(at: directory)
        }
        let archive = SessionArchive(url: directory.appendingPathComponent("sessions.json"))
        let reviews = InterviewPracticeStore(url: directory.appendingPathComponent("reviews.json"))
        let store = SessionStore(archive: archive, defaults: defaults, reviewStore: reviews)
        var settings = ModelSettings()
        settings.kind = .compatible
        settings.baseURL = "http://127.0.0.1:1/v1"
        settings.model = "fixture"
        let verified = Date()
        try store.saveSettings(settings, key: nil, locale: "zh-CN", verifiedAt: verified)
        XCTAssertEqual(store.modelReadiness, .verified(verified))
        store.automaticallyReviews = true
        store.addText("怎么验证结果？", speaker: .other)
        store.addText("我会核对记录。", speaker: .me)
        let conversation = try XCTUnwrap(store.current)
        XCTAssertFalse(store.canGenerateCues)
        store.requestCue(for: try XCTUnwrap(conversation.turns.first?.id))
        XCTAssertFalse(reviews.canGenerate(store.settings))
        reviews.reviewConversation(conversation, settings: store.settings)
        XCTAssertFalse(reviews.busy.contains(conversation.id))
        let saved = try XCTUnwrap(archive.load().first)
        XCTAssertEqual(saved.turns.count, 2)
        XCTAssertTrue(saved.cues.isEmpty)
    }
}
