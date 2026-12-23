import Foundation
import OpenAI

/// Sends one chat completion for the user's configured connection. Services
/// hold one of these so tests can answer without a network.
typealias LLMChatSender = @Sendable (ChatQuery, LLMRequestConfiguration) async throws -> ChatResult

/// The user-configured OpenAI-compatible endpoint, reached through MacPaw's
/// `OpenAI` client. Requests carry the API key, so the endpoint must be HTTPS
/// (plain HTTP only for loopback) and redirects are refused.
nonisolated enum LLMClient {
    /// Longest wait for an answer. It arrives in one piece, and reasoning
    /// models can think for minutes before sending anything.
    static let answerTimeout: TimeInterval = 600
    /// Longest wait for the model list, which also tests the connection.
    static let modelListTimeout: TimeInterval = 90

    static func isValidEndpoint(_ endpoint: String) -> Bool {
        configuration(endpoint: endpoint, apiKey: "") != nil
    }

    static func chat(
        _ query: ChatQuery,
        configuration: LLMRequestConfiguration
    ) async throws -> ChatResult {
        let client = try client(
            endpoint: configuration.endpoint, apiKey: configuration.apiKey, timeout: answerTimeout
        )
        return try await mappingErrors { try await client.chats(query: query) }
    }

    static func modelIDs(endpoint: String, apiKey: String) async throws -> [String] {
        let client = try client(endpoint: endpoint, apiKey: apiKey, timeout: modelListTimeout)
        let result = try await mappingErrors { try await client.models() }
        return AppPreferenceValueSanitizer.llmModelIDs(result.data.map(\.id))
    }

    private static func client(endpoint: String, apiKey: String, timeout: TimeInterval) throws -> OpenAI {
        let trimmedAPIKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard endpoint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false else {
            throw LLMClientError.missingEndpoint
        }
        guard trimmedAPIKey.isEmpty == false else { throw LLMClientError.missingAPIKey }
        guard let configuration = configuration(endpoint: endpoint, apiKey: trimmedAPIKey, timeout: timeout) else {
            throw LLMClientError.invalidEndpoint
        }
        return OpenAI(configuration: configuration, session: session, middlewares: [LLMErrorMiddleware()])
    }

    /// Accepts a base URL with or without a trailing `/models` or
    /// `/chat/completions`, since users paste either.
    static func configuration(
        endpoint: String,
        apiKey: String,
        timeout: TimeInterval = answerTimeout
    ) -> OpenAI.Configuration? {
        guard let components = URLComponents(
                  string: endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
              ),
              let scheme = components.scheme?.lowercased(),
              let host = components.host?.lowercased(),
              host.isEmpty == false,
              components.user == nil,
              components.password == nil,
              components.query == nil,
              components.fragment == nil,
              scheme == "https" || (scheme == "http" && loopbackHosts.contains(host))
        else {
            return nil
        }

        var basePath = components.path
        while basePath.hasSuffix("/") {
            basePath.removeLast()
        }
        for suffix in ["/chat/completions", "/models"] where basePath.hasSuffix(suffix) {
            basePath.removeLast(suffix.count)
        }
        return OpenAI.Configuration(
            token: apiKey,
            host: host,
            port: components.port ?? (scheme == "https" ? 443 : 80),
            scheme: scheme,
            basePath: basePath,
            timeoutInterval: timeout,
            parsingOptions: .relaxed
        )
    }

    private static let loopbackHosts: Set<String> = ["localhost", "127.0.0.1", "::1", "[::1]"]

    /// A request's own timeout only covers silence; this one caps a server that
    /// keeps the connection open without finishing.
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForResource = answerTimeout
        return URLSession(configuration: configuration, delegate: RedirectRefusingDelegate(), delegateQueue: nil)
    }()

    private static func mappingErrors<Result>(
        _ operation: () async throws -> Result
    ) async throws -> Result {
        do {
            return try await operation()
        } catch is DecodingError {
            throw LLMClientError.invalidResponse
        } catch let error as URLError where error.code == .timedOut {
            throw LLMClientError.timeout
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        }
    }
}

/// A redirect could forward the API key to another origin; providers do not
/// redirect API calls, so none is followed.
private final class RedirectRefusingDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(
        _: URLSession,
        task _: URLSessionTask,
        willPerformHTTPRedirection _: HTTPURLResponse,
        newRequest _: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

/// The client understands a failed answer only in OpenAI's exact form and calls
/// any other one unreadable. This puts the status and what the server says
/// about it into that form.
nonisolated struct LLMErrorMiddleware: OpenAIMiddleware {
    func intercept(
        response: URLResponse?,
        request _: URLRequest,
        data: Data?
    ) -> (response: URLResponse?, data: Data?) {
        guard let status = (response as? HTTPURLResponse)?.statusCode, status >= 300 else {
            return (response, data)
        }
        var body = data.flatMap { try? JSONSerialization.jsonObject(with: $0) }
        if let list = body as? [Any] { body = list.first }
        let error = (body as? [String: Any])?["error"]
        let detail = (error as? [String: Any])?["message"] as? String
            ?? error as? String
            ?? HTTPURLResponse.localizedString(forStatusCode: status)
        let readable = ["error": ["message": "HTTP \(status): \(detail)", "type": "http"]]
        return (response, try? JSONEncoder().encode(readable))
    }
}

extension LLMReasoningEffort {
    /// `automatic` omits `reasoning_effort`, which models without reasoning
    /// controls reject. `max` is sent verbatim for endpoints that accept a
    /// level above `high`; Settings warns that others may reject it.
    nonisolated var chatQueryValue: ChatQuery.ReasoningEffort? {
        switch self {
        case .automatic: nil
        case .low: .low
        case .medium: .medium
        case .high: .high
        case .max: .customValue("max")
        }
    }
}

enum LLMClientError: LocalizedError, Equatable {
    case missingEndpoint
    case invalidEndpoint
    case missingAPIKey
    case timeout
    case invalidResponse

    var errorDescription: String? {
        switch self {
        case .missingEndpoint:
            AppStrings.localized("settings.llm.error.missingEndpoint")
        case .invalidEndpoint:
            AppStrings.localized("settings.llm.error.invalidEndpoint")
        case .missingAPIKey:
            AppStrings.localized("settings.llm.error.missingAPIKey")
        case .timeout:
            AppStrings.localized("settings.llm.error.timeout")
        case .invalidResponse:
            AppStrings.localized("settings.llm.error.invalidResponse")
        }
    }
}
