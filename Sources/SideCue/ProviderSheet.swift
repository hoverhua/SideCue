import SwiftUI

struct ProviderSheet: View {
    @EnvironmentObject private var store: SessionStore
    @Environment(\.dismiss) private var dismiss
    @State private var settings: ModelSettings
    @State private var locale: String
    @State private var keyDraft = ModelKeyDraft()
    @State private var verifiedAt: Date?
    @State private var probe: Task<Void, Never>?
    @State private var error = ""
    @State private var showsVoiceControls = false

    init(settings: ModelSettings, locale: String) {
        _settings = State(initialValue: settings)
        _locale = State(initialValue: locale)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 13) {
                Image(systemName: "slider.horizontal.3").font(.system(size: 20)).foregroundStyle(CuePalette.teal)
                Text("设置").font(.system(size: 23, weight: .semibold))
                Spacer()
                Button(action: close) {
                    Image(systemName: "xmark").frame(width: 25, height: 25)
                }.buttonStyle(PressStyle()).help("关闭").accessibilityLabel("关闭设置").disabled(store.voiceEnrolling)
            }.padding(22)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("连接自己的模型").font(.headline)
                    ModelServicePicker(kind: $settings.kind, keyDraft: $keyDraft)
                    if settings.kind.usesService {
                        RemoteModelFields(settings: $settings, keyDraft: $keyDraft, verifiedAt: $verifiedAt, probe: $probe,
                                          saveVerified: save)
                            .id(settings.kind)
                    } else {
                        Text("本机转写可直接使用。要生成回答，请选择服务商并填写 API 密钥，也可以连接自己的兼容服务。")
                            .font(.callout).foregroundStyle(CuePalette.muted)
                    }
                    Divider()
                    field("转写语言") {
                        TranscriptionLanguagePicker(selection: $locale).labelsHidden().fixedSize()
                            .disabled(store.isListening || store.isStarting || store.isFinishing)
                    }
                    if store.voiceAvailable {
                        DisclosureGroup("面对面发言人识别", isExpanded: $showsVoiceControls) {
                            RoomVoiceControls(showsManualPicker: false).padding(.top, 8)
                        }
                    }
                    if !error.isEmpty { StatusBanner(message: error) }
                }.padding(22).frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            HStack {
                Spacer()
                Button("取消", action: close).buttonStyle(CueButtonStyle(.bordered)).disabled(store.voiceEnrolling)
                Button("保存") {
                    do { try save(verifiedAt) }
                    catch { self.error = error.localizedDescription }
                }.buttonStyle(CueButtonStyle(.primary)).keyboardShortcut(.defaultAction)
                    .disabled(probe != nil || store.voiceEnrolling)
            }.padding(.horizontal, 22).padding(.vertical, 13)
        }
        .onChange(of: settings.kind) { _, _ in
            probe?.cancel()
            probe = nil
            error = ""
            verifiedAt = nil
        }
        .onDisappear { probe?.cancel() }
        .interactiveDismissDisabled(store.voiceEnrolling)
        .frame(width: 455, height: settings.kind.usesService ? 610 : 450)
        .foregroundStyle(CuePalette.ink).background(CuePalette.paper).tint(CuePalette.teal)
    }

    private func field<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title).font(.system(size: 13, weight: .semibold))
            content()
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func save(_ date: Date?) throws {
        try store.saveSettings(settings, key: settings.kind.usesService ? keyDraft.update : nil,
                               locale: locale, verifiedAt: date)
        dismiss()
    }

    private func close() {
        probe?.cancel()
        dismiss()
    }
}
