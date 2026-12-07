import Foundation
import Combine

@MainActor
final class SessionStore: ObservableObject {
    typealias Generate = ([SpokenTurn], UUID, ModelSettings, SessionPreparation, @escaping @MainActor (String) -> Void) async throws -> Void

    @Published private(set) var sessions: [Conversation] = []
    @Published private(set) var selectedID: UUID?
    @Published private(set) var nextPreparation = SessionPreparation()
    @Published var mode: CaptureMode = .call
    @Published private(set) var roomSpeaker: Speaker = .other
    @Published private(set) var isListening = false
    @Published private(set) var isStarting = false
    @Published private(set) var statusMessage = ""
    @Published var automaticallyReviews = false {
        didSet { defaults.set(automaticallyReviews, forKey: "automaticallyReviews") }
    }
    @Published private(set) var settings: ModelSettings
    @Published private(set) var modelReadiness: ModelReadiness = .needsSetup
    @Published private(set) var locale: String
    @Published private(set) var partials: [Speaker: String] = [:]
    var current: Conversation? { sessions.first { $0.id == selectedID } }

    @Published private(set) var voiceEnrolled = RoomVoiceProfile.shared.enrolled
    @Published private(set) var voiceEnrolling = false
    @Published private(set) var voiceAutomaticEnabled: Bool
    @Published private(set) var usingAutomaticVoice = false
    var voiceAvailable: Bool { RoomVoiceProfile.available }
    var automaticVoiceReady: Bool { voiceAutomaticEnabled && voiceEnrolled && voiceAvailable }

    func setVoiceAutomaticEnabled(_ enabled: Bool) {
        guard !voiceEnrolling, !isStarting, !isListening || !enabled else { return }
        if isListening, mode == .room {
            audio.useManualVoice()
            usingAutomaticVoice = false
        }
        voiceAutomaticEnabled = enabled
        defaults.set(enabled, forKey: "voiceAutomaticEnabled")
    }

    func enrollVoice() async {
        guard !voiceEnrolling, !isListening, !isStarting else { return }
        voiceEnrolling = true
        statusMessage = "请单独说几句话，言伴正在学习你的声音…"
        defer { voiceEnrolling = false }
        do {
            try await RoomVoiceProfile.shared.enroll()
            voiceEnrolled = RoomVoiceProfile.shared.enrolled
            voiceAutomaticEnabled = true
            defaults.set(true, forKey: "voiceAutomaticEnabled")
            statusMessage = "已录入你的声音。自己的发言会标为「我」，其他人的发言标为「对方」。"
        } catch { statusMessage = error.localizedDescription }
    }

    func forgetVoice() {
        guard !voiceEnrolling, !isListening, !isStarting else { return }
        RoomVoiceProfile.shared.forget()
        voiceEnrolled = RoomVoiceProfile.shared.enrolled
        statusMessage = voiceEnrolled ? "清除声音特征失败，请重试。" : "已清除本机保存的声音特征。"
    }

    private let audio = AudioCapture()
    private let archive: SessionArchive
    private var pendingReviewDeletions: Set<UUID> = []
    private let suppliedReviewStore: InterviewPracticeStore?
    private lazy var reviewStore: InterviewPracticeStore = {
        if let suppliedReviewStore { return suppliedReviewStore }
        if archive.url == SessionArchive.standard.url { return .shared }
        return InterviewPracticeStore(url: archive.url.deletingLastPathComponent().appendingPathComponent("interview-practice.json"))
    }()
    private let defaults: UserDefaults
    private let generate: Generate?
    var canGenerateCues: Bool {
        #if os(iOS)
        generate != nil || settings.allowsConversationSharing
        #else
        true
        #endif
    }
    private var canSave = true
    private var captureID: UUID?
    private var pending: [UUID: SpokenTurn] = [:]
    private var inputWords: [UUID: [UUID: String]] = [:]
    private var cueTasks: [UUID: Task<Void, Never>] = [:]
    @Published private(set) var isFinishing = false
    private var discardingInput = false

    init(archive: SessionArchive = .standard, defaults: UserDefaults = .standard,
         reviewStore: InterviewPracticeStore? = nil, generate: Generate? = nil) {
        self.suppliedReviewStore = reviewStore
        self.archive = archive
        self.defaults = defaults
        self.generate = generate
        automaticallyReviews = defaults.bool(forKey: "automaticallyReviews")
        automaticallySuggests = defaults.object(forKey: "automaticallySuggests") as? Bool ?? true
        voiceAutomaticEnabled = defaults.object(forKey: "voiceAutomaticEnabled") as? Bool ?? true
        let storedModel = defaults.data(forKey: "model")
        settings = storedModel.flatMap { try? JSONDecoder().decode(ModelSettings.self, from: $0) } ?? ModelSettings()
        locale = defaults.string(forKey: "locale") ?? "zh-CN"
        if !defaults.bool(forKey: "migratedModelKeyScopes") {
            do {
                for provider in ModelSettings.legacyCredentialOwners(in: storedModel, active: settings) {
                    var owner = settings
                    owner.kind = provider
                    try ModelKeychain.migrateLegacyCredential(for: owner)
                }
                defaults.set(true, forKey: "migratedModelKeyScopes")
            } catch {
                statusMessage = "旧模型密钥暂时无法迁移，请解锁设备后重新打开言伴，或在设置中重新输入。"
            }
        }
        refreshModelReadiness()
        #if os(iOS)
        mode = .room
        #else
        mode = defaults.string(forKey: "mode").flatMap(CaptureMode.init(rawValue:)) ?? .call
        #endif
        do {
            let snapshot = try archive.loadSnapshot()
            sessions = snapshot.sessions
            nextPreparation = snapshot.nextPreparation
            pendingReviewDeletions = snapshot.pendingReviewDeletions ?? []
            finishReviewDeletions()
        } catch {
            canSave = false
            statusMessage = "历史记录读取失败。本次对话仅在内存中保留，原文件位于 " + archive.url.path
        }
    }

    var recentPreparations: [SessionPreparation] {
        var recent: [SessionPreparation] = []
        for session in sessions.sorted(by: { $0.createdAt > $1.createdAt }) where !session.isExample {
            if let prep = session.preparation, !prep.isEmpty, !recent.contains(prep) {
                recent.append(prep)
                if recent.count == 10 { break }
            }
        }
        return recent
    }

    @Published var automaticallySuggests = true {
        didSet { defaults.set(automaticallySuggests, forKey: "automaticallySuggests") }
    }

    enum RecordImportResult: Equatable { case added, alreadyPresent, differentVersion }

    func importRecord(_ package: ConversationPackage, allowCopy: Bool = false) throws -> RecordImportResult {
        guard canSave else {
            throw CocoaError(.fileWriteNoPermission, userInfo: [NSLocalizedDescriptionKey: "会话存档暂时无法写入。"])
        }
        let fingerprint = try package.fingerprint()
        let related = sessions.filter { $0.id == package.record.id || $0.importedRecord?.sourceID == package.record.id }
        for local in related {
            if local.importedRecord?.fingerprint == fingerprint { return .alreadyPresent }
            let current = ConversationPackage(session: local, review: reviewStore.review(for: local))
            if (try? current.fingerprint()) == fingerprint { return .alreadyPresent }
        }
        let isCopy = !related.isEmpty
        guard !isCopy || allowCopy else { return .differentVersion }
        var imported = package.record.conversation()
        if isCopy {
            imported.id = UUID()
            imported.title += "（导入副本）"
        }
        let review = package.record.review.map {
            InterviewPracticeStore.SavedReview(signature: InterviewPracticeStore.signature(of: imported), report: $0)
        }
        imported.importedRecord = ImportedRecordInfo(sourceID: package.record.id, sourceTitle: package.record.title, fingerprint: fingerprint, review: review)
        var updated = sessions
        updated.insert(imported, at: 0)
        try archive.save(updated, nextPreparation: nextPreparation, pendingReviewDeletions: pendingReviewDeletions)
        sessions = updated
        return .added
    }

    func savePreparation(_ value: SessionPreparation, for sessionID: UUID?) throws {
        guard canSave else {
            throw NSError(domain: "SideCue", code: 2, userInfo: [NSLocalizedDescriptionKey: "会话存档暂时无法读取，资料尚未保存。"])
        }
        if let sessionID {
            guard let i = sessions.firstIndex(where: { $0.id == sessionID }), !sessions[i].isExample else {
                throw NSError(domain: "SideCue", code: 3, userInfo: [NSLocalizedDescriptionKey: "当前会话无法修改资料。"])
            }
            var updated = sessions
            updated[i].preparation = value.isEmpty ? nil : value
            updated[i].refreshTitle()
            try archive.save(updated, nextPreparation: nextPreparation, pendingReviewDeletions: pendingReviewDeletions)
            sessions = updated
        } else {
            try archive.save(sessions, nextPreparation: value, pendingReviewDeletions: pendingReviewDeletions)
            nextPreparation = value
        }
    }

    func canDeleteSession(_ id: UUID) -> Bool {
        sessions.contains { $0.id == id } &&
            (id != selectedID || !(isListening || isStarting || isFinishing || voiceEnrolling))
    }

    func deleteSession(_ id: UUID) throws {
        guard sessions.contains(where: { $0.id == id }) else { return }
        guard canDeleteSession(id) else {
            throw NSError(domain: "SideCue", code: 4, userInfo: [NSLocalizedDescriptionKey: "请先结束当前会话，再删除记录。"])
        }
        guard canSave else {
            throw NSError(domain: "SideCue", code: 5, userInfo: [NSLocalizedDescriptionKey: "会话存档暂时无法读取，请重新打开言伴后再试。"])
        }

        let remaining = sessions.filter { $0.id != id }
        let pendingIDs = pendingReviewDeletions.union([id])
        // The transcript and its review live in separate archives. Persist the cleanup request
        // with the deletion so an interruption between writes can be recovered at next launch.
        try archive.save(remaining, nextPreparation: nextPreparation, pendingReviewDeletions: pendingIDs)
        pendingReviewDeletions = pendingIDs
        sessions = remaining
        if selectedID == id {
            selectedID = nil
            for task in cueTasks.values { task.cancel() }
            cueTasks.removeAll()
            inputWords.removeAll()
            pending.removeAll()
            partials.removeAll()
            statusMessage = ""
        }
        finishReviewDeletions()
    }

    private func finishReviewDeletions() {
        guard !pendingReviewDeletions.isEmpty else { return }
        guard reviewStore.removeConversationReviews(pendingReviewDeletions) else {
            statusMessage = "会话已删除，复盘清理将在下次打开言伴时重试。"
            return
        }
        // The remaining IDs on disk are harmless if this final save is interrupted.
        pendingReviewDeletions.removeAll()
        persist()
    }

    func newSession(preparation: SessionPreparation? = nil) {
        guard !voiceEnrolling else { return }
        let context = preparation ?? nextPreparation
        var session = Conversation(preparation: context.isEmpty ? nil : context)
        session.refreshTitle()
        activateNewSession(session, consumePreparation: true)
    }

    private func activateNewSession(_ session: Conversation, consumePreparation: Bool) {
        leaveSession()
        sessions.removeAll { !$0.hasContent }
        sessions.insert(session, at: 0)
        selectedID = session.id
        if consumePreparation { nextPreparation = SessionPreparation() }
        persist()
    }

    func select(_ id: UUID) {
        guard !voiceEnrolling, id != selectedID, sessions.contains(where: { $0.id == id }) else { return }
        leaveSession()
        selectedID = id
    }

    func start() async {
        guard !voiceEnrolling, !isStarting, !isListening, !isFinishing else { return }
        if current == nil || current?.isExample == true { newSession() }
        guard let id = selectedID else { return }
        let token = UUID()
        captureID = token
        isStarting = true
        statusMessage = ""
        defaults.set(mode.rawValue, forKey: "mode")
        do {
            try await audio.start(mode: mode, locale: locale, automaticVoice: automaticVoiceReady, onManualFallback: { [weak self] message in
                guard let self, self.captureID == token else { return }
                self.usingAutomaticVoice = false
                if !self.isFinishing { self.statusMessage = "已切换为手动选择发言人，聆听继续。" + message }
            }, onEvent: { [weak self] event in
                guard let self, self.captureID == token else { return }
                self.receive(event, sessionID: id, allowCue: !self.discardingInput)
            }, onError: { [weak self] message in
                guard let self, self.captureID == token else { return }
                self.abortAudio()
                self.statusMessage = message
            })
            guard captureID == token else { return }
            audio.setRoomSpeaker(roomSpeaker)
            usingAutomaticVoice = audio.usingAutomaticVoice
            isStarting = false
            isListening = true
        } catch {
            guard captureID == token else { return }
            abortAudio()
            statusMessage = error.localizedDescription
        }
    }

    func stop() {
        guard isListening && !isFinishing, let token = captureID else {
            if isStarting && !isFinishing { abortAudio() }
            return
        }
        isFinishing = true
        isStarting = true
        isListening = false
        usingAutomaticVoice = false
        statusMessage = "正在保存最后几句发言…"
        Task {
            guard captureID == token else { return }
            await audio.finish()
            guard captureID == token else { return }
            finishPartials()
            captureID = nil
            isStarting = false
            isFinishing = false
            if canSave { statusMessage = "" }
            if automaticallyReviews, settings.kind.usesService, reviewStore.canGenerate(settings),
               let session = current, !session.isExample, session.turns.contains(where: { $0.speaker == .me }) {
                if reviewStore.review(for: session) == nil {
                    reviewStore.reviewConversation(session, settings: settings)
                }
            }
        }
    }

    func setRoomSpeaker(_ speaker: Speaker) {
        roomSpeaker = speaker
        audio.setRoomSpeaker(speaker)
    }

    private func abortAudio() {
        discardingInput = true
        defer { discardingInput = false }
        isFinishing = true
        audio.stop()
        finishPartials()
        captureID = nil
        isStarting = false
        isListening = false
        usingAutomaticVoice = false
        isFinishing = false
    }

    private func finishPartials() {
        if let id = selectedID {
            for turn in pending.values { record(turn, in: id, allowCue: false) }
        }
        pending.removeAll()
        partials.removeAll()
    }

    private func leaveSession() {
        if captureID != nil { abortAudio() }
        for task in cueTasks.values { task.cancel() }
        cueTasks.removeAll()
        inputWords.removeAll()
        if let i = sessions.firstIndex(where: { $0.id == selectedID }) {
            for j in sessions[i].cues.indices where sessions[i].cues[j].state == .generating {
                sessions[i].cues[j].state = .interrupted
            }
        }
        persist()
        if canSave { statusMessage = "" }
    }

    func shutdown() { leaveSession() }

    func addText(_ text: String, speaker: Speaker) {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        if current == nil || current?.isExample == true { newSession() }
        guard let id = selectedID else { return }
        record(SpokenTurn(speaker: speaker, text: cleaned), in: id, allowCue: true)
    }

    func receive(_ event: SpeechEvent, sessionID: UUID, allowCue: Bool = true) {
        guard sessionID == selectedID else { return }
        let text = event.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let turn = SpokenTurn(id: event.id, speaker: event.speaker, text: text,
                              date: pending[event.id]?.date ?? event.date)
        if event.isFinal {
            pending[event.id] = nil
            partials[event.speaker] = pending.values.filter { $0.speaker == event.speaker }.max { $0.date < $1.date }?.text
            record(turn, in: sessionID, allowCue: allowCue)
        } else if current?.turns.contains(where: { $0.id == event.id }) != true {
            pending[event.id] = turn
            partials[event.speaker] = text
        }
    }

    private func record(_ turn: SpokenTurn, in id: UUID, allowCue: Bool) {
        guard let index = sessions.firstIndex(where: { $0.id == id }) else { return }
        let existing = sessions[index].turns.contains { $0.id == turn.id }
        sessions[index].record(turn)
        persist()
        guard allowCue, canGenerateCues else { return }
        if automaticallySuggests && !existing && turn.speaker == .other && QuestionDetector.matches(turn.text) {
            requestCue(for: turn.id)
        } else if turn.speaker == .me, let cue = sessions[index].cues.last,
                  let snapshot = inputWords[cue.id], snapshot[turn.id] != turn.text,
                  let question = sessions[index].turns.first(where: { $0.id == cue.questionID }),
                  turn.date < question.date {
            // Independent recognizers can deliver my earlier reply after the other
            // person's follow-up. Refresh only when that request missed my actual words.
            discardCue(cue, sessionIndex: index)
            requestCue(for: question.id)
        }
    }

    func changeSpeaker(for id: UUID, to speaker: Speaker) {
        guard let i = sessions.firstIndex(where: { $0.id == selectedID }), !sessions[i].isExample,
              let j = sessions[i].turns.firstIndex(where: { $0.id == id }), sessions[i].turns[j].speaker != speaker else { return }
        defer { persist() }
        let latest = sessions[i].cues.last
        sessions[i].turns[j].speaker = speaker
        if speaker == .me, let cue = sessions[i].cues.first(where: { $0.questionID == id }) {
            discardCue(cue, sessionIndex: i)
        }
        if let latest, latest.questionID != id,
           sessions[i].history(through: latest.questionID).contains(where: { $0.id == id }) {
            discardCue(latest, sessionIndex: i)
            requestCue(for: latest.questionID)
        } else if automaticallySuggests && speaker == .other && QuestionDetector.matches(sessions[i].turns[j].text) {
            requestCue(for: id)
        }
    }

    func correctText(for id: UUID, to text: String) {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, let i = sessions.firstIndex(where: { $0.id == selectedID }), !sessions[i].isExample,
              var turn = sessions[i].turns.first(where: { $0.id == id }), turn.text != cleaned else { return }
        defer { persist() }
        turn.text = cleaned
        sessions[i].record(turn)
        let latest = sessions[i].cues.last
        if let ownCue = sessions[i].cues.first(where: { $0.questionID == id }) {
            discardCue(ownCue, sessionIndex: i)
        }
        if latest?.questionID == id {
            requestCue(for: id)
        } else if let latest, sessions[i].history(through: latest.questionID).contains(where: { $0.id == id }) {
            discardCue(latest, sessionIndex: i)
            requestCue(for: latest.questionID)
        } else if automaticallySuggests && turn.speaker == .other && QuestionDetector.matches(cleaned) {
            requestCue(for: id)
        }
    }

    private func discardCue(_ cue: Cue, sessionIndex: Int) {
        cueTasks.removeValue(forKey: cue.id)?.cancel()
        inputWords[cue.id] = nil
        sessions[sessionIndex].cues.removeAll { $0.id == cue.id }
    }

    func requestCue(for questionID: UUID) {
        guard canGenerateCues, let i = sessions.firstIndex(where: { $0.id == selectedID }),
              sessions[i].turns.first(where: { $0.id == questionID })?.speaker == .other else { return }
        let sessionID = sessions[i].id
        let history = sessions[i].history(through: questionID, pending: Array(pending.values))
        if let existing = sessions[i].cues.firstIndex(where: { $0.questionID == questionID }) {
            guard sessions[i].cues[existing].state != .generating else { return }
            discardCue(sessions[i].cues[existing], sessionIndex: i)
        }
        // Keep the newest question responsive even if an earlier model request is slow.
        // Its partial answer remains on its card and can be generated again later.
        for j in sessions[i].cues.indices where sessions[i].cues[j].state == .generating {
            cueTasks.removeValue(forKey: sessions[i].cues[j].id)?.cancel()
            sessions[i].cues[j].state = .interrupted
        }
        let cue = Cue(questionID: questionID)
        sessions[i].cues.append(cue)
        inputWords = [cue.id: Dictionary(uniqueKeysWithValues: history.filter { $0.speaker == .me }.map { ($0.id, $0.text) })]
        persist()
        let model = settings
        let preparation = sessions[i].preparation ?? SessionPreparation()
        let generator = generate ?? CueProvider.stream
        cueTasks[cue.id] = Task { [weak self] in
            do {
                try Task.checkCancellation()
                try await generator(history, questionID, model, preparation) { [weak self] text in
                    self?.updateCue(cue.id, sessionID: sessionID, text: text, state: .generating)
                }
                try Task.checkCancellation()
                self?.updateCue(cue.id, sessionID: sessionID, text: nil, state: .ready)
            } catch {
                if !Task.isCancelled {
                    self?.updateCue(cue.id, sessionID: sessionID, text: error.localizedDescription, state: .failed)
                }
            }
            self?.cueTasks[cue.id] = nil
        }
    }

    private func updateCue(_ id: UUID, sessionID: UUID, text: String?, state: CueState) {
        guard let i = sessions.firstIndex(where: { $0.id == sessionID }),
              let j = sessions[i].cues.firstIndex(where: { $0.id == id }),
              sessions[i].cues[j].state == .generating else { return }
        if let text { sessions[i].cues[j].text = text }
        sessions[i].cues[j].state = state
        if state != .generating { persist() }
    }

    private func refreshModelReadiness() {
        modelReadiness = ModelReadiness(settings: settings,
                                        hasKey: settings.kind.requiresKey && ModelKeychain.hasSavedKey(for: settings))
    }

    func recordSavedModelTest(_ draft: ModelSettings, keyChanged: Bool, passedAt: Date?) {
        var current = settings
        current.verifiedAt = draft.verifiedAt
        guard current == draft, !keyChanged, settings.kind.usesService else { return }
        current.verifiedAt = passedAt
        guard let data = try? JSONEncoder().encode(current) else { return }
        defaults.set(data, forKey: "model")
        settings = current
        refreshModelReadiness()
    }

    func saveSettings(_ settings: ModelSettings, key: String?, locale: String, verifiedAt: Date? = nil) throws {
        var saved = settings
        if settings.kind.usesService {
            _ = try CueProvider.endpoint(for: settings.serviceAddress)
            guard !settings.serviceModel.isEmpty else {
                throw NSError(domain: "SideCue", code: 1, userInfo: [NSLocalizedDescriptionKey: "请填写模型名称。"])
            }
            if let key {
                let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
                try ModelKeychain.save(trimmed, for: settings)
                if trimmed.isEmpty && settings.kind.requiresKey {
                    saved.kind = .unconfigured
                }
            } else if settings.kind.requiresKey && !ModelKeychain.hasSavedKey(for: settings) {
                throw NSError(domain: "SideCue", code: 1, userInfo: [NSLocalizedDescriptionKey: "请填写\(settings.kind.displayName) 的 API 密钥。"])
            }
        }
        // A successful probe is specific to the endpoint, model, options and credential
        // tested. A plain save can keep that evidence only for the unchanged configuration.
        saved.verifiedAt = self.settings.verifiedAt
        if saved != self.settings || key != nil || !saved.kind.usesService { saved.verifiedAt = nil }
        if saved.kind.usesService, let verifiedAt { saved.verifiedAt = verifiedAt }
        #if os(iOS)
        if !saved.allowsConversationSharing { saved.allowsConversationSharing = false }
        #endif
        defaults.set(try JSONEncoder().encode(saved), forKey: "model")
        defaults.set(true, forKey: "migratedModelKeyScopes")
        defaults.set(locale, forKey: "locale")
        #if os(iOS)
        if self.settings.allowsConversationSharing,
           !saved.allowsConversationSharing || (try? ModelKeychain.account(for: self.settings)) != (try? ModelKeychain.account(for: saved)) {
            for task in cueTasks.values { task.cancel() }
            cueTasks.removeAll()
            inputWords.removeAll()
            for i in sessions.indices {
                for j in sessions[i].cues.indices where sessions[i].cues[j].state == .generating {
                    sessions[i].cues[j].state = .interrupted
                }
            }
            for id in reviewStore.busy { reviewStore.cancel(id) }
            persist()
        }
        #endif
        self.settings = saved
        refreshModelReadiness()
        self.locale = locale
    }

    private func persist() {
        guard canSave else { return }
        do { try archive.save(sessions, nextPreparation: nextPreparation, pendingReviewDeletions: pendingReviewDeletions) }
        catch { statusMessage = "保存对话失败：" + error.localizedDescription }
    }

    func startDemo(_ example: ConversationExample = .kafka) {
        guard !voiceEnrolling, !isStarting, !isListening, !isFinishing else { return }
        var session = Conversation(title: "示例 · " + example.title, isExample: true)
        for exchange in example.exchanges {
            let question = SpokenTurn(speaker: .other, text: exchange.question)
            session.record(question)
            session.cues.append(Cue(questionID: question.id, text: exchange.suggestion, state: .ready))
            if let reply = exchange.spokenReply { session.record(SpokenTurn(speaker: .me, text: reply)) }
        }
        activateNewSession(session, consumePreparation: false)
    }
}
