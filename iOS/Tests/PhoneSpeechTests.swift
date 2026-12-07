import AVFoundation
import XCTest
@testable import SideCueMobile

@MainActor
final class PhoneSpeechTests: XCTestCase {
    private func transcribeFixture(_ name: String, fileExtension: String) async throws -> [SpeechEvent] {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: name, withExtension: fileExtension))
        let file = try AVAudioFile(forReading: url)
        var finalEvents: [SpeechEvent] = []
        var failure: String?
        let decoder = try await PhoneMandarinTranscription.make(onEvent: { event in
            if event.isFinal { finalEvents.append(event) }
        }, onError: { failure = $0 })
        defer { decoder.cancel() }

        let origin = Date()
        while file.framePosition < file.length {
            let date = origin.addingTimeInterval(Double(file.framePosition) / file.processingFormat.sampleRate)
            let chunk = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 1600))
            try file.read(into: chunk, frameCount: 1600)
            decoder.append(chunk, speaker: .other, at: date)
        }
        decoder.beginFinishing()
        for _ in 0..<600 where !decoder.isFinished { try await Task.sleep(nanoseconds: 50_000_000) }
        XCTAssertTrue(decoder.isFinished)
        XCTAssertNil(failure)
        return finalEvents
    }

    func testMixedLanguageKafkaAndAnOrdinaryMandarinQuestion() async throws {
        // Samantha says “Kafka” followed by Tingting’s Mandarin question. Tingting then
        // asks about an exam and the author Franz Kafka. Silence separates the three turns.
        let finalEvents = try await transcribeFixture("KafkaInterview", fileExtension: "wav")
        XCTAssertEqual(finalEvents.map { $0.text.filter { $0.isLetter || $0.isNumber } },
                       ["Kafka的可用性是什么", "面试考不考可用性设计", "卡夫卡的小说叫什么"])

        // Verify the same question reaches the answer provider without making a network request.
        let first = try XCTUnwrap(finalEvents.first)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var requestedText: String?
        let archive = SessionArchive(url: folder.appendingPathComponent("history.json"))
        let store = SessionStore(archive: archive, defaults: defaults) { history, id, _, _, emit in
            requestedText = history.first { $0.id == id }?.text
            emit("回答")
        }
        store.newSession()
        store.receive(first, sessionID: try XCTUnwrap(store.selectedID))
        for _ in 0..<100 where requestedText == nil { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(store.current?.cues.first?.questionID, first.id)
        XCTAssertEqual(requestedText, first.text)
    }

    func testSpokenDatabaseNamesAndTransactionIsolation() async throws {
        // Synthesized MySQL question at original speed, then at 106% / 94% with
        // seeded noise (26 / 30 dB SNR). A SQL question and ordinary Mandarin follow.
        let events = try await transcribeFixture("DatabaseInterview", fileExtension: "m4a")
        let words = events.map { $0.text.filter { $0.isLetter || $0.isNumber } }
        XCTAssertEqual(words.count, 5, "\(words)")
        for question in words.prefix(3) {
            XCTAssertTrue(["MySQL的事务隔离级别有哪些", "MySQL事务隔离级别有哪些"].contains(question), question)
        }
        XCTAssertEqual(Array(words.suffix(2)), ["SQL查询的执行计划怎么看", "新事物的出现要结合客观条件来看"])
    }

    func testTechnicalNamesKeepOrdinaryMandarinAndIdentifiersIntact() {
        let format = PhoneMandarinTranscription.formatTranscript
        XCTAssertEqual(format("卡夫卡的分区怎么扩容"), "Kafka的分区怎么扩容")
        for original in ["卡夫卡的小说", "面试考不考可用性设计", "KAFKA_HOME",
                         "MySQL 描述的事物很多", "MySQL 是五个隔离级别吗", "事物隔离级别", "my SQL notes",
                         "TEAM_My S Q L 的事物隔离级别", "My S Q L_HELPER 的事物隔离级别",
                         "preMySQL 的事物隔离级别", "S Q L_HELPER 查询", "ordinary.S Q L 查询"] {
            XCTAssertEqual(format(original), original)
        }
    }

    func testOneEnrolledVoiceAndTwoGuestsOnOneMicrophoneStream() async throws {
        // Four six-second slots of synthesized Mandarin. The first enrolls Tingting.
        // Eddy, Tingting and Meijia then say the same sentence, with a pause between turns.
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "MandarinSpeakerCheck", withExtension: "m4a"))
        let audio = try AVAudioFile(forReading: url)
        let format = audio.processingFormat
        let rate = Int(format.sampleRate)
        let slot = AVAudioFrameCount(6 * rate)
        let reference = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: slot))
        try audio.read(into: reference, frameCount: slot)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let profileURL = folder.appendingPathComponent("voice.json")
        let profile = RoomVoiceProfile(storageURL: profileURL)
        try await profile.store(samples: downmix(reference), rate: rate)

        let restored = RoomVoiceProfile(storageURL: profileURL)
        XCTAssertTrue(restored.enrolled)
        let expected: [Speaker] = [.other, .me, .other]
        var voiced = [Int](repeating: 0, count: expected.count)
        var correct = voiced
        var delivered = 0
        let origin = Date(timeIntervalSinceReferenceDate: 0)
        let router = restored.makeRouter { buffer, role, date in
            delivered += Int(buffer.frameLength)
            guard buffer.signalLevel > 0.005 else { return }
            let index = Int((date.timeIntervalSince(origin) * Double(rate)).rounded()) / Int(slot)
            guard expected.indices.contains(index) else { return XCTFail("Unexpected audio timestamp") }
            voiced[index] += Int(buffer.frameLength)
            if role == expected[index] { correct[index] += Int(buffer.frameLength) }
        }
        router.onError = { XCTFail($0) }
        let chunk = AVAudioFrameCount(rate / 25)
        var sent = 0
        while audio.framePosition < audio.length {
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunk))
            try audio.read(into: buffer, frameCount: chunk)
            router.append(buffer, at: origin.addingTimeInterval(Double(sent) / Double(rate)))
            sent += Int(buffer.frameLength)
            try await Task.sleep(nanoseconds: 6_000_000)
        }
        await router.finish()
        XCTAssertEqual(delivered, sent)
        for index in expected.indices {
            XCTAssertGreaterThan(voiced[index], rate, "Missing speech in slot \(index)")
            XCTAssertGreaterThan(Double(correct[index]) / Double(voiced[index]), 0.9,
                                 "Speaker \(index) should be \(expected[index])")
        }
        restored.forget()
        XCTAssertFalse(RoomVoiceProfile(storageURL: profileURL).enrolled)
    }

    func testMandarinAudioRecordsTheQuestionAndActualReply() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let suite = "SideCueSpeechTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var followUpPrompt = ""
        let store = SessionStore(archive: SessionArchive(url: directory.appendingPathComponent("history.json")),
                                 defaults: defaults) { history, question, _, preparation, emit in
            if history.filter({ $0.speaker == .other }).count == 1 {
                emit("建议星期一开始工作。")
            } else {
                followUpPrompt = try CueProvider.makePrompt(history: history, questionID: question, limit: 12000, preparation: preparation)
                emit("收到")
            }
        }
        store.newSession()
        let sessionID = try XCTUnwrap(store.selectedID)
        var partials = Set<Speaker>(), failure: String?
        let decoder = try await PhoneMandarinTranscription.make(onEvent: { event in
            if !event.isFinal { partials.insert(event.speaker) }
            store.receive(event, sessionID: sessionID)
        }, onError: { failure = $0 })
        defer { decoder.cancel() }

        // Two test-only synthesized Mandarin voices. Feed file samples, never a live microphone.
        var date = Date()
        for (name, speaker) in [("MandarinQuestion", Speaker.other), ("MandarinReply", .me)] {
            let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: name, withExtension: "m4a"))
            let file = try AVAudioFile(forReading: url)
            while file.framePosition < file.length {
                let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 1600))
                try file.read(into: buffer, frameCount: 1600)
                decoder.append(buffer, speaker: speaker, at: date)
                date.addTimeInterval(Double(buffer.frameLength) / file.processingFormat.sampleRate)
            }
            decoder.endUtterance(speaker: speaker)
        }
        decoder.beginFinishing()
        for _ in 0..<600 where !decoder.isFinished { try await Task.sleep(nanoseconds: 50_000_000) }
        XCTAssertTrue(decoder.isFinished)
        XCTAssertNil(failure)
        let session = try XCTUnwrap(store.current)
        XCTAssertEqual(partials, [.me, .other])
        XCTAssertEqual(session.turns.map(\.speaker), [.other, .me])
        XCTAssertTrue(session.turns.first?.text.contains("工作") == true, session.turns.description)
        let reply = try XCTUnwrap(session.turns.last?.text)
        XCTAssertTrue(reply.contains("星期三") || reply.contains("周三"), reply)
        XCTAssertTrue(reply.contains("设备"), reply)
        XCTAssertFalse(reply.contains("星期一"), reply)
        XCTAssertEqual(session.cues.first?.text, "建议星期一开始工作。")
        store.addText("刚才定的是星期几开始工作？", speaker: .other)
        for _ in 0..<1800 where store.current?.cues.last?.state == .generating {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        let followUp = try XCTUnwrap(store.current?.cues.last)
        XCTAssertEqual(followUp.state, .ready, followUp.text)
        XCTAssertTrue(followUpPrompt.contains(reply), followUpPrompt)
        XCTAssertFalse(followUpPrompt.contains("建议星期一"), followUpPrompt)
    }
}
