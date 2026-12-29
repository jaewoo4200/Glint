import Foundation

public struct SecurityCheck: Identifiable, Sendable, Equatable {
    public enum Kind: String, CaseIterable, Sendable { case gatekeeper, sip, fileVault, firewall }
    public enum State: String, Sendable { case enabled, disabled, unknown }
    public let kind: Kind
    public let state: State
    public let checkedAt: Date
    public var id: Kind { kind }
    public init(kind: Kind, state: State, checkedAt: Date) {
        self.kind = kind; self.state = state; self.checkedAt = checkedAt
    }
}

public protocol SecurityChecking: Sendable {
    func check() async -> [SecurityCheck]
}

public enum AssistantProvider: String, Sendable, CaseIterable, Identifiable {
    case openAI, anthropic
    public var id: String { rawValue }
    public var title: String { self == .openAI ? "OpenAI" : "Claude" }
}

/// Aggregate data only. Deliberately cannot carry file names, paths or file contents.
public struct CleanupDigest: Sendable, Equatable {
    public struct Category: Sendable, Equatable {
        public let name: String
        public let count: Int
        public let bytes: ByteCount
        public init(name: String, count: Int, bytes: ByteCount) {
            self.name = name; self.count = count; self.bytes = bytes
        }
    }
    public let categories: [Category]
    public init(categories: [Category]) { self.categories = categories }
    public var preview: String {
        if GlintLanguage.english {
            if categories.isEmpty { return "No cleanup scan yet. Suggest steps and precautions." }
            return "Cleanup summary (review before deleting):\n" + categories.map {
                "\($0.name): \($0.count) items, \($0.bytes) bytes"
            }.joined(separator: "\n")
        }
        if categories.isEmpty { return "아직 정리 스캔 결과가 없습니다. 정리 순서와 주의점을 안내해 주세요." }
        return "현재 정리 스캔 요약 (삭제 전 검토 필요):\n" + categories.map {
            "\($0.name): \($0.count)개, \($0.bytes) bytes"
        }.joined(separator: "\n")
    }
}

public enum AssistantFailure: Error, Sendable, Equatable {
    case configuration, credentials, network, http(Int), invalidResponse, cancelled
}

public protocol CleanupAdvising: Sendable {
    func advice(provider: AssistantProvider, model: String, key: String, digest: CleanupDigest, question: String) async throws -> String
}

public extension CleanupAdvising {
    func advice(provider: AssistantProvider, model: String, key: String, digest: CleanupDigest) async throws -> String {
        try await advice(provider: provider, model: model, key: key, digest: digest, question: "")
    }
}

public enum AssistantQuestion {
    public static let maximumLength = 2000
    public static let suggestions = GlintLanguage.english ? ["What should I clean first?", "Can I clear browser caches?", "How do I restore files from Trash?"] : ["어떤 순서로 정리하면 좋을까요?", "브라우저 캐시를 지워도 될까요?", "휴지통으로 옮긴 파일은 어떻게 복원하나요?"]
    public static func preview(_ question: String, digest: CleanupDigest) -> String {
        question.isEmpty ? digest.preview : (GlintLanguage.english ? "Question" : "질문") + ":\n\(question)\n\n\(digest.preview)"
    }
}

public protocol AssistantKeyStoring: Sendable {
    func contains(_ provider: AssistantProvider) async throws -> Bool
    func read(_ provider: AssistantProvider) async throws -> String?
    func save(_ key: String, for provider: AssistantProvider) async throws
    func remove(_ provider: AssistantProvider) async throws
}
