import SwiftUI

struct MobileCorrectionSheet: View {
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool
    @State private var text: String
    let turn: SpokenTurn
    let submit: (String) -> Void

    init(turn: SpokenTurn, submit: @escaping (String) -> Void) {
        _text = State(initialValue: turn.text)
        self.turn = turn
        self.submit = submit
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("发言原文").font(.subheadline.bold())
                    TextField("输入实际说出的内容", text: $text, axis: .vertical)
                        .lineLimit(4...10)
                        .focused($focused).textFieldStyle(.plain)
                        .padding(13).frame(maxWidth: .infinity, alignment: .leading)
                        .background(MobileInk.card, in: RoundedRectangle(cornerRadius: 13))
                        .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(MobileInk.rule))
                        .accessibilityLabel("发言原文").accessibilityIdentifier("entry.text")
                    Button {
                        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !value.isEmpty else { return }
                        submit(value)
                        dismiss()
                    } label: { Text("保存更正") }
                    .buttonStyle(MobilePrimary()).disabled(!canSubmit)
                    .opacity(canSubmit ? 1 : 0.48).accessibilityIdentifier("entry.save")
                }.padding(20).foregroundStyle(MobileInk.ink)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(MobileInk.paper).navigationTitle("更正原文")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
        }
        .presentationDetents([.large]).presentationDragIndicator(.visible)
        .onAppear { focused = true }
    }

    private var canSubmit: Bool {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return !value.isEmpty && value != turn.text
    }
}

struct MobileHistoryRow: View {
    @EnvironmentObject private var store: SessionStore
    @State private var confirmingDeletion = false
    @State private var failure: String?
    let session: Conversation
    let location: String
    let select: (UUID) -> Void
    var selectedRecordDeleted: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 2) {
                Button { select(session.id) } label: { record }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier(location + ".record." + session.id.uuidString)
                if store.canDeleteSession(session.id) {
                    Button(role: .destructive) { confirmingDeletion = true } label: {
                        Image(systemName: "trash").font(.subheadline)
                            .frame(width: 44, height: 44).contentShape(Rectangle())
                    }.buttonStyle(.borderless)
                        .accessibilityLabel("删除会话：" + session.title)
                        .accessibilityIdentifier(location + ".delete." + session.id.uuidString)
                }
            }
            if let failure {
                Text(failure).font(.footnote).foregroundStyle(.red)
                    .accessibilityIdentifier("record.delete.error")
            }
        }
        .alert("删除这次会话？", isPresented: $confirmingDeletion) {
            Button("取消", role: .cancel) {}.accessibilityIdentifier("record.delete.cancel")
            Button("删除会话", role: .destructive) {
                let deletingSelection = store.selectedID == session.id
                do {
                    try store.deleteSession(session.id)
                    if deletingSelection { selectedRecordDeleted() }
                } catch { failure = error.localizedDescription }
            }.accessibilityIdentifier("record.delete.confirm")
        } message: {
            Text("将删除「" + session.title + "」的会话记录。此操作无法撤销。")
        }
    }

    private var record: some View {
        HStack(spacing: 11) {
            ZStack {
                RoundedRectangle(cornerRadius: 11).fill(MobileInk.cool)
                Image(systemName: session.isExample ? "play.rectangle" : "bubble.left.and.bubble.right")
                    .font(.subheadline.weight(.semibold)).foregroundStyle(MobileInk.evergreen)
            }.frame(width: 39, height: 39)
            VStack(alignment: .leading, spacing: 5) {
                Text(session.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                Text("\(session.createdAt.formatted(date: .abbreviated, time: .shortened)) · \(session.turns.count) 段发言")
                    .font(.caption).foregroundStyle(MobileInk.muted)
            }
            Spacer(minLength: 3)
            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(MobileInk.muted)
        }.foregroundStyle(MobileInk.ink).frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 6).contentShape(Rectangle())
    }
}

struct MobileHistory: View {
    @EnvironmentObject private var store: SessionStore
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    let select: (UUID) -> Void
    let selectedRecordDeleted: () -> Void

    private var matches: [Conversation] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return store.sessions.filter {
            $0.hasContent && (needle.isEmpty || $0.title.localizedCaseInsensitiveContains(needle) ||
                                  $0.turns.contains { $0.text.localizedCaseInsensitiveContains(needle) })
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 5) {
                    if matches.isEmpty {
                        ContentUnavailableView(query.isEmpty ? "还没有会话记录" : "未找到匹配会话",
                                               systemImage: "text.bubble")
                            .frame(maxWidth: .infinity).padding(.top, 60)
                    } else {
                        ForEach(matches) { session in
                            MobileHistoryRow(session: session, location: "history", select: select,
                                             selectedRecordDeleted: selectedRecordDeleted)
                            Divider()
                        }
                    }
                }.padding(.horizontal, 20)
            }.background(MobileInk.paper)
                .searchable(text: $query, prompt: "搜索标题或发言")
                .navigationTitle("会话记录").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
                }
        }.presentationDragIndicator(.visible)
    }
}

struct MobileSettings: View {
    @EnvironmentObject private var store: SessionStore
    @Environment(\.dismiss) private var dismiss
    @State private var settings: ModelSettings
    @State private var locale: String
    @State private var keyDraft = ModelKeyDraft()
    @State private var verifiedAt: Date?
    @State private var probe: Task<Void, Never>?
    @State private var error = ""
    let enroll: () -> Void

    init(settings: ModelSettings, locale: String, enroll: @escaping () -> Void) {
        _settings = State(initialValue: settings)
        _locale = State(initialValue: locale)
        self.enroll = enroll
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("连接自己的模型") {
                    ModelServicePicker(kind: $settings.kind, keyDraft: $keyDraft)
                    if settings.kind.usesService {
                        RemoteModelFields(settings: $settings, keyDraft: $keyDraft, verifiedAt: $verifiedAt, probe: $probe,
                                          saveVerified: save)
                            .id(settings.kind)
                    } else {
                        Text("本机转写可直接使用。要生成回答，请选择服务商并填写 API 密钥，也可以连接自己的兼容服务。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }.listRowBackground(MobileInk.card).disabled(store.voiceEnrolling)
                Section("面对面收音") {
                    TranscriptionLanguagePicker(selection: $locale)
                    if store.voiceAvailable {
                        if store.voiceEnrolling {
                            Label { Text("请连续说话约 5 秒…") } icon: { ProgressView() }
                        } else if store.voiceEnrolled {
                            Toggle("自动区分我和其他人", isOn: Binding(
                                get: { store.voiceAutomaticEnabled },
                                set: { store.setVoiceAutomaticEnabled($0) }
                            )).accessibilityIdentifier("settings.automaticVoice")
                            Text("音色相近或几个人同时说话时可能标错，可以在发言旁的「…」里更正。")
                                .font(.footnote).foregroundStyle(.secondary)
                            Button("清除我的声纹", role: .destructive) { store.forgetVoice() }
                        } else {
                            Button(action: enroll) {
                                Label("录入我的声音", systemImage: "waveform")
                            }.accessibilityIdentifier("settings.enroll")
                            Text("单独说约 5 秒，以后会自动标出你的发言。其他人无需录入。")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    } else { Text("当前使用手动切换发言人。").font(.footnote).foregroundStyle(.secondary) }
                }.listRowBackground(MobileInk.card)
                    .disabled(store.isListening || store.isStarting || store.isFinishing)
                Section {
                    NavigationLink("隐私政策") { MobilePrivacyPolicy() }
                        .accessibilityIdentifier("settings.privacy")
                }.listRowBackground(MobileInk.card)
                if !error.isEmpty || !store.statusMessage.isEmpty {
                    Section { MobileNotice(message: error.isEmpty ? store.statusMessage : error) }
                        .listRowBackground(Color.clear).listRowInsets(EdgeInsets())
                }
            }
            .onChange(of: settings.kind) { _, _ in
                probe?.cancel()
                probe = nil
                error = ""
                verifiedAt = nil
            }
            .scrollContentBackground(.hidden).background(MobileInk.paper)
            .navigationTitle("设置").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") {
                        probe?.cancel()
                        dismiss()
                    }.disabled(store.voiceEnrolling)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        do {
                            try save(verifiedAt)
                        } catch { self.error = error.localizedDescription }
                    }.disabled(store.voiceEnrolling || probe != nil).accessibilityIdentifier("settings.save")
                }
            }
        }.presentationDragIndicator(.visible)
            .interactiveDismissDisabled(store.voiceEnrolling || probe != nil)
            .onDisappear { probe?.cancel() }
    }

    private func save(_ date: Date?) throws {
        try store.saveSettings(settings, key: settings.kind.usesService ? keyDraft.update : nil,
                               locale: locale, verifiedAt: date)
        dismiss()
    }
}
