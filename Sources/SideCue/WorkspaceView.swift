import SwiftUI

enum CuePalette {
    static let paper = Color(red: 0.973, green: 0.968, blue: 0.945)
    static let panel = Color(red: 1.0, green: 0.997, blue: 0.976)
    static let ink = Color(red: 0.063, green: 0.190, blue: 0.174)
    static let dark = Color(red: 0.047, green: 0.159, blue: 0.147)
    static let deep = Color(red: 0.067, green: 0.230, blue: 0.204)
    static let teal = Color(red: 0.09, green: 0.40, blue: 0.31)
    static let mint = Color(red: 0.78, green: 0.94, blue: 0.76)
    static let pale = Color(red: 0.923, green: 0.954, blue: 0.884)
    static let muted = Color(red: 0.334, green: 0.398, blue: 0.355)
    static let subtle = Color(red: 0.847, green: 0.861, blue: 0.807)
    static let warm = Color(red: 0.976, green: 0.894, blue: 0.771)
}

private enum WorkspacePage: Equatable {
    case home, live, history, review(UUID)
    var isReview: Bool {
        if case .review = self { return true }
        return false
    }
}

private enum WorkspaceSheet: Identifiable {
    case settings, listening(UUID?), report(Conversation)

    var id: String {
        switch self {
        case .report(let session): return "report." + session.id.uuidString
        case .settings: return "settings"
        case .listening(let sessionID): return "listening." + (sessionID?.uuidString ?? "new")
        }
    }
}

struct WorkspaceView: View {
    @EnvironmentObject private var store: SessionStore
    @State private var page = WorkspacePage.home
    @State private var sheet: WorkspaceSheet?
    @State private var historySearch = ""
    @State private var pendingDeletion: Conversation?
    @State private var deletionError: String?
    @Environment(\.openWindow) private var openWindow

    private var capturing: Bool {
        store.isListening || store.isStarting || store.isFinishing
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar.disabled(store.voiceEnrolling)
            VStack(spacing: 0) {
                header
                Rectangle().fill(CuePalette.subtle).frame(height: 1)
                if let deletionError {
                    HStack {
                        StatusBanner(message: deletionError)
                        Button("关闭") { self.deletionError = nil }
                    }.padding(.horizontal, 28).padding(.top, 12)
                }
                switch page {
                case .home:
                    welcome
                case .history:
                    history
                case .live, .review:
                    ConversationDesk(isReview: page.isReview, openListening: {
                        sheet = .listening(store.current?.isExample == true ? nil : store.selectedID)
                    }, openSettings: { sheet = .settings })
                    .id(store.selectedID)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(CuePalette.paper)
        }
        .font(.system(size: 14))
        .foregroundStyle(CuePalette.ink)
        .frame(minWidth: 980, minHeight: 650)
        .tint(CuePalette.teal)
        .preferredColorScheme(.light)
        .focusedSceneValue(\.newListeningSession, canStartNewSession ? { sheet = .listening(nil) } : nil)
        .alert("删除这条会话记录？", isPresented: Binding(
            get: { pendingDeletion != nil },
            set: { if !$0 { pendingDeletion = nil } }
        ), presenting: pendingDeletion) { session in
            Button("取消", role: .cancel) {}
            Button("删除会话", role: .destructive) { delete(session) }
        } message: { session in
            Text("将从本机永久删除「" + session.title + "」的发言、回答提示、会话资料和关联复盘。")
        }
        .sheet(item: $sheet) { item in
            switch item {
            case .settings:
                ProviderSheet(settings: store.settings, locale: store.locale)
                    .environmentObject(store)
            case .report(let session):
                ConversationReviewView(conversation: session)
            case .listening(let sessionID):
                let initial = preparation(for: sessionID)
                ListeningSetupView(initial: initial) { draft in
                    if let sessionID {
                        var updated = initial
                        updated.background = draft.background
                        updated.documents = draft.documents
                        if updated != initial { try store.savePreparation(updated, for: sessionID) }
                    } else {
                        store.newSession(preparation: draft)
                    }
                    page = .live
                    Task { await store.start() }
                }
            }
        }
    }

    private var canStartNewSession: Bool {
        !capturing && !store.voiceEnrolling && sheet == nil
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 11) {
                BrandGlyph().frame(width: 37, height: 37)
                VStack(alignment: .leading, spacing: 2) {
                    Text("SideCue").font(.system(size: 23, weight: .semibold, design: .rounded))
                    Text("言伴").font(.system(size: 11, weight: .medium)).tracking(3).foregroundStyle(CuePalette.mint)
                }
            }
            .padding(.leading, 6)
            .padding(.top, 29)

            VStack(spacing: 5) {
                sideItem("对话工作台", icon: "waveform", selected: page == .home || page == .live) {
                    page = capturing ? .live : .home
                }
                sideItem("会话记录", icon: "clock.arrow.circlepath", selected: page == .history || page.isReview) {
                    page = .history
                }
                    .accessibilityIdentifier("workspace.history")
            }
            .padding(.top, 41)

            HStack {
                Text("最近会话").font(.system(size: 11, weight: .semibold)).foregroundStyle(.white.opacity(0.60))
                Spacer()
                Button { sheet = .listening(nil) } label: {
                    Image(systemName: "plus").frame(width: 24, height: 24)
                }
                .buttonStyle(PressStyle()).disabled(!canStartNewSession).help("新建会话").accessibilityLabel("新建会话")
            }
            .padding(.horizontal, 10)
            .padding(.top, 28)
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    if recentSessions.isEmpty {
                        Text("暂无会话").font(.system(size: 12)).foregroundStyle(.white.opacity(0.53))
                            .padding(.horizontal, 10).padding(.top, 7)
                    }
                    ForEach(Array(recentSessions.prefix(10)), id: \.id) { session in
                        HStack(spacing: 1) {
                            Button { open(session) } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: "text.bubble").font(.system(size: 12))
                                    Text(page == .live ? session.liveDisplayTitle : session.title)
                                        .font(.system(size: 12)).lineLimit(1)
                                    Spacer(minLength: 0)
                                }
                                .padding(.leading, 10).frame(height: 31)
                                .foregroundStyle(session.id == store.selectedID && (page.isReview || page == .live) ? CuePalette.mint : .white.opacity(0.74))
                                .contentShape(Rectangle())
                            }.buttonStyle(PressStyle())
                                .disabled(capturing && session.id != store.selectedID)
                            deleteButton(for: session, location: "sidebar")
                                .foregroundStyle(.white.opacity(0.72))
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.padding(.top, 3)

            Rectangle().fill(.white.opacity(0.15)).frame(height: 1).padding(.bottom, 13)
            sideItem("设置", icon: "slider.horizontal.3", selected: false) { sheet = .settings }
                .padding(.bottom, 18)
        }
        .padding(.horizontal, 16).frame(width: 186).frame(maxHeight: .infinity)
        .foregroundStyle(.white).background(CuePalette.dark)
    }

    private func sideItem(_ label: String, icon: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: icon).font(.system(size: 15, weight: .medium)).frame(width: 19)
                Text(label).font(.system(size: 13, weight: selected ? .semibold : .medium)).fixedSize()
                Spacer(minLength: 0)
                if selected { Circle().fill(CuePalette.mint).frame(width: 5, height: 5) }
            }
            .padding(.horizontal, 12).frame(height: 39)
            .foregroundStyle(selected ? CuePalette.mint : .white.opacity(0.82))
            .background(selected ? .white.opacity(0.10) : .clear, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }.buttonStyle(PressStyle())
    }

    private var activeStatus: String? {
        if store.voiceEnrolling { return "正在录入声纹" }
        if store.isFinishing { return "正在保存" }
        if store.isStarting { return "正在连接" }
        return store.isListening ? "正在聆听" : nil
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: (page == .history || page.isReview) ? "clock.arrow.circlepath" : "waveform.path")
                .font(.system(size: 16, weight: .medium)).foregroundStyle(CuePalette.teal)
            Text(page.isReview ? "会话回看" : (page == .history ? "会话记录" : "对话工作台"))
                .font(.system(size: 18, weight: .semibold))
            Spacer()
            if page.isReview, let session = store.current {
                deleteButton(for: session, location: "review").foregroundStyle(CuePalette.muted)
            }
            if (page.isReview || page == .live) && store.current?.isExample != true {
                if let session = store.current, session.turns.contains(where: { $0.speaker == .me }),
                   !store.isListening && !store.isStarting && !store.isFinishing {
                    Button { sheet = .report(session) } label: {
                        Label("会话复盘", systemImage: "list.clipboard")
                    }.buttonStyle(CueButtonStyle(.bordered))
                }
                Button { openWindow(id: "floating-cue") } label: {
                    Label("悬浮提示", systemImage: "macwindow.on.rectangle")
                }.buttonStyle(CueButtonStyle(.bordered))
            }
            if let activeStatus {
                HStack(spacing: 8) {
                    Circle().fill(CuePalette.teal).frame(width: 7, height: 7)
                    Text(activeStatus)
                        .font(.system(size: 12, weight: .medium)).foregroundStyle(CuePalette.teal)
                }
            }
        }
        .padding(.horizontal, 28).frame(height: 64)
    }

    private var welcome: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 21).fill(CuePalette.deep)
                    GeometryReader { geo in
                        SoundArtwork()
                            .frame(width: geo.size.width * 0.38, height: geo.size.height)
                            .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.16)], startPoint: .leading, endPoint: .trailing))
                            .frame(maxWidth: .infinity, alignment: .trailing)
                    }.clipShape(RoundedRectangle(cornerRadius: 21))
                    VStack(alignment: .leading, spacing: 0) {
                        Text("开始一场对话")
                            .font(.system(size: 37, weight: .semibold)).foregroundStyle(.white)
                        Text("实时转写发言，在对方提问时获得回答提示。")
                            .font(.system(size: 14)).foregroundStyle(.white.opacity(0.8))
                            .padding(.top, 10)
                        HStack(spacing: 14) {
                            Button { sheet = .listening(nil) } label: {
                                Label("开始聆听", systemImage: "mic.fill")
                            }.buttonStyle(CueButtonStyle(.mint)).accessibilityIdentifier("workspace.listen")
                            Menu {
                                ForEach(ConversationExample.bundled) { example in
                                    Button(example.title) {
                                        store.startDemo(example)
                                        page = .live
                                    }
                                }
                            } label: {
                                Label("体验示例", systemImage: "play")
                                    .font(.system(size: 13, weight: .semibold))
                            }
                            .menuStyle(.borderlessButton).fixedSize().tint(.white)
                            .accessibilityIdentifier("workspace.examples")
                        }.padding(.top, 23).disabled(store.voiceEnrolling)
                    }.padding(.horizontal, 28).padding(.vertical, 25)
                }
                .frame(minHeight: 229)
                if !store.statusMessage.isEmpty {
                    StatusBanner(message: store.statusMessage)
                }
                if store.modelReadiness == .needsSetup {
                    HStack(spacing: 12) {
                        Image(systemName: "sparkles").foregroundStyle(CuePalette.teal)
                        Text("可以直接开始聆听，也可以先设置现场回答提示。")
                            .font(.system(size: 13)).foregroundStyle(CuePalette.muted)
                        Spacer()
                        Button("设置回答提示") { sheet = .settings }.buttonStyle(CueButtonStyle(.bordered))
                    }
                    .padding(.horizontal, 4)
                }
            }
            .frame(maxWidth: 1120).padding(28).frame(maxWidth: .infinity)
        }
    }

    private func preparation(for sessionID: UUID?) -> SessionPreparation {
        guard let sessionID else { return store.nextPreparation }
        return store.sessions.first(where: { $0.id == sessionID })?.preparation ?? SessionPreparation()
    }

    private var recentSessions: [Conversation] {
        store.sessions.filter(\.hasContent).sorted { $0.createdAt > $1.createdAt }
    }
    private var filteredSessions: [Conversation] {
        guard !historySearch.isEmpty else { return recentSessions }
        return recentSessions.filter {
            $0.title.localizedCaseInsensitiveContains(historySearch) ||
            $0.turns.contains { $0.text.localizedCaseInsensitiveContains(historySearch) }
        }
    }

    private var history: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                HStack(spacing: 9) {
                    Image(systemName: "magnifyingglass").foregroundStyle(CuePalette.muted)
                    TextField("搜索标题或发言内容", text: $historySearch).textFieldStyle(.plain)
                }.padding(.horizontal, 12).frame(maxWidth: 340).frame(height: 36)
                    .background(CuePalette.panel, in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(CuePalette.subtle))
                Spacer()
                Button { sheet = .listening(nil) } label: { Label("新建会话", systemImage: "plus") }
                    .buttonStyle(CueButtonStyle(.primary)).disabled(!canStartNewSession)
            }
            if filteredSessions.isEmpty {
                DeskPlaceholder(icon: "clock.arrow.circlepath", title: recentSessions.isEmpty ? "暂无会话记录" : "没有匹配的会话",
                                detail: recentSessions.isEmpty ? "结束对话后，可在这里回看双方原话和回答提示。" : "可以换一个关键词搜索。")
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(filteredSessions, id: \.id) { session in
                            HStack(spacing: 8) {
                                Button { open(session) } label: {
                                    HStack(spacing: 14) {
                                        ZStack {
                                            RoundedRectangle(cornerRadius: 11).fill(CuePalette.pale)
                                            Image(systemName: "text.bubble").foregroundStyle(CuePalette.teal)
                                        }.frame(width: 39, height: 39)
                                        VStack(alignment: .leading, spacing: 5) {
                                            Text(session.title).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                                            Text("\(session.turns.count) 段发言 · \(session.cues.count) 条提示")
                                                .font(.system(size: 12)).foregroundStyle(CuePalette.muted)
                                        }
                                        Spacer()
                                        Text(session.createdAt.formatted(.dateTime.month().day().hour().minute().locale(Locale(identifier: "zh_CN"))))
                                            .font(.system(size: 12)).foregroundStyle(CuePalette.muted)
                                        Image(systemName: "chevron.right").font(.system(size: 11)).foregroundStyle(CuePalette.muted)
                                    }.padding(.vertical, 14).padding(.leading, 14).contentShape(Rectangle())
                                }.buttonStyle(PressStyle())
                                    .disabled(capturing && session.id != store.selectedID)
                                    .accessibilityIdentifier("history.record." + session.id.uuidString)
                                deleteButton(for: session, location: "history")
                                    .foregroundStyle(CuePalette.muted).padding(.trailing, 10)
                            }.background(CuePalette.panel, in: RoundedRectangle(cornerRadius: 12))
                                .overlay(RoundedRectangle(cornerRadius: 12).stroke(CuePalette.subtle).allowsHitTesting(false))
                        }
                    }.padding(1)
                }
            }
        }.padding(28).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func deleteButton(for session: Conversation, location: String) -> some View {
        let available = store.canDeleteSession(session.id)
        return Button(role: .destructive) {
            deletionError = nil
            pendingDeletion = session
        } label: {
            Image(systemName: "trash").frame(width: 27, height: 29).contentShape(Rectangle())
        }
        .buttonStyle(PressStyle()).disabled(!available).opacity(available ? 1 : 0.45)
        .help("删除会话记录").accessibilityLabel("删除「" + session.title + "」")
        .accessibilityIdentifier(location + ".delete." + session.id.uuidString)
    }

    private func delete(_ session: Conversation) {
        let deletingSelection = store.selectedID == session.id
        do {
            try store.deleteSession(session.id)
            if deletingSelection { page = .history }
        } catch {
            deletionError = error.localizedDescription
        }
    }

    private func open(_ session: Conversation) {
        guard !capturing || session.id == store.selectedID else { return }
        if store.selectedID != session.id { store.select(session.id) }
        page = .review(session.id)
    }
}

struct MacListeningSourcePicker: View {
    @EnvironmentObject private var store: SessionStore

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Picker("收音方式", selection: $store.mode) {
                Text("线上通话").tag(CaptureMode.call)
                Text("面对面").tag(CaptureMode.room)
            }.pickerStyle(.segmented).labelsHidden()
            Text(store.mode == .call ? "分别聆听系统声音和你的麦克风。" : "用一个麦克风记录双方发言。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

extension Conversation {
    var liveDisplayTitle: String {
        if isExample { return title }
        if let topic = preparation?.topic, !topic.isEmpty { return topic }
        if let opening = turns.first(where: { $0.speaker == .other })?.text {
            return String(opening.prefix(24)) + (opening.count > 24 ? "…" : "")
        }
        if turns.isEmpty { return "新对话" }
        return createdAt.formatted(.dateTime.month().day().hour().minute().locale(Locale(identifier: "zh_CN"))) + " 的对话"
    }
}

struct BrandGlyph: View {
    var body: some View {
        Canvas { ctx, size in
            let s = min(size.width, size.height) / 40
            ctx.scaleBy(x: s, y: s)
            var bubble = Path()
            bubble.move(to: CGPoint(x: 11, y: 3))
            bubble.addLine(to: CGPoint(x: 30, y: 3))
            bubble.addQuadCurve(to: CGPoint(x: 38, y: 11), control: CGPoint(x: 38, y: 3))
            bubble.addLine(to: CGPoint(x: 38, y: 26))
            bubble.addQuadCurve(to: CGPoint(x: 30, y: 34), control: CGPoint(x: 38, y: 34))
            bubble.addLine(to: CGPoint(x: 16, y: 34))
            bubble.addLine(to: CGPoint(x: 7, y: 39))
            bubble.addLine(to: CGPoint(x: 7, y: 33))
            bubble.addQuadCurve(to: CGPoint(x: 3, y: 25), control: CGPoint(x: 3, y: 31))
            bubble.addLine(to: CGPoint(x: 3, y: 11))
            bubble.addQuadCurve(to: CGPoint(x: 11, y: 3), control: CGPoint(x: 3, y: 3))
            ctx.fill(bubble, with: .color(CuePalette.mint))
            for (index, h) in [6, 14, 21, 13, 6].enumerated() {
                let bar = CGRect(x: CGFloat(10 + index * 4), y: 18.5 - CGFloat(h) / 2, width: 2.5, height: CGFloat(h))
                ctx.fill(Path(roundedRect: bar, cornerRadius: 1.25), with: .color(CuePalette.deep))
            }
        }.accessibilityHidden(true)
    }
}

private struct SoundArtwork: View {
    var body: some View {
        Canvas { ctx, size in
            let unit = min(size.width / 246, size.height / 190)
            let center = CGPoint(x: size.width * 0.56, y: size.height * 0.53)
            ctx.translateBy(x: center.x, y: center.y)
            ctx.scaleBy(x: unit, y: unit)
            for r in [54, 70, 88, 110, 137, 164] as [CGFloat] {
                let ring = CGRect(x: -r, y: -r, width: 2*r, height: 2*r)
                ctx.stroke(Path(ellipseIn: ring), with: .color(CuePalette.mint.opacity(0.15)), lineWidth: 0.8)
            }
            for i in -20...20 {
                let x = Double(i) * 6.5
                let a = exp(-pow((Double(i) + 4) / 6.2, 2)) * 50
                let b = exp(-pow((Double(i) - 7) / 3.9, 2)) * 32
                let h = 3 + abs(sin(Double(i) * 0.48 + 0.7)) * (a+b)
                let bar = CGRect(x: x - 1.6, y: -h, width: 3.2, height: 2*h)
                ctx.fill(Path(roundedRect: bar, cornerRadius: 1.6), with: .color(CuePalette.mint.opacity(abs(i) > 15 ? 0.45 : 0.95)))
            }
        }.accessibilityHidden(true)
    }
}

struct PressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.66 : 1)
    }
}

struct CueButtonStyle: ButtonStyle {
    enum Kind { case primary, bordered, mint, onDark }
    var kind: Kind
    init(_ kind: Kind) { self.kind = kind }
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 13, weight: .semibold))
            .padding(.horizontal, 13).frame(minHeight: 34)
            .foregroundStyle(kind == .primary || kind == .onDark ? .white : CuePalette.ink)
            .background(fill, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(stroke))
            .contentShape(RoundedRectangle(cornerRadius: 8))
            .opacity(enabled ? (configuration.isPressed ? 0.72 : 1) : 0.46)
    }
    private var fill: Color {
        switch kind {
        case .primary: return CuePalette.deep
        case .mint: return CuePalette.mint
        case .bordered: return CuePalette.panel
        case .onDark: return .white.opacity(0.07)
        }
    }
    private var stroke: Color {
        switch kind {
        case .bordered: return CuePalette.subtle
        case .onDark: return .white.opacity(0.25)
        default: return .clear
        }
    }
}

struct DeskPlaceholder: View {
    var icon: String
    var title: String
    var detail: String
    var body: some View {
        VStack(spacing: 9) {
            Image(systemName: icon).font(.system(size: 24, weight: .light)).foregroundStyle(CuePalette.teal)
                .padding(.bottom, 4)
            Text(title).font(.system(size: 15, weight: .semibold))
            Text(detail).font(.system(size: 12)).foregroundStyle(CuePalette.muted)
                .multilineTextAlignment(.center).lineSpacing(3)
        }.padding(18).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct StatusBanner: View {
    var message: String
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            Image(systemName: "info.circle").foregroundStyle(CuePalette.teal)
            Text(message).font(.system(size: 12)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }.padding(.horizontal, 12).padding(.vertical, 9)
            .background(CuePalette.pale, in: RoundedRectangle(cornerRadius: 8))
    }
}
