import SwiftUI

struct ModelServicePicker: View {
    @Binding var kind: ProviderKind
    @Binding var keyDraft: ModelKeyDraft

    var body: some View {
        Picker("模型服务", selection: Binding(get: { kind }, set: { provider in
            if kind != provider { keyDraft = ModelKeyDraft() }
            kind = provider
        })) {
            Text("未配置").tag(ProviderKind.unconfigured)
            ForEach(ProviderKind.cloudProviders, id: \.self) { provider in
                Text(provider.displayName).tag(provider)
            }
            Text(ProviderKind.compatible.displayName).tag(ProviderKind.compatible)
        }
        .pickerStyle(.menu)
        .accessibilityIdentifier("settings.model")
    }
}

struct RemoteModelFields: View {
    @EnvironmentObject private var store: SessionStore
    @Binding var settings: ModelSettings
    @Binding var keyDraft: ModelKeyDraft
    @Binding var verifiedAt: Date?
    @Binding var probe: Task<Void, Never>?
    let saveVerified: (Date) throws -> Void
    @State private var hasSavedKey = false
    @State private var result = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if settings.kind == .openAI {
                Picker("GPT 型号", selection: $settings.openAIModel) {
                    ForEach(OpenAIModel.allCases, id: \.self) { model in
                        Text(verbatim: model.displayName).tag(model)
                    }
                }
                .pickerStyle(.menu)
                .accessibilityIdentifier("settings.openAIModel")
                Picker("推理强度", selection: $settings.openAIEffort) {
                    ForEach(OpenAIReasoningEffort.allCases, id: \.self) { effort in
                        Text(effort.displayName).tag(effort)
                    }
                }
                .pickerStyle(.menu)
                .accessibilityIdentifier("settings.openAIEffort")
                Text("快速适合现场接话。深思适合复杂问题，通常等待更久。")
                    .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else if settings.kind == .compatible {
                Text("OpenAI 兼容服务").font(.subheadline.weight(.semibold))
                Text("填写服务商提供的 Base URL 和模型 ID。接口需支持流式 Chat Completions。")
                    .font(.footnote).foregroundStyle(.secondary)
                TextField("Base URL", text: Binding(get: { settings.baseURL }, set: { address in
                    if settings.baseURL != address { keyDraft = ModelKeyDraft() }
                    settings.baseURL = address
                }), prompt: Text(verbatim: "https://example.com/v1"))
                    #if os(iOS)
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    #endif
                    .accessibilityIdentifier("settings.url")
                TextField("模型 ID", text: $settings.model)
                    #if os(iOS)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    #endif
                    .accessibilityIdentifier("settings.customModel")
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("模型 ID").font(.subheadline)
                        Spacer()
                        Menu("选择型号") {
                            ForEach(settings.kind.suggestedModels, id: \.self) { model in
                                Button(model) { settings.serviceModel = model }
                            }
                        }
                        .fixedSize()
                        .accessibilityIdentifier("settings.cloudModelMenu")
                    }
                    TextField("输入模型 ID", text: $settings.serviceModel)
                        #if os(iOS)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        #endif
                        .accessibilityIdentifier("settings.cloudModel")
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(keyLabel)
                    .font(.subheadline)
                SecureField("API 密钥", text: $keyDraft.text, prompt: Text(verbatim: keyPlaceholder))
                #if os(iOS)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                #endif
                    .disabled(keyDraft.removeSaved).accessibilityIdentifier("settings.key")
            }
            if let keysPage = settings.kind.keyManagementURL {
                Link(settings.kind == .claude ? "获取 Claude 工作区 API 密钥" : "获取服务商 API 密钥", destination: keysPage)
                    .buttonStyle(.borderless).font(.footnote)
            }
            if hasSavedKey { Toggle("移除此地址的已存密钥", isOn: $keyDraft.removeSaved) }
            #if os(iOS)
            Toggle("允许发送会话文本", isOn: $settings.allowsConversationSharing)
                .disabled((try? CueProvider.endpoint(for: settings.serviceAddress)) == nil)
                .accessibilityIdentifier("settings.conversationSharing")
            Text("开启并保存后，生成回答或复盘时，言伴会把相关发言、背景、文件名和摘录发给" + settings.sharingRecipient + "。自动提示也会触发发送。请先取得参与者同意。关闭并保存即可撤回授权。")
                .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Text("密钥保存在本机钥匙串。测试连接只发送固定问候、模型标识和认证信息。服务商按你的账户计费。")
                .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            #else
            Text("密钥保存在本机钥匙串。生成提示时，言伴会把相关发言、背景提示词和文件摘录直接发给所选服务，费用由服务商按你的账户计收。")
                .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            #endif
            HStack {
                Button("测试并保存") { test(andSave: true) }
                    .buttonStyle(.borderedProminent).accessibilityIdentifier("settings.testAndSave")
                Button("仅测试连接") { test(andSave: false) }
                    .buttonStyle(.bordered).accessibilityIdentifier("settings.testConnection")
                if probe != nil { ProgressView().controlSize(.small) }
            }.disabled(probe != nil)
            Text(result.isEmpty ? "测试会向当前型号发送一句问候。" : result)
                .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("settings.testResult")
        }
        .textFieldStyle(.roundedBorder)
        .onChange(of: settings.serviceAddress, initial: true) { _, _ in
            hasSavedKey = ModelKeychain.hasSavedKey(for: settings)
        }
        .onChange(of: settings) { _, _ in reset() }
        .onChange(of: keyDraft) { _, _ in reset() }
    }

    private var keyLabel: String {
        if hasSavedKey && !keyDraft.removeSaved { return "API 密钥（已保存）" }
        return settings.kind.requiresKey ? "API 密钥" : "API 密钥（可选）"
    }

    private var keyPlaceholder: String {
        if hasSavedKey && !keyDraft.removeSaved { return "********" }
        return settings.kind.requiresKey ? "输入 API 密钥" : "服务无需认证时留空"
    }

    private func test(andSave: Bool) {
        let effectiveKey = keyDraft.update
        let configuration = settings
        result = ""
        probe = Task { @MainActor in
            do {
                let reply = try await CueProvider.testConnection(settings: configuration, key: effectiveKey)
                guard !Task.isCancelled, configuration == settings, effectiveKey == keyDraft.update else { return }
                let date = Date()
                verifiedAt = date
                store.recordSavedModelTest(configuration, keyChanged: effectiveKey != nil, passedAt: date)
                if andSave {
                    do { try saveVerified(date) }
                    catch { result = "连接成功，保存失败。" + error.localizedDescription }
                } else {
                    result = "连接成功，模型回复「" + reply + "」"
                }
            } catch {
                guard !Task.isCancelled, configuration == settings, effectiveKey == keyDraft.update else { return }
                verifiedAt = nil
                store.recordSavedModelTest(configuration, keyChanged: effectiveKey != nil, passedAt: nil)
                result = error.localizedDescription
            }
            probe = nil
        }
    }

    private func reset() {
        probe?.cancel()
        probe = nil
        result = ""
        verifiedAt = nil
    }
}

private extension OpenAIModel {
    var displayName: String {
        switch self {
        case .sol61: "GPT-6.1 Sol"
        case .sol62: "GPT-6.2 Sol"
        case .astra62: "GPT-6.2 Astra"
        }
    }
}

private extension OpenAIReasoningEffort {
    var displayName: String {
        switch self {
        case .low: "快速"
        case .medium: "均衡"
        case .high: "深思"
        }
    }
}
