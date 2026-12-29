import Foundation

public struct CleanupAdvisorService: CleanupAdvising {
    private let configuration: @Sendable () -> URLSessionConfiguration
    public init() { configuration = { .ephemeral } }
    // Internal injection lets transport/error/cancellation tests run without an external request.
    init(configuration: @escaping @Sendable () -> URLSessionConfiguration) { self.configuration = configuration }
    static let instructions = GlintLanguage.english ? """
    You are the Glint cleanup assistant. Answer briefly in English based on the question and category totals.
    Never claim to have inspected file contents. Reclaimable space is estimated. Trash does not immediately free space.
    Review regenerable caches first. Warn users to check backups, personal files and Trash before deletion.
    Do not suggest running commands, changing permissions or automatic deletion. Recommend reviewing in Glint.
    """ : """
    당신은 Glint의 정리 안내 도우미입니다. 한국어로 간결하게 답하세요. 사용자의 질문과 제공된 범주별 집계를 바탕으로 안내하세요.
    파일 내용을 확인했다고 주장하지 마세요. 회수 가능 용량은 추정이며 휴지통 이동은 즉시 공간을 확보하지 않습니다.
    재생성 가능한 캐시부터 검토하고, 백업·개인 파일·휴지통은 확인 없이 지우지 않도록 안내하세요.
    명령어 실행, 권한 변경, 자동 삭제를 제안하지 말고 Glint 화면에서 사용자가 검토하도록 안내하세요.
    """

    public func advice(provider: AssistantProvider, model: String, key: String, digest: CleanupDigest, question: String) async throws -> String {
        let request = try Self.request(provider: provider, model: model, key: key, digest: digest, question: question)
        let configuration = configuration()
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.timeoutIntervalForRequest = 45
        configuration.timeoutIntervalForResource = 60
        let session = URLSession(configuration: configuration, delegate: NoAssistantRedirects(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        do {
            let (data, response) = try await session.data(for: request)
            try Task.checkCancellation()
            guard let http = response as? HTTPURLResponse else { throw AssistantFailure.invalidResponse }
            guard (200..<300).contains(http.statusCode) else { throw AssistantFailure.http(http.statusCode) }
            return try Self.response(provider: provider, data: data)
        } catch is CancellationError { throw AssistantFailure.cancelled }
        catch let error as AssistantFailure { throw error }
        catch { throw Task.isCancelled ? AssistantFailure.cancelled : AssistantFailure.network }
    }

    static func request(provider: AssistantProvider, model: String, key: String, digest: CleanupDigest, question: String = "") throws -> URLRequest {
        let model = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard question.count <= AssistantQuestion.maximumLength, !model.isEmpty, model.count <= 120, !key.isEmpty,
              !key.contains("\n"), !key.contains("\r") else { throw AssistantFailure.configuration }
        let url = provider == .openAI ? "https://api.openai.com/v1/responses" : "https://api.anthropic.com/v1/messages"
        var request = URLRequest(url: URL(string: url)!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let prompt = AssistantQuestion.preview(question, digest: digest)
        let body: [String: Any]
        switch provider {
        case .openAI:
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            body = ["model": model, "instructions": instructions, "input": prompt,
                    "store": false, "max_output_tokens": 1200]
        case .anthropic:
            request.setValue(key, forHTTPHeaderField: "x-api-key")
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            body = ["model": model, "system": instructions, "max_tokens": 1200,
                    "messages": [["role": "user", "content": prompt]]]
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    static func response(provider: AssistantProvider, data: Data) throws -> String {
        guard data.count <= 1_048_576,
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw AssistantFailure.invalidResponse
        }
        let texts: [String]
        switch provider {
        case .openAI:
            guard json["status"] as? String == "completed" else { throw AssistantFailure.invalidResponse }
            texts = (json["output"] as? [[String: Any]] ?? []).flatMap { $0["content"] as? [[String: Any]] ?? [] }
                .filter { $0["type"] as? String == "output_text" }.compactMap { $0["text"] as? String }
        case .anthropic:
            guard json["stop_reason"] as? String == "end_turn" else { throw AssistantFailure.invalidResponse }
            texts = (json["content"] as? [[String: Any]] ?? []).filter { $0["type"] as? String == "text" }
                .compactMap { $0["text"] as? String }
        }
        let text = texts.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw AssistantFailure.invalidResponse }
        return text
    }
}

/// A provider redirect must never forward credentials to a different endpoint.
private final class NoAssistantRedirects: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
