import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

enum AnswerBlock: Equatable {
    case prose(String)
    case code(language: String, source: String)

    /// An open fence is already a code block while the answer is streaming.
    static func parse(_ text: String) -> [Self] {
        guard text.contains("```") || text.contains("~~~") else { return [.prose(text)] }
        var blocks: [Self] = []
        var lines: [Substring] = []
        var fence: Substring?
        var language = ""
        func flush() {
            let body: String
            if let first = lines.first, let last = lines.last {
                body = String(text[first.startIndex..<last.endIndex])
            } else {
                body = ""
            }
            if fence != nil {
                blocks.append(.code(language: language, source: body))
            } else if !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                blocks.append(.prose(body))
            }
            lines.removeAll(keepingCapacity: true)
        }
        for line in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let indent = line.prefix(4).prefix(while: { $0 == " " }).count
            let content = line.dropFirst(indent)
            guard indent <= 3, let marker = content.first,
                  marker == "`" || marker == "~" else { lines.append(line); continue }
            let run = content.prefix(while: { $0 == marker })
            guard run.count >= 3 else { lines.append(line); continue }
            let info = content.dropFirst(run.count).trimmingCharacters(in: .whitespacesAndNewlines)
            if let opening = fence {
                guard opening.first == marker, run.count >= opening.count, info.isEmpty else {
                    lines.append(line)
                    continue
                }
                flush()
                fence = nil
            } else {
                guard marker != "`" || !info.contains("`") else { lines.append(line); continue }
                flush()
                fence = run
                language = String(info.prefix(while: { !$0.isWhitespace }))
            }
        }
        flush()
        return blocks
    }
}

struct AnswerBody: View {
    let text: String
    var isGenerated = false

    var body: some View {
        let blocks = AnswerBlock.parse(text)
        if blocks.count == 1, case .prose(let paragraph) = blocks[0] {
            paragraphView(paragraph)
        } else {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(blocks.indices, id: \.self) { index in
                    switch blocks[index] {
                    case .prose(let paragraph): paragraphView(paragraph)
                    case .code(let language, let source): AnswerCodeView(language: language, source: source, isGenerated: isGenerated)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func paragraphView(_ paragraph: String) -> some View {
        #if os(iOS)
        if isGenerated {
            Text(verbatim: paragraph).textSelection(.disabled).contextMenu {
                Button("复制带标识的回答", systemImage: "doc.on.doc") {
                    UIPasteboard.general.string = "AI 生成的回答\n" + paragraph
                }
            }
        } else {
            Text(verbatim: paragraph).textSelection(.enabled)
        }
        #else
        Text(verbatim: paragraph).textSelection(.enabled)
        #endif
    }
}

struct AnswerCodeView: View {
    let language: String
    let source: String
    var isGenerated = false
    @State private var copied = false

    private static let lexer = try! NSRegularExpression(pattern: #"(//[^\n]*|/\*[\s\S]*?(?:\*/|\z)|#[^\n]*|--(?=\s)[^\n]*)|("(?:\\.|[^"\\\n])*"?|'(?:\\.|[^'\\\n])*'?)|\b(\d+(?:\.\d+)?)\b|\b([a-zA-Z_]\w*)\b"#)
    private static let keywords: Set<String> = Set("""
    let var func struct class enum protocol extension if else guard for while in switch case break continue
    default return throw try catch defer async await public private static final import true false nil null
    def from as with elif except lambda self pass yield None True False package interface implements new
    void int long boolean string const function export type go select where group by order
    insert into values update delete join on from having and or as limit create table not distinct
    """.lowercased().split(whereSeparator: \.isWhitespace).map(String.init))

    static func highlighted(_ source: String) -> AttributedString {
        var result = AttributedString(source)
        // A large streaming snippet still scrolls and copies in full without re-lexing every token.
        guard source.utf8.count <= 16_384 else { return result }
        let nsRange = NSRange(source.startIndex..., in: source)
        for match in Self.lexer.matches(in: source, range: nsRange) {
            guard let range = Range(match.range, in: source) else { continue }
            let color: Color
            if match.range(at: 1).location != NSNotFound { color = Color(red: 0.64, green: 0.72, blue: 0.68) }
            else if match.range(at: 2).location != NSNotFound { color = Color(red: 0.75, green: 0.90, blue: 0.59) }
            else if match.range(at: 3).location != NSNotFound { color = Color(red: 1.0, green: 0.76, blue: 0.56) }
            else if Self.keywords.contains(source[range].lowercased()) { color = Color(red: 0.54, green: 0.82, blue: 1) }
            else { continue }
            if let span = Range(range, in: result) { result[span].foregroundColor = color }
        }
        return result
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(verbatim: language.isEmpty ? "代码" : language)
                Spacer()
                Button {
                    let text = isGenerated ? "AI 生成的代码\n" + source : source
                    copied = Self.copy(text, to: .general)
                } label: {
                    Label(copied ? "已复制" : (isGenerated ? "复制带标识的代码" : "复制代码"), systemImage: copied ? "checkmark" : "doc.on.doc")
                }.buttonStyle(.plain).disabled(source.isEmpty)
            }.font(.caption).foregroundStyle(.white.opacity(0.84))
            ScrollView(.horizontal) {
                let code = Text(Self.highlighted(source)).font(.system(.callout, design: .monospaced))
                    .fixedSize(horizontal: true, vertical: true)
                if isGenerated { code.textSelection(.disabled) } else { code.textSelection(.enabled) }
            }
        }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .foregroundStyle(.white)
            .background(Color(red: 0.07, green: 0.11, blue: 0.13), in: RoundedRectangle(cornerRadius: 10))
            .onChange(of: source) { _, _ in copied = false }
    }

    #if os(macOS)
    static func copy(_ source: String, to pasteboard: NSPasteboard) -> Bool {
        pasteboard.clearContents()
        return pasteboard.setString(source, forType: .string)
    }
    #else
    static func copy(_ source: String, to pasteboard: UIPasteboard) -> Bool {
        pasteboard.string = source
        return true
    }
    #endif
}
