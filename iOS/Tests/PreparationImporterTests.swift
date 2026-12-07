import UIKit
import XCTest
@testable import SideCueMobile

final class PreparationImporterTests: XCTestCase {
    func testImportsWordRunsAndParagraphs() throws {
        let file = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "PreparationBrief", withExtension: "docx"))
        let doc = try PreparationImporter.read(file)
        XCTAssertEqual(doc.name, "PreparationBrief.docx")
        XCTAssertEqual(doc.text, "试点时间为周三\n会议室 17")
    }

    func testImportsUTF8MarkdownUTF16TextAndSelectablePDF() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for (name, encoding) in [("brief.md", String.Encoding.utf8), ("brief.txt", .utf16)] {
            let file = folder.appendingPathComponent(name)
            try "会议室 17".write(to: file, atomically: true, encoding: encoding)
            XCTAssertEqual(try PreparationImporter.read(file).text, "会议室 17")
        }
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 320, height: 200))
        let pdf = folder.appendingPathComponent("brief.pdf")
        try renderer.writePDF(to: pdf) { context in
            context.beginPage()
            ("Room 17" as NSString).draw(at: CGPoint(x: 30, y: 30), withAttributes: [.font: UIFont.systemFont(ofSize: 16)])
        }
        XCTAssertEqual(try PreparationImporter.read(pdf).text, "Room 17")
    }

    func testExplainsImageOnlyPDFAndRejectsOversizedText() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let pdf = folder.appendingPathComponent("scan.pdf")
        try UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 50, height: 50)).writePDF(to: pdf) { context in
            context.beginPage()
            context.cgContext.fill(CGRect(x: 10, y: 10, width: 10, height: 10))
        }
        XCTAssertThrowsError(try PreparationImporter.read(pdf)) { XCTAssertTrue($0.localizedDescription.contains("扫描")) }
        let big = folder.appendingPathComponent("long.txt")
        try String(repeating: "字", count: 40_001).write(to: big, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try PreparationImporter.read(big)) { XCTAssertTrue($0.localizedDescription.contains("40,000")) }
    }
}
