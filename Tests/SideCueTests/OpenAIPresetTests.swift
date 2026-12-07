import XCTest
@testable import SideCue

final class OpenAIPresetTests: XCTestCase {
    func testOfficialModelKeepsExistingCustomConfiguration() throws {
        var settings = try JSONDecoder().decode(ModelSettings.self, from: Data(
            #"{"kind":"compatible","baseURL":"https://custom.example/v1","model":"custom-model"}"#.utf8
        ))
        settings.kind = .openAI
        XCTAssertEqual(settings.serviceAddress, "https://api.openai.com/v1")
        XCTAssertEqual(settings.serviceModel, "gpt-6.1-sol")
        XCTAssertEqual(settings.openAIEffort, .low)
        settings.openAIModel = .sol62
        settings.openAIEffort = .medium
        settings.kind = .compatible
        XCTAssertEqual(settings.serviceAddress, "https://custom.example/v1")
        XCTAssertEqual(settings.serviceModel, "custom-model")
        var restored = try JSONDecoder().decode(ModelSettings.self, from: JSONEncoder().encode(settings))
        restored.kind = .openAI
        XCTAssertEqual(restored.serviceModel, "gpt-6.2-sol")
        XCTAssertEqual(restored.openAIEffort, .medium)
    }

    @MainActor
    func testOpenAIProbeUsesOfficialEndpointAndStreamsBothDeltas() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ProbeReply.self]
        var settings = ModelSettings()
        settings.kind = .openAI
        settings.baseURL = "https://custom.example/v1"
        let reply = try await CueProvider.testConnection(settings: settings, key: "fixture", configuration: configuration)
        XCTAssertEqual(reply, "收到")
    }

    @MainActor
    func testProbeSendsSelectedModelAndReasoningEffort() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [DeepProbeReply.self]
        var settings = ModelSettings()
        settings.kind = .openAI
        settings.openAIModel = .astra62
        settings.openAIEffort = .high
        let reply = try await CueProvider.testConnection(settings: settings, key: "fixture", configuration: configuration)
        XCTAssertEqual(reply, "收到")
    }

    @MainActor
    func testMissingOpenAIKeyIsActionableBeforeSending() async {
        var settings = ModelSettings()
        settings.kind = .openAI
        do {
            _ = try await CueProvider.testConnection(settings: settings, key: "")
            XCTFail("A blank OpenAI key should surface a settings error.")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("OpenAI API 密钥"))
        }
    }
    @MainActor
    func testOtherCloudProtocolsUseSelectedEndpointAndOnlyVisibleText() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CloudFixture.self]
        for kind: ProviderKind in [.claude, .kimi, .minimax, .deepseek, .glm] {
            var settings = ModelSettings()
            settings.kind = kind
            let text = try await CueProvider.testConnection(settings: settings, key: "fixture", configuration: configuration)
            XCTAssertEqual(text, "收到", "Unexpected text from \(kind)")
        }
    }

    @MainActor
    func testCompatibleGatewaySupportsBothBearerAndKeylessStreaming() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CloudFixture.self]
        var settings = ModelSettings()
        settings.kind = .compatible
        settings.serviceModel = "my-deployment"
        for (service, key) in [("keyless.invalid", ""), ("byok.invalid", "fixture")] {
            settings.baseURL = "https://" + service + "/tenant/v1"
            let text = try await CueProvider.testConnection(settings: settings, key: key, configuration: configuration)
            XCTAssertEqual(text, "收到")
        }
    }

    @MainActor
    func testClaudeStreamRejectsErrorOrMissingMessageStop() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CloudFixture.self]
        var settings = ModelSettings()
        settings.kind = .claude
        for (key, reason) in [("error-fixture", "生成过程中"), ("unfinished-fixture", "提前结束")] {
            do {
                _ = try await CueProvider.testConnection(settings: settings, key: key, configuration: configuration)
                XCTFail("The stream should fail with \(reason)")
            } catch {
                XCTAssertTrue(error.localizedDescription.contains(reason))
            }
        }
    }

    @MainActor
    func testUnconfiguredAndMissingCredentialsDoNotStartRequest() async throws {
        var settings = ModelSettings()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CloudFixture.self]
        for kind: ProviderKind in [.unconfigured, .claude, .kimi, .minimax, .deepseek, .glm] {
            settings.kind = kind
            do {
                _ = try await CueProvider.testConnection(settings: settings, key: "", configuration: configuration)
                XCTFail("Missing configuration should fail")
            } catch {
                XCTAssertTrue(error.localizedDescription.contains("设置"))
            }
        }
        let cancelled = Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            return try await CueProvider.testConnection(settings: settings, key: "fixture", configuration: configuration)
        }
        do {
            _ = try await cancelled.value
            XCTFail("Cancelled request should not start")
        } catch is CancellationError {}
    }

}

private class ProbeReply: URLProtocol {
    class var expectedModel: String { "gpt-6.1-sol" }
    class var expectedEffort: String { "low" }
    class var expectedBudget: Int { 512 }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        XCTAssertEqual(request.url?.absoluteString, "https://api.openai.com/v1/chat/completions")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture")
        do {
            let json = try requestBody(request)
            XCTAssertEqual(json["model"] as? String, Self.expectedModel)
            XCTAssertEqual(json["stream"] as? Bool, true)
            XCTAssertEqual(json["store"] as? Bool, false)
            XCTAssertEqual(json["max_completion_tokens"] as? Int, Self.expectedBudget)
            XCTAssertEqual(json["reasoning_effort"] as? String, Self.expectedEffort)
            let messages = try XCTUnwrap(json["messages"] as? [[String: String]])
            XCTAssertEqual(messages.map { $0["role"] }, ["developer", "user"])
            XCTAssertTrue(messages[1]["content"]?.contains("连接测试") == true)
            let response = try XCTUnwrap(HTTPURLResponse(url: try XCTUnwrap(request.url), statusCode: 200,
                                                        httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "text/event-stream"]))
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            for word in ["收", "到"] {
                let line = "data: {\"choices\":[{\"delta\":{\"content\":\"\(word)\"}}]}\n\n"
                client?.urlProtocol(self, didLoad: Data(line.utf8))
            }
            client?.urlProtocol(self, didLoad: Data("data: [DONE]\n\n".utf8))
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

private final class DeepProbeReply: ProbeReply {
    override class var expectedModel: String { "gpt-6.2-astra" }
    override class var expectedEffort: String { "high" }
    override class var expectedBudget: Int { 4096 }
}

private func requestBody(_ request: URLRequest) throws -> [String: Any] {
    let data: Data
    if let body = request.httpBody { data = body }
    else {
        let stream = try XCTUnwrap(request.httpBodyStream)
        stream.open()
        defer { stream.close() }
        var buffer = [UInt8](repeating: 0, count: 1024)
        var result = Data()
        while true {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count < 0 { throw URLError(.cannotDecodeContentData) }
            if count == 0 { break }
            result.append(contentsOf: buffer.prefix(count))
        }
        data = result
    }
    return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
}

private final class CloudFixture: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        do {
            let url = try XCTUnwrap(request.url)
            let body = try requestBody(request)
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(body["stream"] as? Bool, true)
            XCTAssertFalse((body["model"] as? String ?? "").isEmpty)
            let messages = try XCTUnwrap(body["messages"] as? [[String: String]])
            let frames: [String]
            if url.host == "api.anthropic.com" {
                XCTAssertEqual(url.path, "/v1/messages")
                XCTAssertEqual(request.value(forHTTPHeaderField: "anthropic-version"), "2026-10-21")
                XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
                XCTAssertNotNil(body["system"] as? String)
                XCTAssertGreaterThan(try XCTUnwrap(body["max_tokens"] as? Int), 0)
                XCTAssertEqual(messages.map { $0["role"] }, ["user"])
                switch request.value(forHTTPHeaderField: "x-api-key") {
                case "error-fixture":
                    frames = [#"{"type":"error","error":{"type":"overloaded_error"}}"#]
                case "unfinished-fixture":
                    frames = [#"{"type":"content_block_delta","delta":{"type":"text_delta","text":"未完"}}"#]
                default:
                    XCTAssertEqual(request.value(forHTTPHeaderField: "x-api-key"), "fixture")
                    frames = [
                        #"{"type":"message_start"}"#,
                        #"{"type":"content_block_delta","delta":{"type":"thinking_delta","thinking":"PRIVATE"}}"#,
                        #"{"type":"content_block_start","content_block":{"type":"text","text":"收"}}"#,
                        #"{"type":"content_block_delta","delta":{"type":"text_delta","text":"到"}}"#,
                        #"{"type":"message_stop"}"#
                    ]
                }
            } else {
                XCTAssertTrue(url.path.hasSuffix("/chat/completions"))
                let expectedBearer = url.host == "keyless.invalid" ? nil : "Bearer fixture"
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), expectedBearer)
                if ["keyless.invalid", "byok.invalid"].contains(url.host) {
                    XCTAssertEqual(url.path, "/tenant/v1/chat/completions")
                    XCTAssertEqual(body["model"] as? String, "my-deployment")
                }
                XCTAssertNil(request.value(forHTTPHeaderField: "x-api-key"))
                if url.host?.contains("minimax") == true {
                    XCTAssertEqual(body["reasoning_split"] as? Bool, true)
                    if body["model"] as? String == "MiniMax-M3.1-Flash" {
                        XCTAssertEqual(body["reasoning_effort"] as? String, "low")
                    }
                } else {
                    XCTAssertNil(body["reasoning_effort"])
                }
                XCTAssertNil(body["store"])
                XCTAssertEqual(messages.map { $0["role"] }, ["system", "user"])
                let pieces = url.host?.contains("minimax") == true ? ["<thi", "nk>PRIVATE</thi", "nk>收", "到"] : ["收", "到"]
                frames = pieces.map { #"{"choices":[{"index":0,"delta":{"content":""# + $0 + #"","reasoning_content":"PRIVATE"}}]}"# } + ["[DONE]"]
            }
            let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                                         headerFields: ["Content-Type": "text/event-stream"]))
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            for frame in frames {
                client?.urlProtocol(self, didLoad: Data(("data: " + frame + "\n\n").utf8))
            }
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }
    override func stopLoading() {}
}
