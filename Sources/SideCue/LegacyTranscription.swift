import AVFoundation
import Foundation
import Speech

/// Older versions of Speech allow just one active recognition task. Both
/// inputs still capture continuously. Pending utterances retain their audio
/// and original start time until the recognizer becomes available.
@MainActor
final class LegacyTranscription: AudioTranscribing {
    private final class Utterance {
        let id = UUID()
        let speaker: Speaker
        let start: Date
        var lastVoice: Date
        var lastCapturedVoice: Date
        var latestSample: Date
        var buffered: [AVAudioPCMBuffer] = []
        var closed = false
        var text = ""
        init(speaker: Speaker, at date: Date) {
            self.speaker = speaker
            start = date
            lastVoice = Date()
            lastCapturedVoice = date
            latestSample = date
        }
    }

    var maximumBatchDelay: TimeInterval = 0
    private let recognizer: SFSpeechRecognizer
    private let onEvent: (SpeechEvent) -> Void
    private let onError: (String) -> Void
    private var open: [Speaker: Utterance] = [:]
    private var preRoll: [Speaker: [(Date, AVAudioPCMBuffer)]] = [:]
    private var pending: [Utterance] = []
    private var active: Utterance?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var timeout: Task<Void, Never>?
    private var stopping = false

    init(locale: Locale, onEvent: @escaping (SpeechEvent) -> Void, onError: @escaping (String) -> Void) throws {
        guard let recognizer = SFSpeechRecognizer(locale: locale), recognizer.supportsOnDeviceRecognition else {
            throw CaptureFailure("此语言的本机听写尚不可用。请在系统设置的「键盘 → 听写」中启用并下载相应语言。")
        }
        guard recognizer.isAvailable else { throw CaptureFailure("系统语音服务暂不可用，请稍后重试。") }
        self.recognizer = recognizer
        self.onEvent = onEvent
        self.onError = onError
    }

    func append(_ buffer: AVAudioPCMBuffer, speaker: Speaker, at date: Date) {
        guard !stopping else { return }
        let voiced = buffer.signalLevel > 0.0025
        if open[speaker] == nil {
            var lead = preRoll[speaker, default: []]
            lead.removeAll { date.timeIntervalSince($0.0) > 0.24 }
            lead.append((date, buffer))
            guard voiced else { preRoll[speaker] = lead; return }
            let utterance = Utterance(speaker: speaker, at: date)
            utterance.buffered = lead.map(\.1)
            preRoll[speaker] = nil
            open[speaker] = utterance
            pending.append(utterance)
            startNext()
            return
        }
        guard let utterance = open[speaker] else { return }
        utterance.latestSample = date
        if voiced {
            utterance.lastVoice = Date()
            utterance.lastCapturedVoice = date
        }
        if active === utterance { request?.append(buffer) }
        else { utterance.buffered.append(buffer) }
        let age = date.timeIntervalSince(utterance.start)
        // During overlap, give the waiting voice a turn without waiting for a
        // long monologue or the system recognition task's one-minute limit.
        if age >= 42 || (active === utterance && !pending.isEmpty && age >= 6) {
            endUtterance(speaker: speaker)
        }
        if let oldest = pending.first, date.timeIntervalSince(oldest.start) > 90 {
            onError("系统听写未能跟上当前音频，请重新开始拾音。")
        }
    }

    func tick() {
        let now = Date()
        for utterance in Array(open.values) {
            let quiet = now.timeIntervalSince(utterance.lastVoice) > 0.85 + maximumBatchDelay
            if quiet || utterance.latestSample.timeIntervalSince(utterance.lastCapturedVoice) > 0.85 {
                endUtterance(speaker: utterance.speaker)
            }
        }
    }

    func endUtterance(speaker: Speaker) {
        preRoll[speaker] = nil
        guard let utterance = open.removeValue(forKey: speaker) else { return }
        utterance.closed = true
        if active === utterance { finishRequest(utterance) }
    }

    private func startNext() {
        guard active == nil, !pending.isEmpty else { return }
        let utterance = pending.removeFirst()
        let next = SFSpeechAudioBufferRecognitionRequest()
        next.shouldReportPartialResults = true
        next.requiresOnDeviceRecognition = true
        next.addsPunctuation = true
        next.taskHint = .dictation
        active = utterance
        request = next
        let id = utterance.id
        task = recognizer.recognitionTask(with: next) { @Sendable [weak self] result, error in
            let text = result?.bestTranscription.formattedString.trimmingCharacters(in: .whitespacesAndNewlines)
            let final = result?.isFinal == true || error != nil
            DispatchQueue.main.async {
                guard let self, let utterance = self.active, utterance.id == id else { return }
                if let text, !text.isEmpty { utterance.text = text }
                if !utterance.text.isEmpty {
                    self.onEvent(SpeechEvent(speaker: utterance.speaker, text: utterance.text, isFinal: final,
                                             id: utterance.id, date: utterance.start))
                }
                if let error = error as NSError?, !(error.domain == "kAFAssistantErrorDomain" && error.code == 1110) {
                    self.onError("系统听写中断。\(error.localizedDescription)")
                } else if final {
                    self.complete(utterance)
                }
            }
        }
        for buffer in utterance.buffered { next.append(buffer) }
        utterance.buffered.removeAll()
        if utterance.closed { finishRequest(utterance) }
    }

    private func finishRequest(_ utterance: Utterance) {
        request?.endAudio()
        timeout?.cancel()
        timeout = Task { [weak self, weak utterance] in
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            guard !Task.isCancelled, let self, let utterance, self.active === utterance else { return }
            self.onError("系统听写长时间没有返回结果，请重新开始拾音。")
        }
    }

    private func complete(_ utterance: Utterance) {
        timeout?.cancel()
        active = nil
        task = nil
        request = nil
        if open[utterance.speaker] === utterance { open.removeValue(forKey: utterance.speaker) }
        startNext()
    }

    func beginFinishing() {
        stopping = true
        for speaker in Array(open.keys) { endUtterance(speaker: speaker) }
    }

    var isFinished: Bool { active == nil && pending.isEmpty }

    func cancel() {
        stopping = true
        timeout?.cancel()
        task?.cancel()
        task = nil
        request = nil
        active = nil
        pending.removeAll()
        preRoll.removeAll()
        open.removeAll()
    }
}
