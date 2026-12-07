import AVFoundation
import XCTest
@testable import SideCue

final class RoomVoiceTests: XCTestCase {
    // Run after scripts/prepare-voice.sh with SIDECUE_TEST_VOICE=1 swift test --filter RoomVoiceTests.
    @MainActor
    func testEnrolledVoiceAndOtherVoiceShareOneAudioStream() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SIDECUE_TEST_VOICE"] == "1",
                          "Opt in for local speech synthesis and the CAM++ integration test.")
        try XCTSkipUnless(RoomVoiceProfile.available, "Run scripts/prepare-voice.sh first.")
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: temp) }
        func synthesize(_ name: String, voice: String, words: String) throws -> AVAudioFile {
            let file = temp.appendingPathComponent(name + ".wav")
            let say = Process()
            say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
            say.arguments = ["-v", voice, "-o", file.path, "--file-format=WAVE", "--data-format=LEI16@16000", words]
            try say.run()
            say.waitUntilExit()
            XCTAssertEqual(say.terminationStatus, 0)
            return try AVAudioFile(forReading: file)
        }
        let reference = try synthesize("enrollment", voice: "Tingting", words: "大家好，今天的天气稍微有点凉，我正在做一个关于实时对话的语音测试。")
        let other = try synthesize("question", voice: "Eddy (中文（中国大陆）)", words: "我们什么时候开始工作？")
        let mine = try synthesize("actual", voice: "Tingting", words: "我选择周三开始试点，因为设备周二才到。")
        let enroll = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: reference.processingFormat, frameCapacity: AVAudioFrameCount(reference.length)))
        try reference.read(into: enroll)
        let values = try XCTUnwrap(enroll.floatChannelData?[0])
        let file = temp.appendingPathComponent("profile.json")
        let original = RoomVoiceProfile(storageURL: file)
        try await original.store(samples: Array(UnsafeBufferPointer(start: values, count: Int(enroll.frameLength))), rate: 16000)
        let profile = RoomVoiceProfile(storageURL: file)
        XCTAssertTrue(profile.enrolled)

        var inputFrames = 0
        var outputFrames = 0
        var compared: [Speaker: Int] = [:]
        var correct: [Speaker: Int] = [:]
        var lastDate = Date.distantPast
        let origin = Date()
        var expectedRole: [Date: Speaker] = [:]
        let router = profile.makeRouter { buffer, role, date in
            XCTAssertGreaterThanOrEqual(date, lastDate)
            lastDate = date
            outputFrames += Int(buffer.frameLength)
            if let expected = expectedRole[date], buffer.signalLevel > 0.005 {
                compared[expected, default: 0] += 1
                if role == expected { correct[expected, default: 0] += 1 }
            }
        }
        router.onError = { XCTFail($0) }
        func send(_ buffer: AVAudioPCMBuffer, expecting speaker: Speaker) async throws {
            let date = origin.addingTimeInterval(Double(inputFrames) / 16000)
            expectedRole[date] = speaker
            inputFrames += Int(buffer.frameLength)
            router.append(buffer, at: date)
            try await Task.sleep(nanoseconds: 3_000_000)
        }
        for (speaker, source) in [(Speaker.other, other), (.me, mine)] {
            while source.framePosition < source.length {
                let frame = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: source.processingFormat, frameCapacity: 640))
                try source.read(into: frame, frameCount: 640)
                try await send(frame, expecting: speaker)
            }
            let quiet = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: source.processingFormat, frameCapacity: 640))
            quiet.frameLength = 640
            memset(quiet.floatChannelData![0], 0, 640 * MemoryLayout<Float>.size)
            for _ in 0..<14 { try await send(quiet, expecting: speaker) }
        }
        await router.finish()
        XCTAssertEqual(inputFrames, outputFrames)
        for speaker in Speaker.allCases {
            let total = try XCTUnwrap(compared[speaker])
            XCTAssertGreaterThan(Double(correct[speaker, default: 0]) / Double(total), 0.90)
        }
        profile.forget()
        XCTAssertFalse(RoomVoiceProfile(storageURL: file).enrolled)
    }
}
