import Foundation
import PDFKit
import SwiftUI
import UniformTypeIdentifiers
import zlib

enum PreparationImporter {
    static let maxDocuments = 6
    static let maxCharacters = 40_000
    static let maxBytes = 8 * 1_024 * 1_024
    static let contentTypes: [UTType] = ["txt", "md", "markdown", "pdf", "docx"].compactMap { UTType(filenameExtension: $0) }

    private struct ImportFailure: LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }

    static func read(_ url: URL) throws -> PreparationDocument {
        let data = try readFile(url)
        return try PreparationDocument(name: url.lastPathComponent, text: extract(data, ext: url.pathExtension.lowercased()))
    }

    static func readFile(_ url: URL) throws -> Data {
        guard url.isFileURL else { throw ImportFailure("请选择本机或文件提供方中的文件。") }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        var coordinationError: NSError?
        var result: Result<Data, Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinationError) { file in
            result = Result { try readBoundedData(file) }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw ImportFailure("无法读取文件。请确认文件已下载。") }
        return try result.get()
    }

    private static func readBoundedData(_ file: URL) throws -> Data {
        let meta = try file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard meta.isRegularFile == true else { throw ImportFailure("请选择普通文件。") }
        guard (meta.fileSize ?? 0) <= maxBytes else { throw ImportFailure("文件超过 8 MB，请拆分后导入。") }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var data = Data()
        while data.count <= maxBytes {
            try Task.checkCancellation()
            let count = min(64 * 1_024, maxBytes + 1 - data.count)
            guard let chunk = try handle.read(upToCount: count), !chunk.isEmpty else { break }
            data.append(chunk)
        }
        guard data.count <= maxBytes else { throw ImportFailure("文件超过 8 MB，请拆分后导入。") }
        return data
    }

    private static func extract(_ data: Data, ext: String) throws -> String {
        let text: String
        switch ext {
        case "txt", "md", "markdown":
            guard let decoded = decodeText(data),
                  !decoded.unicodeScalars.contains(where: {
                      $0.properties.generalCategory == .control && !CharacterSet.whitespacesAndNewlines.contains($0)
                  }) else {
                throw ImportFailure("无法识别文字编码。请另存为 UTF-8 或带字节顺序标记的 UTF-16 文本。")
            }
            text = decoded
        case "pdf":
            guard let pdf = PDFDocument(data: data) else { throw ImportFailure("无法读取 PDF 文件。") }
            guard !pdf.isLocked else { throw ImportFailure("请先解锁 PDF 后再导入。") }
            guard pdf.pageCount <= 200 else { throw ImportFailure("PDF 超过 200 页，请拆分后导入。") }
            var pages: [String] = []
            var count = 0
            for index in 0..<pdf.pageCount {
                try Task.checkCancellation()
                let page = autoreleasepool { pdf.page(at: index)?.string ?? "" }
                count += page.count
                guard count <= maxCharacters else { throw tooLong }
                if !page.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { pages.append(page) }
            }
            guard !pages.isEmpty else { throw ImportFailure("PDF 没有可提取的文字。扫描件请先做文字识别。") }
            text = pages.joined(separator: "\n")
        case "docx":
            text = try WordTextExtractor.read(from: data)
        default:
            throw ImportFailure("支持 TXT、Markdown、PDF 和 DOCX 文件。")
        }
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { throw ImportFailure("文件没有可读取的正文。") }
        guard cleaned.count <= maxCharacters else { throw tooLong }
        return cleaned
    }

    private static func decodeText(_ data: Data) -> String? {
        if data.starts(with: [0xff, 0xfe]) { return String(data: data.dropFirst(2), encoding: .utf16LittleEndian) }
        if data.starts(with: [0xfe, 0xff]) { return String(data: data.dropFirst(2), encoding: .utf16BigEndian) }
        let plain = data.starts(with: [0xef, 0xbb, 0xbf]) ? data.dropFirst(3) : data
        return String(data: plain, encoding: .utf8)
    }

    private static var tooLong: ImportFailure { ImportFailure("正文超过 40,000 字，请拆分后导入。") }

    // Only read the Word body from the ZIP directory. Never extract paths or attachments to disk.
    private enum WordTextExtractor {
        static var invalid: ImportFailure { ImportFailure("无法读取 DOCX 正文。请确认文件有效，或另存为 TXT。") }
        static let bodyName = Data("word/document.xml".utf8)
        static let maxXML = 6 * 1_024 * 1_024

        static func read(from archive: Data) throws -> String {
            guard archive.count >= 22 else { throw invalid }
            func integer(_ offset: Int, _ bytes: Int) throws -> Int {
                guard offset >= 0, offset <= archive.count - bytes else { throw invalid }
                return (0..<bytes).reduce(0) { $0 | (Int(archive[offset + $1]) << (8 * $1)) }
            }
            // The end-of-directory record is followed only by an optional ZIP comment.
            let earliest = max(0, archive.count - 22 - 65_535)
            var end: Int?
            for i in stride(from: archive.count - 22, through: earliest, by: -1) where archive[i] == 0x50 {
                if try integer(i, 4) == 0x06054b50, try i + 22 + integer(i + 20, 2) == archive.count {
                    end = i
                    break
                }
            }
            guard let end, try integer(end + 4, 4) == 0 else { throw invalid }
            var cursor = try integer(end + 16, 4)
            let directoryEnd = try cursor + integer(end + 12, 4)
            guard directoryEnd <= end else { throw invalid }
            let entries = try integer(end + 10, 2)
            for _ in 0..<entries {
                guard cursor + 46 <= directoryEnd, try integer(cursor, 4) == 0x02014b50 else { throw invalid }
                let nameStart = cursor + 46
                let nameEnd = try nameStart + integer(cursor + 28, 2)
                let next = try nameEnd + integer(cursor + 30, 2) + integer(cursor + 32, 2)
                guard next <= directoryEnd else { throw invalid }
                if archive[nameStart..<nameEnd].elementsEqual(bodyName) {
                    guard try integer(cursor + 8, 2) & 1 == 0 else { throw ImportFailure("请先解锁 Word 文件后再导入。") }
                    let size = try integer(cursor + 24, 4)
                    guard size <= maxXML else { throw ImportFailure("Word 正文结构过大，请拆分后导入。") }
                    let header = try integer(cursor + 42, 4)
                    guard try integer(header, 4) == 0x04034b50 else { throw invalid }
                    let start = try header + 30 + integer(header + 26, 2) + integer(header + 28, 2)
                    let finish = try start + integer(cursor + 20, 4)
                    guard finish <= archive.count, size > 0 else { throw invalid }
                    let packed = Data(archive[start..<finish])
                    let xml: Data
                    switch try integer(cursor + 10, 2) {
                    case 0 where packed.count == size: xml = packed
                    case 8: xml = try inflateBody(packed, size: size)
                    default: throw invalid
                    }
                    let checksum = xml.withUnsafeBytes { crc32(0, $0.bindMemory(to: Bytef.self).baseAddress, uInt(xml.count)) }
                    guard try Int(checksum) == integer(cursor + 16, 4) else { throw invalid }
                    return try parseBody(xml)
                }
                cursor = next
            }
            throw invalid
        }

        private static func inflateBody(_ data: Data, size: Int) throws -> Data {
            var stream = z_stream()
            guard inflateInit2_(&stream, -MAX_WBITS, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else { throw invalid }
            defer { inflateEnd(&stream) }
            var output = Data(count: size + 1)
            let status = output.withUnsafeMutableBytes { dest in
                data.withUnsafeBytes { source in
                    stream.next_in = UnsafeMutablePointer(mutating: source.bindMemory(to: Bytef.self).baseAddress)
                    stream.avail_in = uInt(source.count)
                    stream.next_out = dest.bindMemory(to: Bytef.self).baseAddress
                    stream.avail_out = uInt(dest.count)
                    return inflate(&stream, Z_FINISH)
                }
            }
            guard status == Z_STREAM_END, stream.total_out == size, stream.total_in == data.count else { throw invalid }
            output.removeLast()
            return output
        }

        private static func parseBody(_ data: Data) throws -> String {
            // WordprocessingML does not use DTDs. Refuse declarations before constructing the parser.
            guard let xml = PreparationImporter.decodeText(data), !xml.contains("<!DOCTYPE") else { throw invalid }
            let delegate = WordBodyParser()
            let parser = XMLParser(data: data)
            parser.shouldProcessNamespaces = true
            parser.shouldResolveExternalEntities = false
            parser.delegate = delegate
            let success = parser.parse()
            if delegate.tooLarge { throw tooLong }
            guard success, delegate.sawBody else { throw invalid }
            return delegate.text
        }
    }

    private final class WordBodyParser: NSObject, XMLParserDelegate {
        private let namespaces = ["http://schemas.openxmlformats.org/wordprocessingml/2006/main",
                                  "http://purl.oclc.org/ooxml/wordprocessingml/main"]
        private var inBody = false
        private var inText = false
        private(set) var sawBody = false
        private(set) var tooLarge = false
        private(set) var text = ""
        private var scalarCount = 0

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                    qualifiedName: String?, attributes: [String: String]) {
            guard namespaces.contains(namespaceURI ?? "") else { return }
            if name == "body" { inBody = true; sawBody = true }
            guard inBody else { return }
            switch name {
            case "t": inText = true
            case "br", "cr": append("\n", parser)
            case "tab": append("\t", parser)
            default: break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if inText { append(string, parser) }
        }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            guard inBody, namespaces.contains(namespaceURI ?? "") else { return }
            switch name {
            case "body": inBody = false
            case "p": append("\n", parser)
            case "t": inText = false
            default: break
            }
        }

        private func append(_ string: String, _ parser: XMLParser) {
            // Bound intermediate text without repeatedly counting the whole accumulated string.
            scalarCount += string.unicodeScalars.count
            guard scalarCount <= maxCharacters * 4 else { tooLarge = true; parser.abortParsing(); return }
            text += string
        }
    }
}

/// The shared file contains the preparation only. The conversation archive and model settings
/// have separate schemas and are never consulted by this serializer.
struct PreparationPackage: FileDocument, Transferable {
    static let contentType = UTType(exportedAs: "cn.sidecue.preparation", conformingTo: .json)
    static let readableContentTypes = [contentType]
    static let fileExtension = "sidecueprep"
    let preparation: SessionPreparation

    private struct Envelope: Codable {
        let format: String
        let version: Int
        let preparation: SessionPreparation
    }

    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    init(preparation: SessionPreparation) { self.preparation = preparation }

    func encoded() throws -> Data {
        try Self.validate(preparation)
        let envelope = Envelope(format: Self.contentType.identifier, version: 1, preparation: preparation)
        let data = try JSONEncoder().encode(envelope)
        guard data.count <= PreparationImporter.maxBytes else { throw Failure("资料包超过 8 MB，请减少资料后再发送。") }
        return data
    }

    init(data: Data) throws {
        guard data.count <= PreparationImporter.maxBytes else { throw Failure("资料包超过 8 MB。") }
        struct Header: Decodable {
            let format: String
            let version: Int
        }
        let decoder = JSONDecoder()
        guard let header = try? decoder.decode(Header.self, from: data), header.format == Self.contentType.identifier else {
            throw Failure("无法识别这个资料包，请从言伴的「会话准备」重新导出。")
        }
        guard header.version == 1 else { throw Failure("此资料包的版本暂不支持，请更新言伴后重试。") }
        guard let envelope = try? decoder.decode(Envelope.self, from: data) else { throw Failure("资料包内容不完整，请重新导出。") }
        try Self.validate(envelope.preparation)
        self.preparation = envelope.preparation
    }

    private static func validate(_ preparation: SessionPreparation) throws {
        let documents = preparation.documents
        let answers = preparation.interview.preparedAnswers
        guard !preparation.isEmpty, preparation.topic.count <= 120, preparation.background.count <= 4_000,
              documents.count <= PreparationImporter.maxDocuments,
              documents.allSatisfy({ !$0.name.isEmpty && !$0.text.isEmpty && $0.text.count <= PreparationImporter.maxCharacters }),
              Set(documents.map(\.id)).count == documents.count, Set(answers.map(\.id)).count == answers.count,
              answers.allSatisfy({ !$0.question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                                   !$0.answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }),
              preparation.interview.languageValidationError == nil else {
            throw Failure("请检查资料包的主题、文档、预设问答与回答偏好。")
        }
    }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw Failure("请选择单个言伴资料包。") }
        try self.init(data: data)
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        try FileWrapper(regularFileWithContents: encoded())
    }

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: contentType) { packet in try packet.encoded() }
            .suggestedFileName("言伴会前资料.sidecueprep")
    }
}
