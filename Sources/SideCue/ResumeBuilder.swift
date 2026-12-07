import Foundation
import CoreGraphics
import CoreText

enum ResumePaper: String, CaseIterable {
    case a4 = "A4", letter = "US Letter"

    var mediaBox: CGRect {
        switch self {
        case .a4: CGRect(x: 0, y: 0, width: 595, height: 842)
        case .letter: CGRect(x: 0, y: 0, width: 612, height: 792)
        }
    }
}

enum ResumeTemplate: String, CaseIterable {
    case engineer = "软件工程师", product = "产品经理", graduate = "应届毕业生", design = "设计师"

    var sections: [String] {
        switch self {
        case .engineer: ["个人信息", "技术专长", "工作经历", "代表项目", "教育背景"]
        case .product: ["个人信息", "职业概述", "产品经历", "上线成果", "教育背景"]
        case .graduate: ["个人信息", "教育背景", "实习经历", "课程与项目", "专业技能"]
        case .design: ["个人信息", "作品集", "设计案例", "工作经历", "教育背景"]
        }
    }

    func addingSections(to text: String) -> String {
        let existing = Set(text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) })
        let missing = sections.filter { !existing.contains($0) }
        guard !missing.isEmpty else { return text }
        let separator = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : "\n\n"
        return text + separator + missing.joined(separator: "\n\n") + "\n"
    }
}

struct ResumePDF {
    private static let headings = Set(["个人信息", "职业概述", "工作经历", "项目经历", "教育背景", "专业技能"]
        + ResumeTemplate.allCases.flatMap(\.sections))
    let data: Data

    init(text: String, paper: ResumePaper = .a4) throws {
        let buffer = NSMutableData()
        var page = paper.mediaBox
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let consumer = CGDataConsumer(data: buffer as CFMutableData),
              let context = CGContext(consumer: consumer, mediaBox: &page, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let body = CTFontCreateWithName("Helvetica" as CFString, 12, nil)
        let heading = CTFontCreateWithName("Helvetica-Bold" as CFString, 15, nil)
        let content = NSMutableAttributedString(string: "")
        for line in text.components(separatedBy: .newlines) {
            let font = Self.headings.contains(line.trimmingCharacters(in: .whitespaces)) ? heading : body
            content.append(NSAttributedString(string: line + "\n", attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font]))
        }
        let layout = CTFramesetterCreateWithAttributedString(content)
        let box = CGPath(rect: page.insetBy(dx: 46, dy: 50), transform: nil)
        var start = 0
        while start < content.length {
            let frame = CTFramesetterCreateFrame(layout, CFRange(location: start, length: 0), box, nil)
            let length = CTFrameGetVisibleStringRange(frame).length
            guard length > 0 else { throw CocoaError(.fileWriteUnknown) }
            context.beginPDFPage(nil)
            CTFrameDraw(frame, context)
            context.endPDFPage()
            start += length
        }
        context.closePDF()
        data = buffer as Data
    }
}
