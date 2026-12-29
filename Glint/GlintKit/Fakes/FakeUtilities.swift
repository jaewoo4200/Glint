// GlintFakes utilities. Public API: FakeSecurity, FakeAdvisor, FakeAssistantKeys; all stay in memory.
import Foundation
import GlintCore

public struct FakeSecurity: SecurityChecking {
    public init() {}
    public func check() async -> [SecurityCheck] {
        SecurityCheck.Kind.allCases.map {
            SecurityCheck(kind: $0, state: $0 == .firewall ? .disabled : .enabled, checkedAt: SampleData.standard.reference)
        }
    }
}

public struct FakeAdvisor: CleanupAdvising {
    public init() {}
    public func advice(provider: AssistantProvider, model: String, key: String, digest: CleanupDigest, question: String) async throws -> String {
        "테스트용 안내입니다. 정리에서 캐시의 선택 항목을 먼저 검토하세요. 휴지통 이동 후에는 기록에서 되돌릴 수 있어요."
    }
}

public actor FakeAssistantKeys: AssistantKeyStoring {
    private var keys: [AssistantProvider: String] = [:]
    public init() {}
    public func contains(_ provider: AssistantProvider) -> Bool { keys[provider] != nil }
    public func read(_ provider: AssistantProvider) -> String? { keys[provider] }
    public func save(_ key: String, for provider: AssistantProvider) { keys[provider] = key }
    public func remove(_ provider: AssistantProvider) { keys[provider] = nil }
}
