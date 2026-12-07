import AVFoundation
import CoreMedia
import Foundation
import Speech

@available(macOS 26, iOS 26, *)
@MainActor
final class AnalyzerTranscription: AudioTranscribing {
    var maximumBatchDelay: TimeInterval = 0
    private let mine: Lane
    private let theirs: Lane
    private init(mine: Lane, theirs: Lane) { self.mine = mine; self.theirs = theirs }

    static func make(locale: Locale, onEvent: @escaping (SpeechEvent) -> Void,
                     onError: @escaping (String) -> Void) async throws -> AnalyzerTranscription {
        let modules = (0..<2).map { _ in SpeechTranscriber(locale: locale, preset: .progressiveTranscription) }
        if let installation = try await AssetInventory.assetInstallationRequest(supporting: [modules[0]]) {
            try await installation.downloadAndInstall()
        }
        try Task.checkCancellation()
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [modules[0]]) else {
            throw CaptureFailure("本机语音模型没有可用的音频格式。")
        }
        let origin = Date()
        let mine = Lane(transcriber: modules[0], speaker: .me, format: format, origin: origin, onEvent: onEvent, onError: onError)
        let theirs = Lane(transcriber: modules[1], speaker: .other, format: format, origin: origin, onEvent: onEvent, onError: onError)
        do {
            try await mine.start()
            try await theirs.start()
            return AnalyzerTranscription(mine: mine, theirs: theirs)
        } catch {
            mine.cancel()
            theirs.cancel()
            throw error
        }
    }

    private func lane(_ speaker: Speaker) -> Lane { speaker == .me ? mine : theirs }
    func append(_ buffer: AVAudioPCMBuffer, speaker: Speaker, at date: Date) { lane(speaker).append(buffer, at: date) }
    func tick() { mine.tick(maximumBatchDelay); theirs.tick(maximumBatchDelay) }
    func endUtterance(speaker: Speaker) { lane(speaker).seal() }
    func beginFinishing() { mine.finish(); theirs.finish() }
    var isFinished: Bool { mine.isFinished && theirs.isFinished }
    func cancel() { mine.cancel(); theirs.cancel() }

    @MainActor
    private final class Lane {
        let transcriber: SpeechTranscriber
        let analyzer: SpeechAnalyzer
        let speaker: Speaker
        let format: AVAudioFormat
        let origin: Date
        let pipe = AsyncStream<AnalyzerInput>.makeStream(bufferingPolicy: .bufferingOldest(1024))
        let onEvent: (SpeechEvent) -> Void
        let onError: (String) -> Void
        var converter: AVAudioConverter?
        var resultTask: Task<Void, Never>?
        var finishing = false
        var isFinished = false
        // SpeechTranscriber may finalize several short phrases in the middle
        // of a single spoken question. Keep those phrases together until a
        // quiet boundary on this input, independent of the other speaker.
        private final class Turn {
            let id = UUID()
            let startsAfter: Double
            var end: Double?
            init(startsAfter: Double = -.infinity) { self.startsAfter = startsAfter }
            var onset: Date?
            var firstSound: Double?
            var lastSound: Double?
            struct Phrase {
                let range: CMTimeRange
                let text: String
            }
            var phrases: [Phrase] = []
            var published = false
            var lastPublication = ""
        }
        private var turns = [Turn()]
        var lastVoice: Date?
        var lastText: Date?
        var lastInputEnd: Date?
        var lastCapturedVoice: Date?
        var lastVoicedFrame: Int64?
        var latestCaptured: Date?
        var nextFrame: Int64?

        init(transcriber: SpeechTranscriber, speaker: Speaker, format: AVAudioFormat, origin: Date,
             onEvent: @escaping (SpeechEvent) -> Void, onError: @escaping (String) -> Void) {
            self.transcriber = transcriber
            self.speaker = speaker
            self.format = format
            self.origin = origin
            self.onEvent = onEvent
            self.onError = onError
            analyzer = SpeechAnalyzer(modules: [transcriber], options: .init(priority: .userInitiated, modelRetention: .whileInUse))
        }

        func start() async throws {
            try await analyzer.prepareToAnalyze(in: format)
            try await analyzer.start(inputSequence: pipe.stream)
            resultTask = Task { [weak self, transcriber] in
                do {
                    for try await result in transcriber.results {
                        guard let self, !Task.isCancelled else { return }
                        self.receive(result)
                    }
                } catch {
                    if !Task.isCancelled { self?.onError("本机语音识别中断。\(error.localizedDescription)") }
                }
                if let self, !Task.isCancelled {
                    for turn in self.turns { self.publish(turn, final: true) }
                    self.isFinished = true
                }
            }
        }

        private func receive(_ result: SpeechTranscriber.Result) {
            let start = result.range.start.seconds
            guard let turn = turns.first(where: { turn in
                start > turn.startsAfter && (turn.end.map { start <= $0 } ?? true)
            }), let firstSound = turn.firstSound, let lastSound = turn.lastSound,
                result.range.end.seconds >= firstSound - 0.25,
                start <= lastSound + 0.3 else { return }
            let phrase = String(result.text.characters)
            turn.onset = turn.onset ?? origin.addingTimeInterval(start)
            // Some volatile results become final implicitly when a newer range
            // begins. Replace just the revised audio range and retain its peers.
            turn.phrases.removeAll {
                $0.range.start == result.range.start ||
                ($0.range.start < result.range.end && result.range.start < $0.range.end)
            }
            turn.phrases.append(.init(range: result.range, text: phrase))
            turn.phrases.sort { $0.range.start < $1.range.start }
            if turn === turns.last { lastText = Date() }
            publish(turn, final: false)
        }

        private func joined(_ left: String, _ right: String) -> String {
            guard let a = left.last, let b = right.first else { return left + right }
            let space = a.isASCII && b.isASCII && (a.isLetter || a.isNumber) && (b.isLetter || b.isNumber)
            return left + (space ? " " : "") + right
        }

        private func publish(_ turn: Turn, final: Bool) {
            guard !turn.published, let onset = turn.onset else { return }
            let text = turn.phrases.reduce("") { joined($0, $1.text) }.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, final || turn.lastPublication != text else { return }
            turn.lastPublication = text
            if final { turn.published = true }
            onEvent(SpeechEvent(speaker: speaker, text: text, isFinal: final, id: turn.id, date: onset))
        }

        func append(_ buffer: AVAudioPCMBuffer, at date: Date) {
            guard !finishing else { return }
            do {
                guard let converted = try convert(buffer) else { return }
                let rate = CMTimeScale(format.sampleRate)
                let capturedFrame = max(0, Int64((date.timeIntervalSince(origin) * format.sampleRate).rounded()))
                // Keep consecutive audio sample-accurate; preserve real gaps when
                // the room mic is routed away or no system audio is being played.
                let expected = nextFrame ?? capturedFrame
                let start = capturedFrame - expected > Int64(format.sampleRate * 0.18) ? capturedFrame : expected
                let timestamp = CMTime(value: start, timescale: rate)
                if case .dropped = pipe.continuation.yield(AnalyzerInput(buffer: converted, bufferStartTime: timestamp)) {
                    throw CaptureFailure("本机语音识别处理速度不足，请关闭其他占用资源的应用后重试。")
                }
                nextFrame = start + Int64(converted.frameLength)
                lastInputEnd = Date()
                latestCaptured = date
                let level = buffer.signalLevel
                // A lane can receive only trailing silence after the room speaker
                // changes. Suppress recognizer guesses wholly outside audible PCM.
                if level > 0.0007, let turn = turns.last {
                    turn.firstSound = turn.firstSound ?? timestamp.seconds
                    turn.lastSound = Double(start + Int64(converted.frameLength)) / format.sampleRate
                }
                if level > 0.0025 {
                    lastVoice = Date()
                    lastCapturedVoice = date
                    lastVoicedFrame = nextFrame
                }
            } catch { onError(error.localizedDescription) }
        }

        private func convert(_ input: AVAudioPCMBuffer) throws -> AVAudioPCMBuffer? {
            if input.format == format { return input }
            if converter?.inputFormat != input.format {
                converter = AVAudioConverter(from: input.format, to: format)
                converter?.primeMethod = .none
            }
            guard let converter else { throw CaptureFailure("无法转换当前设备的音频格式。") }
            let capacity = ceil(Double(input.frameLength) * format.sampleRate / input.format.sampleRate) + 32
            guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(capacity)) else {
                throw CaptureFailure("无法分配语音缓冲区。")
            }
            var error: NSError?
            var sent = false
            let status = converter.convert(to: output, error: &error) { _, state in
                if sent { state.pointee = .noDataNow; return nil }
                sent = true
                state.pointee = .haveData
                return input
            }
            if let error { throw error }
            guard status != .error else { throw CaptureFailure("无法转换语音采样率。") }
            return output.frameLength > 0 ? output : nil
        }

        func tick(_ batchDelay: TimeInterval) {
            let now = Date()
            let quiet = lastVoice.map { now.timeIntervalSince($0) > 0.9 + batchDelay } ?? false
            let capturedSilence = lastCapturedVoice.flatMap { voice in latestCaptured.map { $0.timeIntervalSince(voice) } } ?? 0
            // A fan or persistent background sound may exceed the energy gate
            // after the recognizer has stopped finding new words.
            let noNewWords = lastText.map { now.timeIntervalSince($0) > 2.2 + batchDelay } ?? false
            if quiet || capturedSilence > 0.9 || noNewWords { seal() }
        }

        func seal() {
            guard !finishing, lastVoice != nil || lastText != nil, let lastFrame = nextFrame, lastFrame > 0 else { return }
            lastVoice = nil
            lastCapturedVoice = nil
            lastText = nil
            let audibleEnd = min(lastFrame, lastVoicedFrame ?? lastFrame)
            lastVoicedFrame = nil
            var nextFrame = lastFrame
            // A muted app can stop delivering system buffers altogether. Give
            // the analyzer the actual trailing silence before forcing its end.
            if let end = lastInputEnd {
                let count = AVAudioFrameCount(min(1.0, max(0, Date().timeIntervalSince(end))) * format.sampleRate)
                if count > 0, let silence = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count) {
                    silence.frameLength = count
                    for buffer in UnsafeMutableAudioBufferListPointer(silence.mutableAudioBufferList) {
                        if let data = buffer.mData { memset(data, 0, Int(buffer.mDataByteSize)) }
                    }
                    let start = CMTime(value: nextFrame, timescale: CMTimeScale(format.sampleRate))
                    pipe.continuation.yield(AnalyzerInput(buffer: silence, bufferStartTime: start))
                    nextFrame += Int64(count)
                    self.nextFrame = nextFrame
                }
            }
            guard let turn = turns.last else { return }
            let through = CMTime(value: nextFrame - 1, timescale: CMTimeScale(format.sampleRate))
            turn.end = through.seconds
            turns.append(Turn(startsAfter: through.seconds))
            Task { [weak self, analyzer] in
                do {
                    // The decoder retains a lookahead window. Asking it to
                    // consume the very last silent sample would stall when a
                    // muted system app no longer supplies any further buffers.
                    let speechEnd = CMTime(value: max(0, audibleEnd - 1), timescale: through.timescale)
                    try await analyzer.finalize(through: speechEnd)
                    // The API guarantees publication to the result stream, whose
                    // consumer may be scheduled just after finalize() returns.
                    try await Task.sleep(nanoseconds: 150_000_000)
                    guard let self, !self.finishing else { return }
                    self.publish(turn, final: true)
                    self.turns.removeAll { $0 === turn }
                } catch { if self?.finishing == false { self?.onError("语音分段失败。\(error.localizedDescription)") } }
            }
        }

        func finish() {
            guard !finishing else { return }
            guard nextFrame != nil else { cancel(); return }
            finishing = true
            pipe.continuation.finish()
            Task { [weak self, analyzer] in
                do { try await analyzer.finalizeAndFinishThroughEndOfInput() }
                catch { if self?.isFinished == false { self?.onError("语音收尾失败。\(error.localizedDescription)") } }
            }
        }

        func cancel() {
            finishing = true
            isFinished = true
            resultTask?.cancel()
            pipe.continuation.finish()
            Task { [analyzer] in await analyzer.cancelAndFinishNow() }
        }
    }
}
