import Foundation
@testable import GlintCore
import Testing

@Suite struct UtilityServiceTests {
    @Test func securityUnknownIsNotOffOrOn() {
        #expect(SecurityStatusService.parse(.gatekeeper, output: "assessments enabled\n", succeeded: true) == .enabled)
        #expect(SecurityStatusService.parse(.firewall, output: "Firewall is disabled. (State = 0)", succeeded: true) == .disabled)
        #expect(SecurityStatusService.parse(.sip, output: "System Integrity Protection status: unknown (Custom Configuration).", succeeded: true) == .unknown)
        #expect(SecurityStatusService.parse(.fileVault, output: "Encryption in progress: 30%", succeeded: true) == .unknown)
        #expect(SecurityStatusService.parse(.fileVault, output: "FileVault is on.", succeeded: false) == .unknown)
        #expect(SecurityStatusService.parse(.sip, output: "unrecognized output", succeeded: true) == .unknown)
    }

    @Test func providerRequestsOnlyContainReviewedAggregateAndDisableStorage() throws {
        let digest = CleanupDigest(categories: [.init(name: "Chrome 캐시", count: 3, bytes: 4096)])
        let openAI = try CleanupAdvisorService.request(provider: .openAI, model: "test-model", key: "fixture-key", digest: digest)
        let openBody = try #require(openAI.httpBody)
        let json = try #require(JSONSerialization.jsonObject(with: openBody) as? [String: Any])
        #expect(openAI.url?.absoluteString == "https://api.openai.com/v1/responses")
        #expect(openAI.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-key")
        #expect(json["input"] as? String == digest.preview)
        #expect(json["store"] as? Bool == false)
        #expect(json["tools"] == nil)
        #expect(!String(decoding: openAI.httpBody!, as: UTF8.self).contains("fixture-key"))
        let claude = try CleanupAdvisorService.request(provider: .anthropic, model: "test-model", key: "fixture-key", digest: digest)
        let claudeBody = try #require(claude.httpBody)
        let claudeJSON = try #require(JSONSerialization.jsonObject(with: claudeBody) as? [String: Any])
        #expect(claude.url?.host == "api.anthropic.com")
        #expect(claude.value(forHTTPHeaderField: "x-api-key") == "fixture-key")
        #expect((claudeJSON["messages"] as? [[String: String]])?.first?["content"] == digest.preview)
        #expect(throws: AssistantFailure.configuration) {
            try CleanupAdvisorService.request(provider: .openAI, model: "", key: "fixture", digest: digest)
        }
    }

    @Test func providerResponseParsingRejectsPartialAndToolOnlyReplies() throws {
        let completed = Data(#"{"status":"completed","output":[{"content":[{"type":"output_text","text":"검토하세요"}]}]}"#.utf8)
        #expect(try CleanupAdvisorService.response(provider: .openAI, data: completed) == "검토하세요")
        let partial = Data(#"{"status":"incomplete","output":[{"content":[{"type":"output_text","text":"partial"}]}]}"#.utf8)
        #expect(throws: AssistantFailure.invalidResponse) { try CleanupAdvisorService.response(provider: .openAI, data: partial) }
        let claude = Data(#"{"stop_reason":"end_turn","content":[{"type":"text","text":"캐시부터 확인하세요"}]}"#.utf8)
        #expect(try CleanupAdvisorService.response(provider: .anthropic, data: claude) == "캐시부터 확인하세요")
        let tool = Data(#"{"stop_reason":"tool_use","content":[{"type":"tool_use","name":"delete"}]}"#.utf8)
        #expect(throws: AssistantFailure.invalidResponse) { try CleanupAdvisorService.response(provider: .anthropic, data: tool) }
    }
}
