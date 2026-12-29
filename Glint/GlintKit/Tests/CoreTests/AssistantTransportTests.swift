import Foundation
@testable import GlintCore
import Testing

/// Every request is intercepted in-process; no DNS, network, saved key or paid provider is involved.
private final class AssistantFixtureProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let key = request.value(forHTTPHeaderField: "Authorization") ?? request.value(forHTTPHeaderField: "x-api-key") ?? ""
        if key.contains("pending") { return }
        let code = Int(key.split(separator: "-").last ?? "") ?? 200
        let response = HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: "HTTP/1.1", headerFields: nil)!
        let body = request.url?.host == "api.openai.com"
            ? #"{"status":"completed","output":[{"content":[{"type":"output_text","text":"fixture answer"}]}]}"#
            : #"{"stop_reason":"end_turn","content":[{"type":"text","text":"fixture answer"}]}"#
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data((key.contains("invalid") ? "invalid json" : body).utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@Suite struct AssistantTransportTests {
    private func service() -> CleanupAdvisorService {
        CleanupAdvisorService(configuration: {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [AssistantFixtureProtocol.self]
            return configuration
        })
    }

    @Test(arguments: AssistantProvider.allCases)
    func completedResponseTravelsThroughURLSession(_ provider: AssistantProvider) async throws {
        let reply = try await service().advice(provider: provider, model: "fixture", key: "fixture-200",
                                               digest: .init(categories: []), question: "테스트 질문")
        #expect(reply == "fixture answer")
    }

    @Test(arguments: [401, 403, 429, 500])
    func statusCodesRemainActionable(_ code: Int) async {
        await #expect(throws: AssistantFailure.http(code)) {
            try await service().advice(provider: .openAI, model: "fixture", key: "fixture-\(code)", digest: .init(categories: []))
        }
    }

    @Test func malformedTransportResponseIsInvalidNotNetworkFailure() async {
        await #expect(throws: AssistantFailure.invalidResponse) {
            try await service().advice(provider: .openAI, model: "fixture", key: "fixture-invalid", digest: .init(categories: []))
        }
    }

    @Test func pendingTransportCanBeCancelled() async throws {
        let service = service()
        let task = Task {
            try await service.advice(provider: .openAI, model: "fixture", key: "fixture-pending", digest: .init(categories: []))
        }
        try await Task.sleep(for: .milliseconds(30))
        task.cancel()
        await #expect(throws: AssistantFailure.cancelled) { try await task.value }
    }

    @Test func requestContainsExactlyReviewedQuestionAndRejectsOversizeInput() throws {
        let digest = CleanupDigest(categories: []), question = "브라우저 캐시를 지워도 될까요?"
        let request = try CleanupAdvisorService.request(provider: .openAI, model: "fixture", key: "fixture", digest: digest, question: question)
        let body = try #require(request.httpBody)
        let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(json["input"] as? String == AssistantQuestion.preview(question, digest: digest))
        #expect(throws: AssistantFailure.configuration) {
            try CleanupAdvisorService.request(provider: .openAI, model: "fixture", key: "fixture", digest: digest,
                                               question: String(repeating: "a", count: 2001))
        }
    }
}
