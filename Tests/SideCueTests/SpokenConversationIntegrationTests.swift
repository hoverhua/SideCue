import AVFoundation
import Speech
import XCTest
@testable import SideCue

final class SpokenConversationIntegrationTests: XCTestCase {
    @MainActor
    func testOverlappingSpeechAndGroundedFollowUp() async throws {
        guard ProcessInfo.processInfo.environment["SIDECUE_SPEECH_INTEGRATION"] == "1" else {
            throw XCTSkip("Set SIDECUE_SPEECH_INTEGRATION=1 to run with preinstalled Mandarin speech assets.")
        }
        guard #available(macOS 26, *), SpeechTranscriber.isAvailable,
              let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "zh-CN")),
              await SpeechTranscriber.installedLocales.contains(locale) else {
            throw XCTSkip("Requires the installed Mandarin speech model.")
        }

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let suite = "SideCue.tests." + dir.lastPathComponent
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: dir)
        }
        let archive = SessionArchive(url: dir.appendingPathComponent("conversation.json"))
        var followUpPrompt = ""
        let store = SessionStore(archive: archive, defaults: defaults) { turns, question, _, preparation, onText in
            if turns.filter({ $0.speaker == .other }).count == 1 {
                // An intentionally different cue establishes what the user did not say.
                onText("我们选周一开会。")
            } else {
                followUpPrompt = try CueProvider.makePrompt(history: turns, questionID: question, limit: 12000, preparation: preparation)
                onText("收到")
            }
        }
        store.newSession()
        let id = try XCTUnwrap(store.selectedID)
        var partials: Set<Speaker> = []
        var errors: [String] = []
        let decoder = try await AnalyzerTranscription.make(locale: locale) { event in
            if !event.isFinal { partials.insert(event.speaker) }
            store.receive(event, sessionID: id)
        } onError: { errors.append($0) }
        defer { decoder.cancel(); store.shutdown() }

        let question = try synthesize("我们哪天开会？", in: dir)
        let answer = try synthesize("我的决定是星期五开会。", in: dir)
        let followUp = try synthesize("请问我们刚才约定的会议日期是哪一天？", in: dir)

        let questionStart = Date()
        let answerStart = questionStart.addingTimeInterval(0.6)
        for i in 0..<200 {
            try feed(question, starting: questionStart, to: decoder, as: .other)
            if i >= 12 { try feed(answer, starting: answerStart, to: decoder, as: .me) }
            decoder.tick()
            try await Task.sleep(nanoseconds: 50_000_000)
            if question.framePosition == question.length && answer.framePosition == answer.length { break }
        }
        for _ in 0..<125 {
            decoder.tick()
            if store.current?.turns.count == 2, store.current?.cues.first?.state == .ready { break }
            try await Task.sleep(nanoseconds: 80_000_000)
        }
        XCTAssertTrue(errors.isEmpty, errors.joined())
        XCTAssertEqual(partials, [.other, .me])
        let first = try XCTUnwrap(store.current)
        XCTAssertEqual(first.turns.map(\.speaker), [.other, .me], first.turns.map(\.text).joined())
        XCTAssertTrue(first.turns.last?.text.contains("五") == true)
        XCTAssertEqual(first.cues.first?.text, "我们选周一开会。")

        let followUpStart = Date()
        while followUp.framePosition < followUp.length {
            try feed(followUp, starting: followUpStart, to: decoder, as: .other)
            decoder.tick()
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        for _ in 0..<300 {
            decoder.tick()
            if let cues = store.current?.cues, cues.count == 2, cues.last?.state == .ready { break }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        let saved = try XCTUnwrap(archive.load().first)
        let cue = try XCTUnwrap(saved.cues.last)
        XCTAssertTrue(errors.isEmpty, errors.joined())
        XCTAssertEqual(saved.turns.count, 3, saved.turns.map(\.text).joined())
        XCTAssertEqual(saved.cues.count, 2)
        XCTAssertEqual(cue.state, .ready)
        let evidence = "Synthetic transcripts: \(saved.turns.map(\.text)); follow-up input: \(followUpPrompt); cue: \(cue.text)"
        print(evidence)
        XCTAssertFalse(followUpPrompt.contains("周一"), evidence)
        XCTAssertTrue(["星期五", "周五", "礼拜五"].contains(where: followUpPrompt.contains), evidence)
        XCTAssertFalse(["周一", "星期一", "礼拜一"].contains(where: followUpPrompt.contains), evidence)
    }

    private func synthesize(_ text: String, in dir: URL) throws -> AVAudioFile {
        let url = dir.appendingPathComponent(UUID().uuidString + ".aiff")
        let speech = Process()
        speech.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        speech.arguments = ["-v", "Tingting", "-r", "165", "-o", url.path, text]
        try speech.run()
        speech.waitUntilExit()
        guard speech.terminationStatus == 0 else { throw XCTSkip("Requires the installed Tingting voice.") }
        return try AVAudioFile(forReading: url)
    }

    @MainActor
    private func feed(_ file: AVAudioFile, starting start: Date, to decoder: AudioTranscribing, as speaker: Speaker) throws {
        guard file.framePosition < file.length else { return }
        let frames = AVAudioFrameCount(file.processingFormat.sampleRate * 0.05)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames))
        // The file is continuous PCM. Task scheduling delays must not create gaps in its capture clock.
        let timestamp = start.addingTimeInterval(Double(file.framePosition) / file.processingFormat.sampleRate)
        try file.read(into: buffer, frameCount: frames)
        decoder.append(buffer, speaker: speaker, at: timestamp)
    }
}
