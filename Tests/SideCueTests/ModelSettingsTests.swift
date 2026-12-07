import XCTest
@testable import SideCue

final class ModelSettingsTests: XCTestCase {
    func testExistingLocalUsersReturnToSetupWithoutCloudFallback() throws {
        XCTAssertEqual(ModelSettings().kind, .unconfigured)
        for previous in ["bundled", "apple", "retired-service"] {
            let settings = try decode(["kind": previous, "baseURL": "http://127.0.0.1:11434/v1", "model": "qwen3:8b"])
            XCTAssertEqual(settings.kind, .unconfigured)
            XCTAssertEqual(settings.serviceAddress, "")
            XCTAssertEqual(settings.serviceModel, "")
            XCTAssertEqual(settings.baseURL, "")
            XCTAssertEqual(settings.model, "")
        }
    }

    func testLegacyCustomConfigurationSurvivesProviderChangesAndRestart() throws {
        var settings = try decode(["kind": "compatible", "baseURL": "https://custom.invalid/v1", "model": "original"])
        settings.kind = .kimi
        settings.serviceModel = "kimi-account-preset"
        var restored = try JSONDecoder().decode(ModelSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertEqual(restored.serviceModel, "kimi-account-preset")
        restored.kind = .compatible
        XCTAssertEqual(restored.serviceModel, "original")
        XCTAssertEqual(restored.serviceAddress, "https://custom.invalid/v1")
    }

    func testConfiguredLocalGatewaySurvivesBeingDeselected() throws {
        var settings = ModelSettings()
        settings.kind = .compatible
        settings.baseURL = "http://127.0.0.1:11434/v1"
        settings.serviceModel = "qwen3:8b"
        settings.kind = .openAI
        var restored = try JSONDecoder().decode(ModelSettings.self, from: JSONEncoder().encode(settings))
        restored.kind = .compatible
        XCTAssertEqual(restored.serviceAddress, "http://127.0.0.1:11434/v1")
        XCTAssertEqual(restored.serviceModel, "qwen3:8b")
    }

    func testAllOfficialProvidersUseDistinctFixedAddressesAndIndependentModels() throws {
        var settings = ModelSettings()
        settings.baseURL = "https://custom.invalid/v1"
        let official = ProviderKind.cloudProviders
        XCTAssertEqual(official, [.openAI, .claude, .kimi, .minimax, .deepseek, .glm])
        var endpoints = Set<URL>()
        for provider in official {
            settings.kind = provider
            XCTAssertTrue(provider.requiresKey)
            XCTAssertEqual(provider.keyManagementURL?.scheme, "https")
            let endpoint = try CueProvider.endpoint(for: settings.serviceAddress)
            XCTAssertEqual(endpoint.scheme, "https")
            XCTAssertNotEqual(endpoint.host, "custom.invalid")
            XCTAssertTrue(endpoints.insert(endpoint).inserted)
            XCTAssertEqual(settings.serviceModel, provider.suggestedModels.first)
            if provider != .openAI { settings.serviceModel = provider.rawValue + "-custom" }
        }
        let encoded = try JSONEncoder().encode(settings)
        var restored = try JSONDecoder().decode(ModelSettings.self, from: encoded)
        for provider in official where provider != .openAI {
            restored.kind = provider
            XCTAssertEqual(restored.serviceModel, provider.rawValue + "-custom")
        }
    }

    func testCompatibleProviderKeepsSeparateCredentialsEvenAtTheSameOfficialEndpoint() throws {
        var preset = ModelSettings()
        preset.kind = .openAI
        var custom = ModelSettings()
        custom.kind = .compatible
        custom.baseURL = preset.serviceAddress
        XCTAssertFalse(custom.kind.requiresKey)
        XCTAssertNotEqual(try ModelKeychain.account(for: preset), try ModelKeychain.account(for: custom))

        custom.baseURL = "https://CUSTOM.invalid:443/team/v1/"
        let account = try ModelKeychain.account(for: custom)
        custom.baseURL = "https://custom.invalid/team/v1/chat/completions"
        XCTAssertEqual(account, try ModelKeychain.account(for: custom))
        XCTAssertEqual(account, try CueProvider.endpoint(for: custom.baseURL).absoluteString)
        custom.baseURL = "https://custom.invalid/other/v1"
        XCTAssertNotEqual(account, try ModelKeychain.account(for: custom))
    }

    func testOnlyUnambiguousLegacyAccountsQualifyForMigration() throws {
        var saved = Data(#"{"kind":"openAI","hasLegacyService":false}"#.utf8)
        var settings = try JSONDecoder().decode(ModelSettings.self, from: saved)
        XCTAssertEqual(ModelSettings.legacyCredentialOwners(in: saved, active: settings), ProviderKind.cloudProviders)
        saved = Data(#"{"kind":"openAI","hasLegacyService":true,"baseURL":"https://api.openai.com/v1"}"#.utf8)
        settings = try JSONDecoder().decode(ModelSettings.self, from: saved)
        XCTAssertEqual(ModelSettings.legacyCredentialOwners(in: saved, active: settings), [.openAI])
        settings.kind = .unconfigured
        XCTAssertTrue(ModelSettings.legacyCredentialOwners(in: saved, active: settings).isEmpty)
    }

    func testLanguageChoicesKeepCantoneseSeparateFromMandarin() {
        let locales = Set(["zh_CN", "zh_Hans_CN", "zh_HK", "yue_HK", "en_US", "ja_JP"].map(Locale.init(identifier:)))
        let identifiers = TranscriptionLanguages.choices(for: locales)
        XCTAssertEqual(Array(identifiers.prefix(2)), ["zh-CN", "en-US"])
        XCTAssertEqual(identifiers.filter { $0 == "zh-CN" }.count, 1)
        XCTAssertTrue(identifiers.contains("ja-JP"))
        for id in ["zh-HK", "yue-HK"] {
            XCTAssertTrue(identifiers.contains(id))
            XCTAssertFalse(TranscriptionLanguages.usesBundledMandarin(Locale(identifier: id)))
        }
    }

    private func decode(_ values: [String: String]) throws -> ModelSettings {
        try JSONDecoder().decode(ModelSettings.self, from: JSONEncoder().encode(values))
    }
}
