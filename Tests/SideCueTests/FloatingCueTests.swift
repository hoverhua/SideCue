import XCTest
@testable import SideCue

final class FloatingCueTests: XCTestCase {
    func testBrowseQuestionsAndSkipUnansweredTurnsWhenPagingAnswers() {
        let first = SpokenTurn(speaker: .other, text: "第一题")
        let mine = SpokenTurn(speaker: .me, text: "我的回答")
        let middle = SpokenTurn(speaker: .other, text: "第二题")
        let last = SpokenTurn(speaker: .other, text: "第三题")
        var session = Conversation(turns: [first, mine, middle, last])
        session.cues = [Cue(questionID: first.id, text: "一", state: .ready), Cue(questionID: last.id, text: "三", state: .ready)]

        let latest = FloatingCuePage(session: session, selectedID: nil)
        XCTAssertEqual(latest.question?.id, last.id)
        XCTAssertEqual(latest.answer?.text, "三")
        XCTAssertNil(latest.neighbor(forward: true))
        XCTAssertEqual(latest.neighbor(forward: false), middle.id)
        XCTAssertEqual(latest.neighbor(forward: false, answeredOnly: true), first.id)
        let pinned = FloatingCuePage(session: session, selectedID: middle.id)
        XCTAssertNil(pinned.answer)
        XCTAssertEqual(pinned.neighbor(forward: true, answeredOnly: true), last.id)
        session.cues.append(Cue(questionID: middle.id, text: "连接失败", state: .failed))
        XCTAssertEqual(FloatingCuePage(session: session, selectedID: last.id).neighbor(forward: false, answeredOnly: true), first.id)
        let next = SpokenTurn(speaker: .other, text: "第四题")
        session.turns.append(next)
        XCTAssertEqual(FloatingCuePage(session: session, selectedID: middle.id).question?.id, middle.id)
        XCTAssertEqual(FloatingCuePage(session: session, selectedID: UUID()).question?.id, next.id)
    }

    func testCustomShortcutRoundTripAndInvalidSavedValues() {
        XCTAssertEqual(CueShortcut().label, "⌃⌥↩")
        for modifiers in CueShortcut.Modifiers.allCases {
            for key in CueShortcut.Key.allCases {
                var shortcut = CueShortcut()
                shortcut.modifiers = modifiers
                shortcut.key = key
                XCTAssertEqual(CueShortcut(stored: shortcut.stored), shortcut)
            }
        }
        XCTAssertNil(CueShortcut(stored: ""))
        XCTAssertNil(CueShortcut(stored: "controlOption.invalid"))
    }
}
