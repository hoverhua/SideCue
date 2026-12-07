import AVFoundation
import Foundation
#if os(macOS)
import ScreenCaptureKit
#elseif os(iOS)
import UIKit
#endif
import Speech

/// The two physical inputs have fixed roles in calls. A shared room microphone
/// uses the role selected at the time its samples enter the transcription lane.
@MainActor
final class AudioCapture {
    private var session = UUID()
    private var microphone: AVAudioEngine?
    private var configurationObserver: NSObjectProtocol?
    #if os(macOS)
    private var systemStream: SCStream?
    private var systemOutput: SystemSoundOutput?
    #elseif os(iOS)
    private var interruptionObserver: NSObjectProtocol?
    private var ownsPhoneSession = false
    #endif
    private var decoder: AudioTranscribing?
    private var timer: Task<Void, Never>?
    private var roomRouter: RoomVoiceRouter?
    var usingAutomaticVoice: Bool { roomRouter != nil }
    private var lastRoomRole: Speaker?
    private var roomSpeaker: Speaker = .other
    private var onEvent: ((SpeechEvent) -> Void)?
    private var onDrainTimeout: (() -> Void)?
    private var unfinished: [UUID: SpeechEvent] = [:]
    private var acceptingAudio = false

    func start(mode: CaptureMode, locale: String, automaticVoice: Bool,
               onManualFallback: @escaping (String) -> Void, onEvent: @escaping (SpeechEvent) -> Void,
               onError: @escaping (String) -> Void) async throws {
        stop()
        let token = session
        self.onEvent = onEvent
        self.onDrainTimeout = { onError("语音识别收尾超时，已保存收到的转写。") }
        let deliver: (SpeechEvent) -> Void = { [weak self] event in
            guard let self, self.session == token else { return }
            self.unfinished[event.id] = event.isFinal ? nil : event
            onEvent(event)
        }
        let fail: (String) -> Void = { [weak self] message in
            guard let self, self.session == token else { return }
            self.stop()
            onError(message)
        }

        if mode == .room, automaticVoice, RoomVoiceProfile.available, RoomVoiceProfile.shared.enrolled {
            let router = RoomVoiceProfile.shared.makeRouter { [weak self] buffer, speaker, date in
                guard let self, self.session == token else { return }
                self.appendRoom(buffer, speaker: speaker, at: date)
            }
            router.manualSpeaker = roomSpeaker
            router.onError = { [weak self] message in
                guard let self, self.session == token else { return }
                self.roomRouter = nil
                self.decoder?.maximumBatchDelay = 0
                onManualFallback(message)
            }
            roomRouter = router
        }
        do {
            #if DEBUG && os(iOS) && targetEnvironment(simulator)
            // Exercise navigation and the normal pending-transcript drain without opening a host mic.
            if ProcessInfo.processInfo.arguments.contains("-SideCueSyntheticListening") {
                if let text = ProcessInfo.processInfo.environment["SIDECUE_TEST_PARTIAL"] {
                    deliver(SpeechEvent(speaker: .me, text: text, isFinal: false, id: UUID()))
                }
                return
            }
            #endif
            guard await AVCaptureDevice.requestAccess(for: .audio) else {
                throw CaptureFailure("请在系统设置的「隐私与安全性 → 麦克风」中允许言伴使用麦克风。")
            }
            try check(token)

            #if os(macOS)
            var stream: SCStream?
            if mode == .call {
                let content: SCShareableContent
                do {
                    content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
                } catch {
                    throw CaptureFailure("无法获取系统声音。请在系统设置的「隐私与安全性 → 屏幕与系统音频录制」中允许言伴，必要时重新打开应用。")
                }
                try check(token)
                guard let display = content.displays.first else { throw CaptureFailure("当前没有可采集系统声音的显示器。") }
                let configuration = SCStreamConfiguration()
                configuration.capturesAudio = true
                configuration.excludesCurrentProcessAudio = true
                configuration.sampleRate = 16_000
                configuration.channelCount = 1
                configuration.width = 2
                configuration.height = 2
                configuration.minimumFrameInterval = CMTime(value: 1, timescale: 1)
                let output = SystemSoundOutput(onBuffer: { [weak self] packet, date in
                    DispatchQueue.main.async {
                        guard let self, self.session == token, self.acceptingAudio else { return }
                        self.decoder?.append(packet.buffer, speaker: .other, at: date)
                    }
                }, onError: { message in
                    DispatchQueue.main.async { fail(message) }
                })
                let filter = SCContentFilter(display: display, excludingWindows: [])
                let capture = SCStream(filter: filter, configuration: configuration, delegate: output)
                try capture.addStreamOutput(output, type: .audio, sampleHandlerQueue: DispatchQueue(label: "sidecue.system-audio"))
                systemOutput = output
                stream = capture
            }

            #elseif os(iOS)
            guard mode == .room else { throw CaptureFailure("iPhone 使用本机麦克风收音，请选择面对面对话。") }
            #endif

            let recognitionLocale = Locale(identifier: locale)
            var selected: AudioTranscribing?
            #if os(iOS)
            if TranscriptionLanguages.usesBundledMandarin(recognitionLocale), PhoneMandarinTranscription.available {
                selected = try await PhoneMandarinTranscription.make(onEvent: deliver, onError: fail)
            }
            #endif
            if #available(macOS 26, iOS 26, *), selected == nil, SpeechTranscriber.isAvailable,
               let supported = await SpeechTranscriber.supportedLocale(equivalentTo: recognitionLocale) {
                try check(token)
                do {
                    selected = try await AnalyzerTranscription.make(locale: supported, onEvent: deliver, onError: fail)
                } catch {
                    try check(token)
                    // The legacy local engine may still run on a device unable to
                    // allocate two analyzers or download its new language model.
                    if SFSpeechRecognizer(locale: recognitionLocale)?.supportsOnDeviceRecognition != true {
                        throw CaptureFailure("无法准备本机语音模型。请检查网络及可用存储空间后重试。\(error.localizedDescription)")
                    }
                }
            }
            if selected == nil {
                try check(token)
                let authorized = await withCheckedContinuation { continuation in
                    SFSpeechRecognizer.requestAuthorization { @Sendable status in continuation.resume(returning: status == .authorized) }
                }
                try check(token)
                guard authorized else { throw CaptureFailure("请在系统设置的「隐私与安全性 → 语音识别」中允许言伴。") }
                selected = try LegacyTranscription(locale: recognitionLocale, onEvent: deliver, onError: fail)
            }
            do { try check(token) } catch { selected?.cancel(); throw error }
            decoder = selected
            if usingAutomaticVoice { decoder?.maximumBatchDelay = 1.3 }
            #if os(macOS)
            if let stream {
                systemStream = stream
                try await stream.startCapture()
                do { try check(token) } catch { try? await stream.stopCapture(); throw error }
            }
            #elseif os(iOS)
            try PhoneMicrophoneSession.activate()
            ownsPhoneSession = true
            interruptionObserver = NotificationCenter.default.addObserver(
                forName: AVAudioSession.interruptionNotification, object: AVAudioSession.sharedInstance(), queue: .main
            ) { notification in
                guard let type = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                      type == AVAudioSession.InterruptionType.began.rawValue else { return }
                Task { @MainActor in fail("麦克风被系统中断。回到言伴后可继续聆听。") }
            }
            #endif
            let engine = AVAudioEngine()
            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0 else { throw CaptureFailure("没有可用的麦克风，请连接输入设备后重试。") }
            microphone = engine
            input.installTap(onBus: 0, bufferSize: 1024, format: nil) { @Sendable [weak self] buffer, _ in
                let date = Date().addingTimeInterval(-Double(buffer.frameLength) / buffer.format.sampleRate)
                guard let copy = buffer.ownedCopy() else { return }
                DispatchQueue.main.async {
                    guard let self, self.session == token, self.acceptingAudio else { return }
                    if let router = self.roomRouter {
                        router.append(copy, at: date)
                    } else if mode == .room {
                        self.appendRoom(copy, speaker: self.roomSpeaker, at: date)
                    } else {
                        self.decoder?.append(copy, speaker: .me, at: date)
                    }
                }
            }
            engine.prepare()
            try engine.start()
            acceptingAudio = true
            configurationObserver = NotificationCenter.default.addObserver(
                forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
            ) { _ in
                Task { @MainActor in fail("音频输入设备已更改，请重新开始拾音。") }
            }
            timer = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 150_000_000)
                    guard !Task.isCancelled, let self, self.session == token else { break }
                    self.decoder?.tick()
                }
            }
        } catch {
            if session == token { stop() }
            throw error
        }
    }

    private func appendRoom(_ buffer: AVAudioPCMBuffer, speaker: Speaker, at date: Date) {
        if let lastRoomRole, lastRoomRole != speaker { decoder?.endUtterance(speaker: lastRoomRole) }
        lastRoomRole = speaker
        decoder?.append(buffer, speaker: speaker, at: date)
    }

    func useManualVoice() {
        roomRouter?.finishManually()
        roomRouter = nil
        decoder?.maximumBatchDelay = 0
    }

    func setRoomSpeaker(_ speaker: Speaker) {
        guard roomSpeaker != speaker else { return }
        if roomRouter == nil, let lastRoomRole, lastRoomRole != speaker {
            decoder?.endUtterance(speaker: lastRoomRole)
            self.lastRoomRole = nil
        }
        roomSpeaker = speaker
        roomRouter?.manualSpeaker = speaker
    }

    /// Ends capture immediately, then allows final text (including overlapping
    /// buffered speech on older systems) to arrive before returning to the caller.
    func finish() async {
        let token = session
        stopInputs()
        if let roomRouter { await roomRouter.finish() }
        guard token == session else { return }
        if let decoder {
            let deadline = Date().addingTimeInterval(12)
            decoder.beginFinishing()
            while session == token && !decoder.isFinished && Date() < deadline && !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 40_000_000)
            }
        }
        if session == token {
            let report = decoder?.isFinished == false ? onDrainTimeout : nil
            stop()
            report?()
        }
    }

    /// Immediate cancellation for mode changes, app shutdown, or a failed start.
    /// Promote the most recent visible partial exactly once before invalidation.
    func stop() {
        session = UUID()
        stopInputs()
        roomRouter?.cancel()
        roomRouter = nil
        lastRoomRole = nil
        decoder?.cancel()
        decoder = nil
        let partials = unfinished.values.sorted { $0.date < $1.date }
        unfinished.removeAll()
        let callback = onEvent
        onEvent = nil
        onDrainTimeout = nil
        for partial in partials {
            callback?(SpeechEvent(speaker: partial.speaker, text: partial.text, isFinal: true, id: partial.id, date: partial.date))
        }
    }

    private func stopInputs() {
        acceptingAudio = false
        timer?.cancel()
        timer = nil
        if let configurationObserver { NotificationCenter.default.removeObserver(configurationObserver) }
        configurationObserver = nil
        if let microphone {
            microphone.stop()
            microphone.inputNode.removeTap(onBus: 0)
        }
        microphone = nil
        #if os(macOS)
        if let systemStream {
            systemOutput?.intentionallyStopped = true
            Task { try? await systemStream.stopCapture() }
        }
        systemStream = nil
        systemOutput = nil
        #elseif os(iOS)
        if let interruptionObserver { NotificationCenter.default.removeObserver(interruptionObserver) }
        interruptionObserver = nil
        if ownsPhoneSession { PhoneMicrophoneSession.deactivate() }
        ownsPhoneSession = false
        #endif
    }

    private func check(_ token: UUID) throws {
        guard token == session, !Task.isCancelled else { throw CancellationError() }
    }
}

struct CaptureFailure: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

@MainActor
protocol AudioTranscribing: AnyObject {
    var maximumBatchDelay: TimeInterval { get set }
    func append(_ buffer: AVAudioPCMBuffer, speaker: Speaker, at date: Date)
    func tick()
    func endUtterance(speaker: Speaker)
    func beginFinishing()
    var isFinished: Bool { get }
    func cancel()
}

#if os(iOS)
@MainActor
enum PhoneMicrophoneSession {
    static func activate() throws {
        guard UIApplication.shared.applicationState != .background else {
            throw CaptureFailure("请回到言伴后开始拾音。")
        }
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.record, mode: .measurement)
        do { try session.setActive(true) }
        catch { throw CaptureFailure("无法使用 iPhone 麦克风，请结束占用麦克风的通话后重试。") }
    }

    static func deactivate() {
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}
#endif

#if os(macOS)
// ScreenCaptureKit samples are copied before leaving its sample-handler
// queue. Only the receiving decoder accesses the owned buffer after transfer.
private struct CapturedPCM: @unchecked Sendable {
    let buffer: AVAudioPCMBuffer
}

private final class SystemSoundOutput: NSObject, SCStreamOutput, SCStreamDelegate {
    let onBuffer: @Sendable (CapturedPCM, Date) -> Void
    let onError: @Sendable (String) -> Void
    private let stopped = NSLock()
    private var intentionallyStopping = false
    var intentionallyStopped: Bool {
        get { stopped.withLock { intentionallyStopping } }
        set { stopped.withLock { intentionallyStopping = newValue } }
    }
    init(onBuffer: @escaping @Sendable (CapturedPCM, Date) -> Void, onError: @escaping @Sendable (String) -> Void) {
        self.onBuffer = onBuffer
        self.onError = onError
    }
    func stream(_ stream: SCStream, didStopWithError error: Error) {
        if !intentionallyStopped { onError("系统声音采集中断。\(error.localizedDescription)") }
    }
    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, sampleBuffer.isValid, CMSampleBufferDataIsReady(sampleBuffer),
              let description = sampleBuffer.formatDescription,
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(description),
              let format = AVAudioFormat(streamDescription: asbd) else { return }
        let count = sampleBuffer.numSamples
        guard count > 0, count <= Int(Int32.max),
              let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)) else { return }
        pcm.frameLength = AVAudioFrameCount(count)
        guard CMSampleBufferCopyPCMDataIntoAudioBufferList(sampleBuffer, at: 0, frameCount: Int32(count), into: pcm.mutableAudioBufferList) == noErr else { return }
        onBuffer(CapturedPCM(buffer: pcm), Date().addingTimeInterval(-Double(count) / format.sampleRate))
    }
}

#endif

extension AVAudioPCMBuffer {
    fileprivate func ownedCopy() -> AVAudioPCMBuffer? {
        guard frameLength > 0, let copy = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameLength) else { return nil }
        copy.frameLength = frameLength
        let source = UnsafeMutableAudioBufferListPointer(mutableAudioBufferList)
        let target = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
        for (input, output) in zip(source, target) {
            guard let from = input.mData, let to = output.mData else { return nil }
            memcpy(to, from, min(Int(input.mDataByteSize), Int(output.mDataByteSize)))
        }
        return copy
    }

    var signalLevel: Double {
        // Sample all channels to include stereo devices where one channel is silent.
        let channels = Int(format.channelCount)
        var energy = 0.0
        var count = 0
        for channel in 0..<channels {
            for frame in Swift.stride(from: 0, to: Int(frameLength), by: 4) {
                let lane = format.isInterleaved ? 0 : channel
                let index = format.isInterleaved ? frame * channels + channel : frame
                let value: Double
                if let samples = floatChannelData { value = Double(samples[lane][index]) }
                else if let samples = int16ChannelData { value = Double(samples[lane][index]) / 32768 }
                else if let samples = int32ChannelData { value = Double(samples[lane][index]) / 2147483648 }
                else { return 0 }
                energy += value * value
                count += 1
            }
        }
        return sqrt(energy / Double(max(count, 1)))
    }
}
