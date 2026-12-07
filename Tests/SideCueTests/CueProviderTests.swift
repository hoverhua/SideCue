import XCTest
@testable import SideCue

final class CueProviderTests: XCTestCase {
    func testPromptUsesSpokenAnswerForFollowUp() throws {
        let opening = SpokenTurn(speaker: .other, text: "你选哪一天？")
        let answer = SpokenTurn(speaker: .me, text: "我选周三。")
        let followUp = SpokenTurn(speaker: .other, text: "为什么选那一天？")
        var conversation = Conversation()
        [opening, answer, followUp].forEach { conversation.record($0) }
        conversation.cues.append(Cue(questionID: opening.id, text: "建议选周一。"))

        let prompt = try CueProvider.makePrompt(history: conversation.history(through: followUp.id), questionID: followUp.id, limit: 2000)
        let lines = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(prompt.utf8)) as? [[String: String]])
        XCTAssertEqual(lines.compactMap { $0["text"] }, [opening.text, answer.text, followUp.text])
        XCTAssertEqual(lines.last?["speaker"], "对方（本轮问题）")
        XCTAssertFalse(prompt.contains("周一"))
    }

    func testLongConversationRetainsRecentSpokenAnswerAndQuestion() throws {
        let old = SpokenTurn(speaker: .other, text: String(repeating: "早先的内容", count: 2000))
        let answer = SpokenTurn(speaker: .me, text: "工期要留出三天缓冲。")
        let question = SpokenTurn(speaker: .other, text: "这个缓冲怎么用？")
        let prompt = try CueProvider.makePrompt(history: [old, answer, question], questionID: question.id, limit: 200)
        XCTAssertTrue(prompt.contains(answer.text))
        XCTAssertTrue(prompt.contains(question.text))
        XCTAssertLessThan(prompt.count, 300)
    }

    func testServiceCredentialsStayScopedToCanonicalEndpoint() throws {
        let base = try CueProvider.endpoint(for: "https://MODEL.example:443/team/v1/")
        let endpoint = try CueProvider.endpoint(for: "https://model.example/team/v1/chat/completions")
        XCTAssertEqual(base, endpoint)
        XCTAssertNotEqual(base, try CueProvider.endpoint(for: "https://model.example/other/v1/"))
        XCTAssertThrowsError(try CueProvider.endpoint(for: "https://user:secret@model.example/v1"))
    }
}
