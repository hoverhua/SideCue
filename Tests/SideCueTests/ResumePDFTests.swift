import PDFKit
import XCTest
@testable import SideCue

final class ResumePDFTests: XCTestCase {
    func testTemplateAddsMissingSectionsAndPaperChoiceReachesPDF() throws {
        let original = "个人信息\n李明\n\n工作经历\n负责面试排期。"
        let withSections = ResumeTemplate.engineer.addingSections(to: original)
        XCTAssertTrue(withSections.hasPrefix(original))
        XCTAssertTrue(withSections.contains("代表项目"))
        XCTAssertEqual(ResumeTemplate.engineer.addingSections(to: withSections), withSections)
        for paper in ResumePaper.allCases {
            let data = try ResumePDF(text: withSections, paper: paper).data
            let page = try XCTUnwrap(PDFDocument(data: data)?.page(at: 0))
            XCTAssertEqual(page.bounds(for: .mediaBox), paper.mediaBox)
            XCTAssertTrue(page.string?.contains("李明") == true)
        }
    }

    func testMultipageResumePreservesChineseAndEnglishText() throws {
        let text = (["个人信息", "陈明", "项目经历"] + (1...130).map { "Project \($0) · 负责退款对账" } + ["最后一行"]).joined(separator: "\n")
        let pdf = try XCTUnwrap(PDFDocument(data: try ResumePDF(text: text).data))
        XCTAssertGreaterThan(pdf.pageCount, 1)
        let extracted = try XCTUnwrap(pdf.string)
        XCTAssertTrue(extracted.contains("陈明"))
        XCTAssertTrue(extracted.contains("Project 130"))
        XCTAssertTrue(extracted.contains("最后一行"))
        XCTAssertThrowsError(try ResumePDF(text: " \n"))
    }
}
