import Foundation
import XCTest
@testable import SideCueMobile

final class ExampleCatalogTests: XCTestCase {
    private func fixtureSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ExampleCatalogFixture.self]
        return URLSession(configuration: configuration)
    }

    func testPublicCatalogOverridesAndAppendsExamples() async {
        let session = fixtureSession()
        defer { session.invalidateAndCancel() }
        let examples = await ExampleCatalog.fetch(baseURL: "https://catalog.test", session: session)

        XCTAssertEqual(examples.map(\.id), ["kafka", "paymentEvents", "handoff"])
        XCTAssertEqual(examples.first?.title, "Kafka 演练")
        XCTAssertEqual(examples.first?.exchanges.first?.suggestion, "先确认副本状态。")
        XCTAssertEqual(examples.first?.exchanges.first?.spokenReply, "我先核对副本。")
        XCTAssertEqual(examples.dropFirst().first?.title, ConversationExample.paymentEvents.title)
        XCTAssertEqual(examples.last?.exchanges.first?.question, "如何交接？")
        XCTAssertNil(examples.last?.exchanges.first?.spokenReply)
    }

    func testUnavailableOrInvalidDocumentsKeepBothBundledExamples() async {
        let session = fixtureSession()
        defer { session.invalidateAndCancel() }
        for host in ["offline", "unavailable", "unsupported", "duplicate", "malformed"] {
            let examples = await ExampleCatalog.fetch(baseURL: "https://\(host).test", session: session)
            XCTAssertEqual(examples.map(\.id), ConversationExample.bundled.map(\.id), host)
            XCTAssertEqual(examples.map(\.title), ConversationExample.bundled.map(\.title), host)
        }
    }

    func testMissingAndInvalidAddressesStayOffline() async {
        let session = fixtureSession()
        defer { session.invalidateAndCancel() }
        let addresses: [String?] = [
            nil, "", "/relative", "http://blocked.test", "https://user:password@blocked.test",
            "https://blocked.test?key=value", "https://blocked.test/#fragment"
        ]
        for address in addresses {
            let examples = await ExampleCatalog.fetch(baseURL: address, session: session)
            XCTAssertEqual(examples.map(\.id), ConversationExample.bundled.map(\.id))
        }
    }
}

private final class ExampleCatalogFixture: URLProtocol {
    private static let kafka = #"{"id":"kafka","title":"Kafka 演练","exchanges":[{"question":"如何切换？","suggestion":"先确认副本状态。","spokenReply":"我先核对副本。"}]}"#
    private static let handoff = #"{"id":"handoff","title":"交接","exchanges":[{"question":"如何交接？","suggestion":"列清交付事项。"}]}"#

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else {
            XCTFail("Missing request URL")
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(url.path, "/v1/examples.json")
        XCTAssertNil(url.query)
        XCTAssertNil(request.httpBody)
        XCTAssertNil(request.httpBodyStream)
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))

        var version = 1
        var entries = [Self.kafka, Self.handoff]
        var status = 200
        switch url.host {
        case "catalog.test":
            break
        case "offline.test":
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        case "unavailable.test":
            status = 503
        case "unsupported.test":
            version = 2
        case "duplicate.test":
            entries.append(Self.kafka)
        case "malformed.test":
            entries.append(#"{"id":"missing-fields","title":"示例"}"#)
        default:
            XCTFail("An invalid catalog address must never be requested")
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": "application/json"])!
        let document = "{\"version\":\(version),\"examples\":[\(entries.joined(separator: ","))]}"
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(document.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
