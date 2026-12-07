import Foundation

struct ExampleCatalog: Decodable {
    let version: Int
    let examples: [ConversationExample]

    private static let publicSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCredentialStorage = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        return URLSession(configuration: configuration)
    }()

    static func fetch(baseURL: String? = Bundle.main.object(forInfoDictionaryKey: "SideCueExamplesBaseURL") as? String,
                      session: URLSession = publicSession) async -> [ConversationExample] {
        guard let baseURL, let components = URLComponents(string: baseURL),
              components.scheme?.lowercased() == "https", components.host?.isEmpty == false,
              components.user == nil, components.password == nil, components.query == nil,
              components.fragment == nil, let url = components.url else { return ConversationExample.bundled }

        var request = URLRequest(url: url.appendingPathComponent("v1/examples.json"), timeoutInterval: 8)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        do {
            let (data, response) = try await session.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200,
                  data.count <= 1_048_576 else { return ConversationExample.bundled }
            let catalog = try JSONDecoder().decode(Self.self, from: data)
            return catalog.mergedWithBundledExamples()
        } catch {
            return ConversationExample.bundled
        }
    }

    private func mergedWithBundledExamples() -> [ConversationExample] {
        let bundled = ConversationExample.bundled
        guard version == 1 else { return bundled }
        var merged = bundled
        var ids = Set<String>()
        for example in examples {
            guard example.id.range(of: #"^[A-Za-z0-9_-]{1,64}\z"#, options: .regularExpression) != nil,
                  ids.insert(example.id).inserted,
                  !example.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !example.exchanges.isEmpty,
                  example.exchanges.allSatisfy({ exchange in
                      !exchange.question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                      !exchange.suggestion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                  }) else { return bundled }
            if let index = bundled.firstIndex(where: { $0.id == example.id }) {
                merged[index] = example
            } else {
                merged.append(example)
            }
        }
        return merged
    }
}
