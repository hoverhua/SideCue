import SwiftUI

@main
struct SideCueMobileApp: App {
    @StateObject private var store: SessionStore
    private let defaults: UserDefaults

    init() {
        var archive = SessionArchive.standard
        #if DEBUG && targetEnvironment(simulator)
        if let id = ProcessInfo.processInfo.environment["SIDECUE_TEST_ARCHIVE_ID"].flatMap(UUID.init(uuidString:)) {
            archive = SessionArchive(url: FileManager.default.temporaryDirectory.appendingPathComponent("history-ui-tests/" + id.uuidString + "/conversations.json"))
        }
        let suite = ProcessInfo.processInfo.environment["SIDECUE_TEST_DEFAULTS_SUITE"]
        let defaults = suite.flatMap { UserDefaults(suiteName: $0) } ?? .standard
        #else
        let defaults = UserDefaults.standard
        #endif
        self.defaults = defaults
        _store = StateObject(wrappedValue: SessionStore(archive: archive, defaults: defaults))
    }

    var body: some Scene {
        WindowGroup {
            MobileWorkspace().environmentObject(store).defaultAppStorage(defaults)
                .preferredColorScheme(.light)
                .environment(\.locale, Locale(identifier: "zh_CN"))
                .tint(MobileInk.evergreen)
        }
    }
}

private enum MobileSheet: Identifiable {
    case history, settings, examples, correction(SpokenTurn), listening(UUID?), report(Conversation)

    var id: String {
        switch self {
        case .history: return "history"
        case .settings: return "settings"
        case .examples: return "examples"
        case .listening(let id): return "listening." + (id?.uuidString ?? "new")
        case .report(let session): return "report." + session.id.uuidString
        case .correction(let turn): return turn.id.uuidString
        }
    }
}

private enum MobileScreen { case home, live, review }

private struct MobileWorkspace: View {
    @EnvironmentObject private var store: SessionStore
    @Environment(\.scenePhase) private var scenePhase
    @State private var screen = MobileScreen.home
    @State private var sheet: MobileSheet?
    @State private var listenTask: Task<Void, Never>?
    @State private var enrollmentTask: Task<Void, Never>?
    @State private var examples = ConversationExample.bundled

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 2) {
                if screen != .home {
                    MobileIconButton(icon: "chevron.left", label: "返回首页", id: "session.back") {
                        cancelPendingStart()
                        store.stop()
                        screen = .home
                    }
                    .accessibilityHint(store.isListening ? "停止聆听并保存本次对话" : "")
                    Text(screen == .review ? "会话回看" : (store.current?.isExample == true ? "预设示例" : "对话现场"))
                        .font(.headline).foregroundStyle(MobileInk.ink)
                } else { MobileBrand() }
                Spacer(minLength: 2)
                MobileIconButton(icon: "clock.arrow.circlepath", label: "会话记录", id: "home.history") { sheet = .history }
                    .disabled(store.isListening || store.isStarting || store.voiceEnrolling)
                MobileIconButton(icon: "slider.horizontal.3", label: "设置", id: "home.settings") { sheet = .settings }
                    .disabled(store.isStarting)
            }
            .padding(.leading, screen == .home ? 22 : 6).padding(.trailing, 12).padding(.vertical, 5)
            if screen != .home {
                MobileSessionView(reviewing: screen == .review,
                                  onListen: { sheet = .listening(store.current?.isExample == true ? nil : store.selectedID) },
                                  onCorrect: { sheet = .correction($0) },
                                  onSettings: { sheet = .settings },
                                  onReport: { if let session = store.current { sheet = .report(session) } })
                    .id(store.selectedID)
                    .id(screen)
            } else {
                home.disabled(store.isFinishing)
            }
        }
        .background(MobileInk.paper.ignoresSafeArea())
        .sheet(item: $sheet) { item in
            switch item {
            case .examples:
                examplePicker
            case .listening(let sessionID):
                let initial = sessionID == nil ? store.nextPreparation : (store.current?.preparation ?? SessionPreparation())
                ListeningSetupView(initial: initial) { draft in
                    try beginListening(with: draft, sessionID: sessionID)
                }
            case .correction(let turn):
                MobileCorrectionSheet(turn: turn) { text in
                    store.correctText(for: turn.id, to: text)
                }
            case .history:
                MobileHistory(select: { id in
                    openRecord(id)
                    sheet = nil
                }, selectedRecordDeleted: { screen = .home })
            case .report(let session):
                ConversationReviewView(conversation: session)
            case .settings:
                MobileSettings(settings: store.settings, locale: store.locale) {
                    enroll()
                }
                .interactiveDismissDisabled(store.voiceEnrolling)
            }
        }
        .onChange(of: scenePhase) { _, next in
            if next == .background {
                cancelPendingStart()
                enrollmentTask?.cancel()
                store.shutdown()
            }
        }
        .onChange(of: store.isListening) { _, value in
            // Keep the cue legible while the phone rests between two speakers.
            UIApplication.shared.isIdleTimerDisabled = value
        }
    }

    private var home: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                hero
                Button { sheet = .examples } label: {
                    HStack(spacing: 14) {
                        Image(systemName: "play.rectangle").font(.title2)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("体验示例").font(.headline)
                            Text(examples.map(\.title).joined(separator: " · "))
                                .font(.subheadline).foregroundStyle(MobileInk.muted)
                                .lineLimit(2)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption)
                    }.padding(16).foregroundStyle(MobileInk.ink)
                        .background(MobileInk.card, in: RoundedRectangle(cornerRadius: 17))
                }
                .buttonStyle(.plain).accessibilityIdentifier("home.demo")
                if !store.statusMessage.isEmpty { MobileNotice(message: store.statusMessage) }
                if !records.isEmpty {
                    VStack(alignment: .leading, spacing: 11) {
                        HStack {
                            Text("最近对话").font(.title3.bold())
                            Spacer()
                            Button("查看全部") { sheet = .history }.font(.footnote.weight(.medium))
                        }
                        ForEach(records.prefix(3)) { session in
                            MobileHistoryRow(session: session, location: "home", select: openRecord)
                        }
                    }.foregroundStyle(MobileInk.ink)
                }
            }
            .padding(.horizontal, 20).padding(.top, 17).padding(.bottom, 26)
        }.scrollIndicators(.hidden)
    }

    private var records: [Conversation] { store.sessions.filter(\.hasContent) }

    private var examplePicker: some View {
        NavigationStack {
            List(examples) { example in
                Button(example.title) {
                    store.startDemo(example)
                    screen = .live
                    sheet = nil
                }
                .accessibilityIdentifier("demo." + example.id)
            }
            .navigationTitle("体验示例")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { sheet = nil }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .task {
            let updated = await ExampleCatalog.fetch()
            if !Task.isCancelled { examples = updated }
        }
    }

    private func openRecord(_ id: UUID) {
        store.select(id)
        screen = .review
    }

    private var hero: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("实时对话").font(.title.bold()).foregroundStyle(.white)
            Button { sheet = .settings } label: {
                Label(store.modelReadiness.label(model: store.settings.serviceModel), systemImage: "slider.horizontal.3")
                    .font(.subheadline.weight(.medium)).foregroundStyle(MobileInk.mint)
                    .frame(minHeight: 44)
            }
            .accessibilityIdentifier("home.modelSettings")
            MobileWave().frame(height: 72).padding(.horizontal, -20).padding(.bottom, 14)
            Button { sheet = .listening(nil) } label: {
                HStack {
                    Label("开始聆听", systemImage: "mic.fill")
                    Spacer()
                    Image(systemName: "arrow.up.right")
                }.padding(.horizontal, 17)
            }.buttonStyle(MobilePrimary(light: true)).accessibilityIdentifier("home.listen")
                .accessibilityHint("可先填写背景并添加文件")
                .disabled(store.voiceEnrolling || store.isFinishing)
        }.padding(20)
            .background(LinearGradient(colors: [MobileInk.evergreen, MobileInk.dark], startPoint: .topLeading, endPoint: .bottomTrailing),
                        in: RoundedRectangle(cornerRadius: 26))
            .clipShape(RoundedRectangle(cornerRadius: 26))
    }

    private func enroll() {
        guard enrollmentTask == nil else { return }
        enrollmentTask = Task {
            defer { enrollmentTask = nil }
            guard !Task.isCancelled else { return }
            await store.enrollVoice()
        }
    }

    private func beginListening(with draft: SessionPreparation, sessionID: UUID?) throws {
        guard listenTask == nil, !store.voiceEnrolling, scenePhase != .background else { return }
        if let sessionID {
            guard let current = store.current, current.id == sessionID else { return }
            let previous = current.preparation ?? SessionPreparation()
            var updated = previous
            updated.background = draft.background
            updated.documents = draft.documents
            if updated != previous {
                try store.savePreparation(updated, for: sessionID)
            }
        } else {
            store.newSession(preparation: draft)
        }
        screen = .live
        listenTask = Task {
            guard !Task.isCancelled else { return }
            await store.start()
            if !Task.isCancelled { listenTask = nil }
        }
    }

    private func cancelPendingStart() {
        listenTask?.cancel()
        listenTask = nil
    }
}
