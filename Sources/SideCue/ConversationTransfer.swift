import CryptoKit
import Foundation

struct ImportedRecordInfo: Codable {
    let sourceID: UUID
    let sourceTitle: String
    let fingerprint: String
    let review: InterviewPracticeStore.SavedReview?
}

struct ConversationPackage {
    struct Record: Codable {
        let id: UUID
        let title: String
        let createdAt: Date
        let isExample: Bool?
        let turns: [SpokenTurn]
        let cues: [Cue]
        let review: InterviewReport?

        func conversation() -> Conversation {
            Conversation(id: id, title: title, createdAt: createdAt, turns: turns, cues: cues, isExample: isExample ?? false)
        }
    }

    private struct Envelope: Codable {
        let format: String
        let version: Int
        let record: Record
    }

    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    private static let format = "cn.sidecue.session-record"
    let record: Record

    init(session: Conversation, review: InterviewReport?) {
        let suggestions = session.cues.compactMap { cue -> Cue? in
            guard cue.state != .failed, !cue.text.isEmpty else { return nil }
            var result = cue
            if result.state == .generating { result.state = .interrupted }
            return result
        }
        let source = session.importedRecord
        let title = source.flatMap { session.title == $0.sourceTitle + "（导入副本）" ? $0.sourceTitle : nil } ?? session.title
        record = Record(id: source?.sourceID ?? session.id, title: title,
                        createdAt: session.createdAt, isExample: session.isExample ? true : nil,
                        turns: session.turns, cues: suggestions, review: review)
    }

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        try validate()
        let data = try encoder.encode(Envelope(format: Self.format, version: 1, record: record))
        guard data.count <= PreparationImporter.maxBytes else { throw Failure("会话记录包超过 8 MB。") }
        return data
    }

    func fingerprint() throws -> String {
        try SHA256.hash(data: encoded()).map { String(format: "%02x", $0) }.joined()
    }

    init(data: Data) throws {
        guard data.count <= PreparationImporter.maxBytes else { throw Failure("会话记录包超过 8 MB。") }
        struct Header: Decodable {
            let format: String
            let version: Int
        }
        let decoder = JSONDecoder()
        guard let header = try? decoder.decode(Header.self, from: data), header.format == Self.format else {
            throw Failure("无法识别此文件，请选择言伴会话记录包。")
        }
        guard header.version == 1 else { throw Failure("请更新言伴后再打开这个版本的记录包。") }
        guard let envelope = try? decoder.decode(Envelope.self, from: data) else { throw Failure("会话记录包内容不完整。") }
        record = envelope.record
        try validate()
    }

    private func validate() throws {
        guard !record.turns.isEmpty, !record.title.isEmpty,
              record.turns.allSatisfy({ !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }),
              zip(record.turns, record.turns.dropFirst()).allSatisfy({ $0.date <= $1.date }),
              Set(record.turns.map(\.id)).count == record.turns.count,
              Set(record.cues.map(\.id)).count == record.cues.count else { throw Failure("记录中的发言或回答标识无效。") }
        let questions = Set(record.turns.lazy.filter { $0.speaker == .other }.map(\.id))
        guard record.cues.allSatisfy({ questions.contains($0.questionID) && !$0.text.isEmpty &&
            ($0.state == .ready || $0.state == .interrupted) }) else { throw Failure("回答与提问未能匹配。") }
        if let review = record.review {
            let source = String(decoding: try JSONEncoder().encode(review), as: UTF8.self)
            _ = try InterviewPrompts.report(source, turns: record.turns, lines: InterviewPrompts.lines(record.turns, forReview: true))
        }
    }
}
