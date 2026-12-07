import AVFoundation
import XCTest
@testable import SideCue

@MainActor
final class ManualVoiceFallbackTests: XCTestCase {
    private func voicedBuffer(length: AVAudioFrameCount) throws -> AVAudioPCMBuffer {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        let frame = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: length))
        frame.frameLength = length
        frame.floatChannelData![0].update(repeating: 0.1, count: Int(length))
        return frame
    }

    func testFailedVerificationHandsOffAllAudioInOrderIncludingRemainder() async throws {
        // An empty profile forces an extractor failure without synthesizing speech or opening a microphone.
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let profile = RoomVoiceProfile(storageURL: file)
        let frame = try voicedBuffer(length: 800)
        let dates = (0..<63).map { Date(timeIntervalSince1970: Double($0) * 0.05) }
        var received: [Date] = []
        var errors: [String] = []
        let router = profile.makeRouter { _, speaker, date in
            XCTAssertEqual(speaker, .me)
            received.append(date)
        }
        router.manualSpeaker = .me
        router.onError = { errors.append($0) }
        for date in dates { router.append(frame, at: date) }
        await router.finish()
        XCTAssertEqual(received, dates)
        XCTAssertEqual(errors.count, 1)
    }

    func testManualSwitchDeliversQueuedFramesOnce() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let frame = try voicedBuffer(length: 1_600)
        let dates = (0..<18).map { Date(timeIntervalSince1970: Double($0) * 0.1) }
        var received: [Date] = []
        let router = RoomVoiceProfile(storageURL: file).makeRouter { _, _, date in received.append(date) }
        router.onError = { XCTFail($0) }
        for date in dates { router.append(frame, at: date) }
        router.finishManually()
        await Task.yield()
        await router.finish()
        XCTAssertEqual(received, dates)
    }

    func testShortTailDoesNotAttemptInvalidEmbedding() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let frame = try voicedBuffer(length: 3_900)
        var frames = 0
        let router = RoomVoiceProfile(storageURL: file).makeRouter { buffer, _, _ in frames += Int(buffer.frameLength) }
        router.onError = { XCTFail($0) }
        router.append(frame, at: Date())
        await router.finish()
        XCTAssertEqual(frames, 3_900)
    }

    func testOwnerMatchRequiresNewEvidenceAfterPause() async {
        var matcher = RoomSpeakerMatcher()
        let origin = Date(timeIntervalSince1970: 0)
        func role(_ score: Float?, from start: Double, to end: Double) -> Speaker {
            matcher.role(score: score, speechStart: origin.addingTimeInterval(start),
                         speechEnd: origin.addingTimeInterval(end))
        }
        XCTAssertEqual(role(0.58, from: 0, to: 1), .other)
        XCTAssertEqual(role(0.67, from: 1.1, to: 2), .me)
        XCTAssertEqual(role(0.52, from: 2.1, to: 3), .me)
        XCTAssertEqual(matcher.role(score: nil, speechStart: nil, speechEnd: nil), .me)
        XCTAssertEqual(role(0.57, from: 3.5, to: 4), .other)
        XCTAssertEqual(role(0.61, from: 4, to: 5), .other)
        XCTAssertEqual(role(0.68, from: 5.1, to: 6), .me)
        XCTAssertEqual(role(0.40, from: 6.05, to: 7), .other)
    }

    func testManualPreferenceSurvivesRestartAndCanBeReenabled() async throws {
        let name = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let archive = SessionArchive(url: FileManager.default.temporaryDirectory.appendingPathComponent(name))
        let store = SessionStore(archive: archive, defaults: defaults)
        XCTAssertTrue(store.voiceAutomaticEnabled)
        store.setVoiceAutomaticEnabled(false)
        let reopened = SessionStore(archive: archive, defaults: defaults)
        XCTAssertFalse(reopened.voiceAutomaticEnabled)
        XCTAssertFalse(reopened.automaticVoiceReady)
        reopened.setVoiceAutomaticEnabled(true)
        XCTAssertTrue(SessionStore(archive: archive, defaults: defaults).voiceAutomaticEnabled)
    }
}
