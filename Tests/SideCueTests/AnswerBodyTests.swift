import XCTest
import AppKit
@testable import SideCue

final class AnswerBodyTests: XCTestCase {
    func testStreamingFencesKeepIndentationAndLiteralBackticks() {
        let text = "先看实现\r\n````swift\r\n    print(\"中\")\r\n```"
        XCTAssertEqual(AnswerBlock.parse(text), [.prose("先看实现"), .code(language: "swift", source: "    print(\"中\")\r\n```")])
        XCTAssertEqual(AnswerBlock.parse(text + "\r\n````\r\n说明"), [
            .prose("先看实现"), .code(language: "swift", source: "    print(\"中\")\r\n```"), .prose("说明")
        ])
        XCTAssertEqual(AnswerBlock.parse("A\n~~~sql\nSELECT 42\n~~~\nB"), [.prose("A"), .code(language: "sql", source: "SELECT 42"), .prose("B")])
        XCTAssertEqual(AnswerBlock.parse("使用 `get()`"), [.prose("使用 `get()`")])
    }

    @MainActor func testStreamedCodePreservesOriginalCharactersThroughHighlightAndClipboard() throws {
        let source = "  let café = \"中👩🏽‍💻\"  \r\n\t// example  \r\n"
        let markdown = "先口述\r\n```swift\r\n" + source + "\r\n```\r\n补充说明"
        let blocks = AnswerBlock.parse(markdown)
        XCTAssertEqual(blocks.count, 3)
        guard case .code(_, let code) = blocks[1] else { return XCTFail("Missing code block") }
        XCTAssertEqual(Array(code.utf8), Array(source.utf8))
        let highlighted = AnswerCodeView.highlighted(code)
        XCTAssertEqual(String(highlighted.characters), source)
        XCTAssertGreaterThan(highlighted.runs.count, 1)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        XCTAssertTrue(AnswerCodeView.copy(code, to: board))
        XCTAssertEqual(Array(try XCTUnwrap(board.string(forType: .string)).utf8), Array(source.utf8))
    }

    @MainActor func testLongAnswerRemainsCompleteWhileStreaming() {
        let source = String(repeating: "    print(\"Kafka\") // 注释\n", count: 1_500)
        XCTAssertEqual(AnswerBlock.parse("```swift\n" + source), [.code(language: "swift", source: source)])
        XCTAssertEqual(String(AnswerCodeView.highlighted(source).characters), source)
    }
}
