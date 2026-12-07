import AVFoundation
import Foundation
import SherpaOnnxC

/// The C recognizer, its streams and their buffers are consumed in one ordered
/// worker. Neural inference never runs on the audio callback or UI thread.
@MainActor
final class PhoneMandarinTranscription: AudioTranscribing {
    var maximumBatchDelay: TimeInterval = 0
    private(set) var isFinished = false
    private var closing = false
    private var worker: Task<Void, Never>?
    private let pipe: AsyncStream<Command>.Continuation
    private let onError: (String) -> Void

    private enum Command: @unchecked Sendable {
        // AudioCapture transfers a private copy, which is only read by the worker.
        case audio(AVAudioPCMBuffer, Speaker, Date)
        case end(Speaker)
        case tick(Date, TimeInterval)
    }

    private struct ModelFiles: Sendable {
        let encoder, decoder, joiner, tokens: NSURL

        init?() {
            func resource(_ name: String) -> NSURL? {
                Bundle.main.url(forResource: name, withExtension: nil, subdirectory: "PhoneBilingual") as NSURL?
            }
            guard let encoder = resource("encoder.int8.onnx"), let decoder = resource("decoder.onnx"),
                  let joiner = resource("joiner.int8.onnx"), let tokens = resource("tokens.txt") else { return nil }
            self.encoder = encoder
            self.decoder = decoder
            self.joiner = joiner
            self.tokens = tokens
        }
    }

    static var available: Bool { ModelFiles() != nil }

    /// Normalize ambiguous names only when nearby speech identifies the technical meaning.
    nonisolated static func formatTranscript(_ decoded: String) -> String {
        var text = decoded.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.contains("卡") || text.contains("KAFKA") {
            let transcription = #"(?:卡夫卡|(?<![A-Za-z0-9_])(?i:Kafk)\s*卡)"#
            let technicalContext = #"(?=\s*(?:的\s*)?(?:高可用|可用性|分区|副本|集群|吞吐|消息队列|生产者|消费者组|消费组|数据一致性))"#
            let englishToken = #"(?<![A-Za-z0-9_])KAFKA(?![A-Za-z0-9_])"#
            text = text.replacingOccurrences(of: englishToken + "|" + transcription + technicalContext,
                                             with: "Kafka", options: .regularExpression)
        }
        if text.contains("Q") || text.contains("q") {
            let start = #"(?<![A-Za-z0-9_.-])"#
            let databaseContext = #"(?=[\h\p{Han}]{0,6}(?:事务|隔离级别|查询|数据库|索引|执行计划))"#
            text = text.replacingOccurrences(of: start + #"(?i:My\h+S\h*Q\h*L)"# + databaseContext,
                                             with: "MySQL", options: .regularExpression)
            let spokenSQL = #"(^|[\p{Han}，。！？：、,!:?]\h*)(?i:S\h+Q\h+L)(?=\h*(?:的\h*)?(?:查询|语句|执行计划))"#
            text = text.replacingOccurrences(of: spokenSQL, with: "$1SQL", options: .regularExpression)
            // Both homophones occur in audio replays of this database term. A mention of
            // MySQL alone is insufficient to change an ordinary occurrence of “事物”.
            let isolation = start + #"(MySQL\h*(?:(?:的|中的|里的)\h*)?)(?:事物|(?:则\h*)?是五)(?=\h*隔离级别)"#
            text = text.replacingOccurrences(of: isolation, with: "$1事务", options: .regularExpression)
        }
        return text
    }

    static func make(onEvent: @escaping (SpeechEvent) -> Void,
                     onError: @escaping (String) -> Void) async throws -> PhoneMandarinTranscription {
        guard let files = ModelFiles() else { throw CaptureFailure("缺少手机中英混合转写模型。") }
        let engine = try await Task.detached(priority: .userInitiated) {
            try Decoder(files: files)
        }.value
        try Task.checkCancellation()
        return PhoneMandarinTranscription(engine: engine, onEvent: onEvent, onError: onError)
    }

    private init(engine: Decoder, onEvent: @escaping (SpeechEvent) -> Void,
                 onError: @escaping (String) -> Void) {
        self.onError = onError
        let (stream, continuation) = AsyncStream<Command>.makeStream(bufferingPolicy: .bufferingOldest(450))
        pipe = continuation
        worker = Task.detached(priority: .userInitiated) { [weak self] in
            do {
                for await command in stream {
                    try Task.checkCancellation()
                    let events = try engine.process(command)
                    if !events.isEmpty { await self?.deliver(events, to: onEvent) }
                }
                try Task.checkCancellation()
                let events = engine.finishAll()
                await self?.deliver(events, to: onEvent)
                await self?.didFinish()
            } catch {
                if !Task.isCancelled { await self?.fail(error.localizedDescription) }
            }
        }
    }

    private func deliver(_ events: [SpeechEvent], to notify: (SpeechEvent) -> Void) {
        for event in events where !isFinished { notify(event) }
    }

    private func didFinish() { isFinished = true }

    private func fail(_ text: String) {
        guard !isFinished else { return }
        cancel()
        onError(text)
    }

    private func send(_ command: Command) {
        guard !closing else { return }
        if case .dropped = pipe.yield(command) { fail("手机转写暂时跟不上语音，请重新开始聆听。") }
    }

    func append(_ buffer: AVAudioPCMBuffer, speaker: Speaker, at date: Date) { send(.audio(buffer, speaker, date)) }
    func endUtterance(speaker: Speaker) { send(.end(speaker)) }
    func tick() { send(.tick(Date(), maximumBatchDelay)) }

    func beginFinishing() {
        closing = true
        pipe.finish()
    }

    func cancel() {
        closing = true
        isFinished = true
        worker?.cancel()
        pipe.finish()
    }

    private final class Decoder: @unchecked Sendable {
        /// Each turn owns one native streaming decoder and keeps its first captured timestamp.
        private final class Turn {
            let stream: OpaquePointer
            let id = UUID()
            let start: Date
            var lastVoiced: Date
            var lastArrival = Date()
            var lastText = ""
            let rate: Int32

            init(stream: OpaquePointer, start: Date, rate: Int32) {
                self.stream = stream
                self.start = start
                self.lastVoiced = start
                self.rate = rate
            }
            deinit { SherpaOnnxDestroyOnlineStream(stream) }
        }

        private let recognizer: OpaquePointer
        private var turns: [Speaker: Turn] = [:]
        private var lead: [Speaker: [(Date, [Float])]] = [:]

        init(files: ModelFiles) throws {
            let result = withExtendedLifetime(files) {
                var config = SherpaOnnxOnlineRecognizerConfig()
                config.feat_config.sample_rate = 16000
                config.feat_config.feature_dim = 80
                config.model_config.transducer.encoder = files.encoder.fileSystemRepresentation
                config.model_config.transducer.decoder = files.decoder.fileSystemRepresentation
                config.model_config.transducer.joiner = files.joiner.fileSystemRepresentation
                config.model_config.tokens = files.tokens.fileSystemRepresentation
                config.model_config.num_threads = 2
                return SherpaOnnxCreateOnlineRecognizer(&config)
            }
            guard let result else { throw CaptureFailure("无法打开手机中英混合转写模型。") }
            recognizer = result
        }

        deinit {
            turns.removeAll()
            SherpaOnnxDestroyOnlineRecognizer(recognizer)
        }

        func process(_ command: Command) throws -> [SpeechEvent] {
            switch command {
            case let .audio(buffer, speaker, date):
                let samples = try downmix(buffer)
                let rate = Int32(buffer.format.sampleRate.rounded())
                guard !samples.isEmpty, rate >= 8000 else { return [] }
                let voiced = buffer.signalLevel > 0.0025
                if turns[speaker] == nil {
                    var first = lead.removeValue(forKey: speaker) ?? []
                    first.removeAll { date.timeIntervalSince($0.0) > 0.22 }
                    if !voiced {
                        first.append((date, samples))
                        lead[speaker] = first
                        return []
                    }
                    guard let stream = SherpaOnnxCreateOnlineStream(recognizer) else {
                        throw CaptureFailure("无法启动手机语音转写。")
                    }
                    let turn = Turn(stream: stream, start: date, rate: rate)
                    turns[speaker] = turn
                    for (_, chunk) in first { SherpaOnnxOnlineStreamAcceptWaveform(stream, rate, chunk, Int32(chunk.count)) }
                }
                guard let turn = turns[speaker] else { return [] }
                guard turn.rate == rate else { throw CaptureFailure("麦克风采样率已变更，请重新开始拾音。") }
                turn.lastArrival = Date()
                if voiced { turn.lastVoiced = date }
                SherpaOnnxOnlineStreamAcceptWaveform(turn.stream, rate, samples, Int32(samples.count))
                if date.timeIntervalSince(turn.lastVoiced) >= 0.85 || date.timeIntervalSince(turn.start) >= 45 {
                    return finalize(speaker)
                }
                return decode(turn, speaker: speaker, final: false)
            case let .end(speaker):
                return finalize(speaker)
            case let .tick(now, batching):
                return Speaker.allCases.flatMap { speaker -> [SpeechEvent] in
                    guard let turn = turns[speaker], now.timeIntervalSince(turn.lastArrival) > 0.95 + batching else { return [] }
                    return finalize(speaker)
                }
            }
        }

        private func decode(_ turn: Turn, speaker: Speaker, final: Bool) -> [SpeechEvent] {
            var advanced = false
            while SherpaOnnxIsOnlineStreamReady(recognizer, turn.stream) != 0 {
                SherpaOnnxDecodeOnlineStream(recognizer, turn.stream)
                advanced = true
            }
            guard advanced || final, let result = SherpaOnnxGetOnlineStreamResult(recognizer, turn.stream) else { return [] }
            defer { SherpaOnnxDestroyOnlineRecognizerResult(result) }
            let words = result.pointee.text.map { PhoneMandarinTranscription.formatTranscript(String(cString: $0)) } ?? ""
            let text = words.isEmpty && final ? turn.lastText : words
            guard !text.isEmpty, final || text != turn.lastText else { return [] }
            turn.lastText = text
            return [SpeechEvent(speaker: speaker, text: text, isFinal: final, id: turn.id, date: turn.start)]
        }

        private func finalize(_ speaker: Speaker) -> [SpeechEvent] {
            lead[speaker] = nil
            guard let turn = turns.removeValue(forKey: speaker) else { return [] }
            // Flush the model's right-context window when the speaker switches mid-sentence.
            let padding = [Float](repeating: 0, count: Int(turn.rate))
            SherpaOnnxOnlineStreamAcceptWaveform(turn.stream, turn.rate, padding, Int32(padding.count))
            SherpaOnnxOnlineStreamInputFinished(turn.stream)
            return decode(turn, speaker: speaker, final: true)
        }

        func finishAll() -> [SpeechEvent] { Speaker.allCases.flatMap(finalize) }
    }
}
