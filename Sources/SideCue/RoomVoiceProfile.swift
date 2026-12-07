import AVFoundation
import Darwin
import Foundation
#if os(iOS)
import SherpaOnnxC
import UIKit
#endif

private struct VoiceFailure: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

private struct VoiceAssets {
    #if os(macOS)
    let library: URL
    #endif
    let model: URL

    static var current: VoiceAssets? {
        #if os(iOS)
        guard let model = Bundle.main.url(forResource: "campplus", withExtension: "onnx") else { return nil }
        return VoiceAssets(model: model)
        #else
        let manager = FileManager.default
        let app = Bundle.main.bundleURL
        let files: VoiceAssets
        if app.pathExtension == "app" {
            files = VoiceAssets(library: app.appendingPathComponent("Contents/Frameworks/Voice/libsidecue-voice.dylib"),
                                model: app.appendingPathComponent("Contents/Resources/Voice/campplus.onnx"))
        } else {
            let root = URL(fileURLWithPath: manager.currentDirectoryPath).appendingPathComponent(".build/voice-cache")
            files = VoiceAssets(library: root.appendingPathComponent("runtime/libsidecue-voice.dylib"),
                                model: root.appendingPathComponent("campplus.onnx"))
        }
        return manager.fileExists(atPath: files.library.path) && manager.fileExists(atPath: files.model.path) ? files : nil
        #endif
    }
}

// Load lazily so optional assets are independent of launching the app. The
// background actor serializes access to this one shared ONNX inference session.
private final class EmbeddingEngine {
    #if os(iOS)
    let extractor: OpaquePointer

    init() throws {
        guard let assets = VoiceAssets.current else { throw VoiceFailure("未能找到声纹模型。") }
        let extractor = assets.model.path.withCString { model in
            "cpu".withCString { provider in
                var config = SherpaOnnxSpeakerEmbeddingExtractorConfig()
                config.model = model
                config.num_threads = 2
                config.provider = provider
                return SherpaOnnxCreateSpeakerEmbeddingExtractor(&config)
            }
        }
        guard let extractor else { throw VoiceFailure("无法打开本机声纹模型。") }
        self.extractor = extractor
    }

    deinit { SherpaOnnxDestroySpeakerEmbeddingExtractor(extractor) }

    func vector(samples: [Float], rate: Int) throws -> [Float] {
        let dim = Int(SherpaOnnxSpeakerEmbeddingExtractorDim(extractor))
        guard dim == 192, let stream = SherpaOnnxSpeakerEmbeddingExtractorCreateStream(extractor) else {
            throw VoiceFailure("无法初始化声纹比对。")
        }
        defer { SherpaOnnxDestroyOnlineStream(stream) }
        SherpaOnnxOnlineStreamAcceptWaveform(stream, Int32(rate), samples, Int32(samples.count))
        SherpaOnnxOnlineStreamInputFinished(stream)
        guard SherpaOnnxSpeakerEmbeddingExtractorIsReady(extractor, stream) != 0,
              let result = SherpaOnnxSpeakerEmbeddingExtractorComputeEmbedding(extractor, stream) else {
            throw VoiceFailure("未能提取有效声纹，请靠近麦克风后重试。")
        }
        defer { SherpaOnnxSpeakerEmbeddingExtractorDestroyEmbedding(result) }
        let values = UnsafeBufferPointer(start: result, count: dim)
        let norm = sqrt(values.reduce(Double(0)) { $0 + Double($1) * Double($1) })
        guard norm.isFinite, norm > 1e-6 else { throw VoiceFailure("未能提取有效声纹，请靠近麦克风后重试。") }
        return values.map { Float(Double($0) / norm) }
    }
    #else
    typealias Open = @convention(c) (UnsafePointer<CChar>) -> UnsafeRawPointer?
    typealias Close = @convention(c) (UnsafeRawPointer) -> Void
    typealias Embed = @convention(c) (UnsafeRawPointer, UnsafePointer<Float>, Int32, Int32, UnsafeMutablePointer<Float>, Int32) -> Int32
    let library: UnsafeMutableRawPointer
    let extractor: UnsafeRawPointer
    let embed: Embed
    let close: Close

    init() throws {
        guard let assets = VoiceAssets.current, let library = dlopen(assets.library.path, RTLD_NOW | RTLD_LOCAL) else {
            throw VoiceFailure("未能载入本机声纹组件，请重新安装言伴，或使用手动发言人。")
        }
        guard let start = dlsym(library, "sidecue_voice_open"), let end = dlsym(library, "sidecue_voice_close"),
              let compute = dlsym(library, "sidecue_voice_embed"),
              let extractor = assets.model.path.withCString(unsafeBitCast(start, to: Open.self)) else {
            dlclose(library)
            throw VoiceFailure("无法打开本机声纹模型，请重新安装言伴。")
        }
        self.library = library
        self.extractor = extractor
        self.embed = unsafeBitCast(compute, to: Embed.self)
        self.close = unsafeBitCast(end, to: Close.self)
    }

    deinit { close(extractor); dlclose(library) }

    func vector(samples: [Float], rate: Int) throws -> [Float] {
        var output = [Float](repeating: 0, count: 192)
        let dim = embed(extractor, samples, Int32(samples.count), Int32(rate), &output, 192)
        guard dim == 192, output.allSatisfy(\.isFinite) else { throw VoiceFailure("未能提取有效声纹，请靠近麦克风后重试。") }
        return output
    }
    #endif
}

private actor VoiceEmbeddings {
    static let shared = VoiceEmbeddings()
    private var engine: EmbeddingEngine?

    func vector(samples: [Float], rate: Int) throws -> [Float] {
        if engine == nil { engine = try EmbeddingEngine() }
        guard let engine, rate >= 8000, rate <= 192000, samples.count >= rate / 4, samples.count <= rate * 10 else {
            throw VoiceFailure("有效语音太短，请清楚地连续说几秒后重试。")
        }
        return try engine.vector(samples: samples, rate: rate)
    }

    func similarity(_ frames: [VoiceFrame], profile: [Float]) throws -> Float {
        guard let first = frames.first else { throw VoiceFailure("声纹输入为空。") }
        let rate = Int(first.buffer.format.sampleRate.rounded())
        var audio: [Float] = []
        for frame in frames {
            guard Int(frame.buffer.format.sampleRate.rounded()) == rate else { throw VoiceFailure("麦克风采样率已变更，请重新开始拾音。") }
            audio.append(contentsOf: try downmix(frame.buffer))
        }
        let vector = try vector(samples: audio, rate: rate)
        return zip(vector, profile).reduce(Float(0)) { $0 + $1.0 * $1.1 }
    }
}

func downmix(_ buffer: AVAudioPCMBuffer) throws -> [Float] {
    let length = Int(buffer.frameLength)
    let channels = Int(buffer.format.channelCount)
    guard channels > 0 else { return [] }
    if channels == 1, let channel = buffer.floatChannelData {
        return Array(UnsafeBufferPointer(start: channel[0], count: length))
    }
    let floats = buffer.floatChannelData, int16 = buffer.int16ChannelData, int32 = buffer.int32ChannelData
    if floats == nil && int16 == nil && int32 == nil { throw VoiceFailure("麦克风采样格式不受支持。") }
    var mono = [Float](repeating: 0, count: length)
    for channel in 0..<channels {
        let lane = buffer.format.isInterleaved ? 0 : channel
        for frame in 0..<length {
            let i = buffer.format.isInterleaved ? frame * channels + channel : frame
            if let floats { mono[frame] += floats[lane][i] }
            else if let int16 { mono[frame] += Float(int16[lane][i]) / 32768 }
            else if let int32 { mono[frame] += Float(int32[lane][i]) / 2147483648 }
        }
    }
    if channels > 1 {
        let scale = 1 / Float(channels)
        for i in mono.indices { mono[i] *= scale }
    }
    return mono
}

private final class EnrollmentAudio: @unchecked Sendable {
    let lock = NSLock()
    let rate: Int
    private var pcm: [Float] = []
    private var voiced = 0
    init(rate: Int) { self.rate = rate; pcm.reserveCapacity(rate * 6) }

    func append(_ buffer: AVAudioPCMBuffer) {
        guard let mono = try? downmix(buffer) else { return }
        let active = buffer.signalLevel > 0.004
        lock.withLock {
            let room = rate * 6 - pcm.count
            guard room > 0 else { return }
            let take = min(room, mono.count)
            if active { voiced += take }
            pcm.append(contentsOf: mono.prefix(take))
        }
    }

    func snapshot() throws -> [Float] {
        try lock.withLock {
            guard voiced > rate * 2 else { throw VoiceFailure("检测到的清晰人声不足两秒，请靠近麦克风连续说一句完整的话。") }
            return pcm
        }
    }
}

@MainActor
final class RoomVoiceProfile {
    static let shared = RoomVoiceProfile()
    static var available: Bool { VoiceAssets.current != nil }
    private let file: URL
    private var embedding: [Float]?
    private var enrolling = false
    var enrolled: Bool { embedding != nil }

    init(storageURL: URL? = nil) {
        let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("SideCue")
        file = storageURL ?? directory.appendingPathComponent("campplus-profile-v1.json")
        if let data = try? Data(contentsOf: file), let values = try? JSONDecoder().decode([Float].self, from: data),
           values.count == 192, values.allSatisfy(\.isFinite) {
            embedding = values
            #if os(iOS)
            excludeProfileFromBackup()
            #endif
        }
    }

    func enroll() async throws {
        guard !enrolling else { throw VoiceFailure("正在录入声纹。") }
        guard Self.available else { throw VoiceFailure("当前安装缺少本机声纹组件。") }
        enrolling = true
        defer { enrolling = false }
        guard await AVCaptureDevice.requestAccess(for: .audio) else { throw VoiceFailure("请在系统设置的麦克风权限中允许言伴。") }
        try Task.checkCancellation()
        #if os(iOS)
        try PhoneMicrophoneSession.activate()
        defer { PhoneMicrophoneSession.deactivate() }
        #endif
        let engine = AVAudioEngine()
        let node = engine.inputNode
        let format = node.outputFormat(forBus: 0)
        guard format.sampleRate >= 8000, format.channelCount > 0 else { throw VoiceFailure("没有可用的麦克风。") }
        let rate = Int(format.sampleRate.rounded())
        let capture = EnrollmentAudio(rate: rate)
        node.installTap(onBus: 0, bufferSize: 1024, format: nil) { @Sendable buffer, _ in capture.append(buffer) }
        do {
            defer { engine.stop(); node.removeTap(onBus: 0) }
            try engine.start()
            try await Task.sleep(nanoseconds: 5_500_000_000)
            #if os(iOS)
            guard engine.isRunning, UIApplication.shared.applicationState != .background else {
                throw VoiceFailure("录入已中断，请回到言伴后重新录入。")
            }
            #endif
        }
        try await store(samples: capture.snapshot(), rate: rate)
    }

    func store(samples: [Float], rate: Int) async throws {
        let vector = try await VoiceEmbeddings.shared.vector(samples: samples, rate: rate)
        try Task.checkCancellation()
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let data = try JSONEncoder().encode(vector)
        try data.write(to: file, options: [.atomic])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        #if os(iOS)
        excludeProfileFromBackup()
        #endif
        embedding = vector
    }

    #if os(iOS)
    private func excludeProfileFromBackup() {
        var url = file
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
    }
    #endif

    func forget() {
        if FileManager.default.fileExists(atPath: file.path) {
            do { try FileManager.default.removeItem(at: file) } catch { return }
        }
        embedding = nil
    }

    func makeRouter(deliver: @escaping (AVAudioPCMBuffer, Speaker, Date) -> Void) -> RoomVoiceRouter {
        RoomVoiceRouter(profile: embedding ?? [], deliver: deliver)
    }
}

private struct VoiceFrame {
    let buffer: AVAudioPCMBuffer
    let date: Date
}

struct RoomSpeakerMatcher {
    private var previousRole = Speaker.other
    private var previousSpeechEnd: Date?

    mutating func role(score: Float?, speechStart: Date?, speechEnd: Date?) -> Speaker {
        // Silence stays with the preceding role for transcription, but cannot extend a voice match.
        guard let start = speechStart, let end = speechEnd else { return previousRole }
        let gap = previousSpeechEnd.map { start.timeIntervalSince($0) } ?? .infinity
        let continuingOwner = previousRole == .me && gap < 0.45 && gap >= -0.10
        if let score {
            let threshold: Float = continuingOwner ? 0.50 : 0.62
            previousRole = score >= threshold ? .me : .other
        } else if !continuingOwner {
            previousRole = .other
        }
        previousSpeechEnd = end
        return previousRole
    }
}

@MainActor
final class RoomVoiceRouter {
    private struct Window {
        var frames: [VoiceFrame] = []
        var duration: Double = 0
        var voiced: Double = 0
        var trailingSilence: Double = 0
        var firstVoice: Date?
        var lastVoiceEnd: Date?
    }

    private let profile: [Float]
    private let deliver: (AVAudioPCMBuffer, Speaker, Date) -> Void
    var onError: ((String) -> Void)?
    var manualSpeaker: Speaker = .other
    private var window = Window()
    private var pending: [Window] = []
    private var drain: Task<Void, Never>?
    private var closed = false
    private var matcher = RoomSpeakerMatcher()

    fileprivate init(profile: [Float], deliver: @escaping (AVAudioPCMBuffer, Speaker, Date) -> Void) {
        self.profile = profile
        self.deliver = deliver
    }

    func append(_ buffer: AVAudioPCMBuffer, at date: Date) {
        guard !closed, buffer.frameLength > 0, buffer.format.sampleRate > 0 else { return }
        let duration = Double(buffer.frameLength) / buffer.format.sampleRate
        window.frames.append(VoiceFrame(buffer: buffer, date: date))
        window.duration += duration
        if buffer.signalLevel > 0.003 {
            window.voiced += duration
            window.trailingSilence = 0
            if window.firstVoice == nil { window.firstVoice = date }
            window.lastVoiceEnd = date.addingTimeInterval(duration)
        } else {
            window.trailingSilence += duration
        }
        if window.duration >= 1.35 || window.trailingSilence >= 0.26 { flush() }
    }

    private func flush() {
        guard !window.frames.isEmpty else { return }
        guard pending.count < 24, pending.reduce(0.0, { $0 + $1.duration }) < 7 else {
            fail("声纹识别未能跟上音频。")
            return
        }
        pending.append(window)
        window = Window()
        if drain == nil { drain = Task { [weak self] in await self?.deliverPending() } }
    }

    private func deliverPending() async {
        defer { drain = nil }
        while !Task.isCancelled, let next = pending.first {
            var score: Float?
            if next.voiced >= 0.24, next.duration >= 0.25 {
                do {
                    guard profile.count == 192 else { throw VoiceFailure("请先录入自己的声纹。") }
                    score = try await VoiceEmbeddings.shared.similarity(next.frames, profile: profile)
                } catch {
                    if !Task.isCancelled { fail(error.localizedDescription) }
                    return
                }
            }
            guard !Task.isCancelled else { return }
            pending.removeFirst()
            let speaker = matcher.role(score: score, speechStart: next.firstVoice, speechEnd: next.lastVoiceEnd)
            for frame in next.frames { deliver(frame.buffer, speaker, frame.date) }
        }
    }

    func finish() async {
        guard !closed else { return }
        closed = true
        flush()
        await drain?.value
    }

    func cancel() {
        closed = true
        drain?.cancel()
        pending.removeAll()
        window = Window()
    }

    // The first queued window stays here even while inference is running. A handoff
    // can replay that window and every later sample once, in microphone order.
    func finishManually() {
        let buffered = pending + [window]
        cancel()
        for segment in buffered {
            for frame in segment.frames { deliver(frame.buffer, manualSpeaker, frame.date) }
        }
    }

    private func fail(_ message: String) {
        finishManually()
        onError?(message)
    }
}
