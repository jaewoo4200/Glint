import Foundation
import GlintCore
import Observation

public enum UtilityPanel: String, CaseIterable, Identifiable {
    case search, security, assistant
    public var id: String { rawValue }
    var title: String {
        switch self { case .search: L("빠른 검색", "Quick Search"); case .security: L("Mac 보안 상태", "Mac Security"); case .assistant: L("정리 도우미", "Cleanup Assistant") }
    }
    var symbol: String {
        switch self { case .search: "magnifyingglass"; case .security: "shield.lefthalf.filled"; case .assistant: "sparkles" }
    }
}

enum UtilityDestination: Hashable {
    case module(Module), history, security, assistant
}

struct QuickSearchEntry: Identifiable {
    let id: String
    let title: String
    let subtitle: String
    let symbol: String
    let keywords: String
    let destination: UtilityDestination

    static let all: [Self] = Module.allCases.map {
        Self(id: $0.rawValue, title: $0.plainTitle, subtitle: $0.eyebrowEnglish,
             symbol: $0.symbol, keywords: keywords($0), destination: .module($0))
    } + [
        Self(id: "history", title: L("기록 · 되돌리기", "History · Restore"), subtitle: L("최근 정리와 휴지통 복원", "Recent cleanups and Trash recovery"), symbol: "clock.arrow.circlepath",
             keywords: L("history restore trash 복구 복원 취소", "history restore trash recover undo"), destination: .history),
        Self(id: "security", title: L("Mac 보안 상태", "Mac Security"), subtitle: L("Gatekeeper · SIP · FileVault · 방화벽", "Gatekeeper · SIP · FileVault · Firewall"), symbol: "shield.lefthalf.filled",
             keywords: L("security protection 보안 암호화 firewall", "security protection encryption firewall"), destination: .security),
        Self(id: "assistant", title: L("정리 도우미", "Cleanup Assistant"), subtitle: L("로컬 안내와 선택형 AI", "Local tips and optional AI"), symbol: "sparkles",
             keywords: L("AI Claude OpenAI ChatGPT 추천 도움", "AI Claude OpenAI ChatGPT tips help"), destination: .assistant),
    ]

    static func matching(_ query: String) -> [Self] {
        let terms = query.lowercased().split(whereSeparator: \.isWhitespace)
        return all.filter { entry in
            let text = "\(entry.title) \(entry.subtitle) \(entry.keywords)".lowercased()
            return terms.allSatisfy { text.contains($0) }
        }
    }

    private static func keywords(_ module: Module) -> String {
        switch module {
        case .checkup: L("smart scan 점검 전체 스캔", "smart scan checkup full scan")
        case .cleanup: L("cleanup clean cache browser Chrome Safari Firefox Edge Brave Vivaldi Arc Opera Chromium 정리 캐시 브라우저 휴지통", "cleanup clean cache browser Chrome Safari Firefox Edge Brave Vivaldi Arc Opera Chromium trash")
        case .clutter: L("clutter duplicates large downloads 중복 대용량 다운로드 오래된 파일", "clutter duplicates large downloads old files")
        case .applications: L("apps uninstall leftovers 응용 프로그램 삭제 제거 잔여 파일", "apps uninstall leftovers remove")
        case .performance: L("performance startup login cpu 성능 로그인 시작 프로그램 프로세스", "performance startup login cpu process")
        case .spaceMap: L("space disk map storage 공간 지도 디스크 저장 공간", "space disk map storage")
        }
    }
}

@Observable public final class SecurityStore {
    public private(set) var checks: [SecurityCheck] = []
    public private(set) var isChecking = false
    private let service: any SecurityChecking
    public init(service: any SecurityChecking) { self.service = service }
    public func refresh() async {
        guard !isChecking else { return }
        isChecking = true
        defer { isChecking = false }
        let values = await service.check()
        if !Task.isCancelled { checks = values }
    }
}

@Observable public final class AssistantStore {
    public var provider: AssistantProvider { didSet {
        guard provider != oldValue else { return }
        cancel()
        keyStatus = .checking
        defaults.set(provider.rawValue, forKey: "assistant.provider")
        model = defaults.string(forKey: "assistant.model.\(provider.rawValue)") ?? ""
        keyInput = ""; reviewed = nil; reply = nil; message = nil
    } }
    public var model: String { didSet {
        guard model != oldValue else { return }
        cancel()
        defaults.set(model, forKey: "assistant.model.\(provider.rawValue)")
        reviewed = nil; reply = nil
    } }
    public var question = AssistantQuestion.suggestions[0] { didSet {
        guard question != oldValue else { return }
        cancel(); reply = nil
    } }
    public enum KeyStatus { case checking, saved, absent, unavailable }
    public private(set) var keyStatus: KeyStatus = .checking
    public private(set) var isUpdatingKey = false
    public var keyInput = ""
    public private(set) var message: String?
    public private(set) var reply: String?
    public private(set) var isRunning = false
    public private(set) var reviewed: CleanupDigest?
    public private(set) var reviewedQuestion = ""
    public var reviewedPreview: String? { reviewed.map { AssistantQuestion.preview(reviewedQuestion, digest: $0) } }
    private let advisor: any CleanupAdvising
    private let keys: any AssistantKeyStoring
    private let defaults: UserDefaults
    @ObservationIgnored private var task: Task<Void, Never>?
    private var requestID: UUID?

    public init(advisor: any CleanupAdvising, keys: any AssistantKeyStoring, defaults: UserDefaults) {
        self.advisor = advisor; self.keys = keys; self.defaults = defaults
        let provider = AssistantProvider(rawValue: defaults.string(forKey: "assistant.provider") ?? "") ?? .openAI
        self.provider = provider
        self.model = defaults.string(forKey: "assistant.model.\(provider.rawValue)") ?? ""
    }

    public func refreshKeyStatus() async {
        let asked = provider
        do {
            let saved = try await keys.contains(asked)
            guard provider == asked, !Task.isCancelled else { return }
            keyStatus = saved ? .saved : .absent
        } catch {
            if provider == asked, !Task.isCancelled { keyStatus = .unavailable }
        }
    }
    public func saveKey() async {
        guard !isUpdatingKey, !isRunning else { return }
        let asked = provider, input = keyInput
        isUpdatingKey = true
        defer { isUpdatingKey = false }
        do {
            try await keys.save(input.trimmingCharacters(in: .whitespacesAndNewlines), for: asked)
            guard provider == asked else { return }
            if keyInput == input { keyInput = "" }
            keyStatus = .saved; message = L("API 키를 이 Mac의 키체인에 저장했어요.", "API key saved in this Mac’s Keychain.")
        } catch { if provider == asked { message = L("키를 저장하지 못했어요. 키체인 접근을 확인해 주세요.", "Couldn’t save key. Check Keychain access.") } }
    }
    public func removeKey() async {
        guard !isUpdatingKey, !isRunning else { return }
        let asked = provider
        isUpdatingKey = true
        defer { isUpdatingKey = false }
        do {
            try await keys.remove(asked)
            guard provider == asked else { return }
            keyInput = ""; keyStatus = .absent; message = L("저장된 API 키를 삭제했어요.", "Saved API key deleted.")
        } catch { if provider == asked { message = L("키체인에서 키를 삭제하지 못했어요.", "Couldn’t delete the key from Keychain.") } }
    }
    public func review(_ digest: CleanupDigest) {
        guard !isRunning else { return }
        guard !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            message = L("사용할 모델 ID를 입력해 주세요.", "Enter a model ID."); return
        }
        let text = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= AssistantQuestion.maximumLength else {
            message = L("질문을 1~\(AssistantQuestion.maximumLength)자로 입력해 주세요.", "Enter a question of 1–\(AssistantQuestion.maximumLength) characters."); reviewed = nil; return
        }
        reviewedQuestion = text
        reviewed = digest; reply = nil; message = nil
    }
    static func mayIncludePersonalData(_ text: String) -> Bool {
        let lower = text.lowercased()
        return ["/users/", "/volumes/", "~/", "@", "sk-", "github_", "ghp_", "gho_", "ghs_", "bearer "]
            .contains { lower.contains($0) }
    }

    public func sendReviewed() {
        guard !isRunning, let digest = reviewed else { return }
        let provider = provider, model = model, question = reviewedQuestion, id = UUID()
        requestID = id; isRunning = true; message = nil
        task = Task {
            do {
                guard let key = try await keys.read(provider), !key.isEmpty else { throw AssistantFailure.credentials }
                try Task.checkCancellation()
                let text = try await advisor.advice(provider: provider, model: model, key: key, digest: digest, question: question)
                guard requestID == id, !Task.isCancelled else { return }
                reply = text
            } catch {
                guard requestID == id else { return }
                message = Self.message(for: error)
            }
            guard requestID == id else { return }
            isRunning = false; reviewed = nil; task = nil
        }
    }
    public func cancel() {
        task?.cancel(); task = nil; requestID = nil; isRunning = false; reviewed = nil
    }
    static func message(for error: any Error) -> String {
        switch error {
        case AssistantFailure.credentials: L("먼저 API 키를 저장해 주세요. 키체인이 잠겨 있다면 잠금을 해제해 주세요.", "Save an API key first. Unlock Keychain if needed.")
        case AssistantFailure.configuration: L("모델 ID와 API 키를 확인해 주세요.", "Check your model ID and API key.")
        case AssistantFailure.http(401), AssistantFailure.http(403): L("API 인증에 실패했어요. 키와 계정 권한을 확인해 주세요.", "API authentication failed. Check key and account permissions.")
        case AssistantFailure.http(429): L("사용 한도에 도달했어요. 계정 한도를 확인하거나 잠시 뒤 재시도해 주세요.", "Usage limit reached. Check your account or try later.")
        case AssistantFailure.http(400), AssistantFailure.http(404): L("모델 ID 또는 요청 설정을 확인해 주세요.", "Check the model ID or request settings.")
        case AssistantFailure.cancelled, is CancellationError: L("요청을 취소했어요.", "Request canceled.")
        case AssistantFailure.invalidResponse: L("완전한 답변을 받지 못했어요. 다시 시도해 주세요.", "Incomplete answer. Try again.")
        default: L("연결하지 못했어요. 네트워크 상태를 확인하고 다시 시도해 주세요.", "Connection failed. Check your network and retry.")
        }
    }
}
