import Foundation

enum ProviderKind: String, CaseIterable, Codable {
    case unconfigured, openAI, claude, kimi, minimax, deepseek, glm, compatible

    static let cloudProviders: [Self] = [.openAI, .claude, .kimi, .minimax, .deepseek, .glm]

    var usesService: Bool { self != .unconfigured }
    var requiresKey: Bool { Self.cloudProviders.contains(self) }

    var displayName: String {
        switch self {
        case .unconfigured: "未配置"
        case .openAI: "ChatGPT（OpenAI）"
        case .claude: "Claude"
        case .kimi: "Kimi"
        case .minimax: "MiniMax"
        case .deepseek: "DeepSeek"
        case .glm: "GLM（智谱）"
        case .compatible: "自定义模型服务"
        }
    }

    var suggestedModels: [String] {
        switch self {
        case .openAI: OpenAIModel.allCases.map(\.rawValue)
        case .claude: ["claude-haiku-5-5", "claude-sonnet-5-5", "claude-opus-5-5"]
        case .kimi: ["kimi-k3.1-pro", "kimi-k3.1-pro-highspeed", "kimi-k3"]
        case .minimax: ["MiniMax-M3.1-Flash", "MiniMax-M3"]
        case .deepseek: ["deepseek-flash", "deepseek-v4-pro"]
        case .glm: ["glm-5.3-flash", "glm-5.3-flashx", "glm-5.4"]
        case .unconfigured, .compatible: []
        }
    }

    var officialAddress: String {
        switch self {
        case .openAI: ModelSettings.openAIBaseURL
        case .claude: "https://api.anthropic.com/v1/messages"
        case .kimi: "https://api.moonshot.cn/v1"
        case .minimax: "https://api.minimax.cn/v1"
        case .deepseek: "https://api.deepseek.com/chat/completions"
        case .glm: "https://open.bigmodel.cn/api/paas/v4"
        case .unconfigured, .compatible: ""
        }
    }

    var keyManagementURL: URL? {
        let address: String
        switch self {
        case .openAI: address = "https://platform.openai.com/api-keys"
        case .claude: address = "https://platform.claude.com/settings/keys"
        case .kimi: address = "https://platform.kimi.com/console/api-keys"
        case .minimax: address = "https://platform.minimax.cn/user-center/basic-information/interface-key"
        case .deepseek: address = "https://platform.deepseek.com/api_keys"
        case .glm: address = "https://bigmodel.cn/usercenter/proj-mgmt/apikeys"
        case .unconfigured, .compatible: return nil
        }
        return URL(string: address)
    }
}

enum OpenAIModel: String, CaseIterable, Codable {
    case sol61 = "gpt-6.1-sol"
    case sol62 = "gpt-6.2-sol"
    case astra62 = "gpt-6.2-astra"
}

enum OpenAIReasoningEffort: String, CaseIterable, Codable {
    case low, medium, high

    func completionTokenLimit(testing: Bool) -> Int {
        // The API counts reasoning tokens and the spoken suggestion against the same limit.
        switch self {
        case .low: return testing ? 512 : 1024
        case .medium: return testing ? 2048 : 4096
        case .high: return testing ? 4096 : 8192
        }
    }
}

struct ModelSettings: Codable, Equatable {
    static let openAIBaseURL = "https://api.openai.com/v1"
    var kind: ProviderKind = .unconfigured
    var openAIModel: OpenAIModel = .sol61
    var openAIEffort: OpenAIReasoningEffort = .low
    var baseURL = ""
    var model = ""
    var verifiedAt: Date?
    private var providerModels: [String: String] = [:]
    #if os(iOS)
    private var approvedSharingDestination: String?
    var allowsConversationSharing: Bool {
        get {
            guard let destination = try? ModelKeychain.account(for: self) else { return false }
            return approvedSharingDestination == destination
        }
        set {
            approvedSharingDestination = newValue ? try? ModelKeychain.account(for: self) : nil
        }
    }

    var sharingRecipient: String {
        let host = (try? CueProvider.endpoint(for: serviceAddress))?.host
        return host.map { kind.displayName + "（" + $0 + "）" } ?? kind.displayName
    }
    #endif

    var serviceAddress: String { kind == .compatible ? baseURL : kind.officialAddress }

    var serviceModel: String {
        get {
            switch kind {
            case .unconfigured: return ""
            case .openAI: return openAIModel.rawValue
            case .compatible: return model.trimmingCharacters(in: .whitespacesAndNewlines)
            default: return providerModels[kind.rawValue] ?? kind.suggestedModels.first ?? ""
            }
        }
        set {
            switch kind {
            case .unconfigured: break
            case .openAI: if let choice = OpenAIModel(rawValue: newValue) { openAIModel = choice }
            case .compatible: model = newValue
            default: providerModels[kind.rawValue] = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
    }

    init() {}

    private enum LegacyKeys: String, CodingKey { case hasLegacyService }

    static func legacyCredentialOwners(in savedData: Data?, active: ModelSettings) -> [ProviderKind] {
        struct LegacyHistory: Decodable { let hasLegacyService: Bool? }
        if let savedData, active.kind != .compatible, active.baseURL.isEmpty,
           (try? JSONDecoder().decode(LegacyHistory.self, from: savedData))?.hasLegacyService == false {
            // This build only exposed official presets to this installation.
            return ProviderKind.cloudProviders
        }
        return active.kind.usesService ? [active.kind] : []
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let identifier = try values.decodeIfPresent(String.self, forKey: .kind)
        let savedKind = identifier.flatMap(ProviderKind.init(rawValue:))
        kind = savedKind ?? .unconfigured
        baseURL = try values.decodeIfPresent(String.self, forKey: .baseURL) ?? ""
        model = try values.decodeIfPresent(String.self, forKey: .model) ?? ""
        verifiedAt = try values.decodeIfPresent(Date.self, forKey: .verifiedAt)
        #if os(iOS)
        approvedSharingDestination = try values.decodeIfPresent(String.self, forKey: .approvedSharingDestination)
        #endif
        let legacy = try decoder.container(keyedBy: LegacyKeys.self)
        let hadCustomService = try legacy.decodeIfPresent(Bool.self, forKey: .hasLegacyService)
        if kind != .compatible, hadCustomService == false || (hadCustomService == nil && savedKind == nil),
           baseURL == "http://127.0.0.1:11434/v1", model == "qwen3:8b" {
            // Older versions saved these placeholders even when no custom service was set.
            baseURL = ""
            model = ""
        }
        providerModels = try values.decodeIfPresent([String: String].self, forKey: .providerModels) ?? [:]
        if let id = try values.decodeIfPresent(String.self, forKey: .openAIModel), let saved = OpenAIModel(rawValue: id) {
            openAIModel = saved
        }
        if let effort = try values.decodeIfPresent(String.self, forKey: .openAIEffort), let saved = OpenAIReasoningEffort(rawValue: effort) {
            openAIEffort = saved
        }
    }
}


enum ModelReadiness: Equatable {
    case needsSetup, configured, verified(Date)

    init(settings: ModelSettings, hasKey: Bool) {
        guard settings.kind.usesService, !settings.serviceModel.isEmpty,
              (try? CueProvider.endpoint(for: settings.serviceAddress)) != nil,
              !settings.kind.requiresKey || hasKey else {
            self = .needsSetup
            return
        }
        self = settings.verifiedAt.map(Self.verified) ?? .configured
    }

    func label(model: String) -> String {
        switch self {
        case .needsSetup: "设置回答提示"
        case .configured: model + " · 待测试"
        case .verified: model + " · 测试通过"
        }
    }

    var guidance: String {
        switch self {
        case .needsSetup:
            "可以直接聆听并在本机转写。连接回答模型后，还能获得面试提示。"
        case .configured:
            "模型设置已保存。开始聆听前可以先测试，确认当前型号能返回回答。"
        case .verified(let date):
            "上次测试通过于" + date.formatted(.dateTime.month().day().hour().minute().locale(Locale(identifier: "zh_CN"))) + "。"
        }
    }
}

struct ModelKeyDraft: Equatable {
    var text = ""
    var removeSaved = false

    var update: String? {
        if removeSaved { return "" }
        let key = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return key.isEmpty ? nil : key
    }
}
