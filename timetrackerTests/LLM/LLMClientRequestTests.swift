import Foundation
import OpenAI
import Testing
@testable import timetracker

struct LLMClientRequestTests {
    @Test
    func endpointAcceptsPastedBaseOrOperationURLs() throws {
        let bare = try #require(LLMClient.configuration(endpoint: "https://api.example.test", apiKey: "k"))
        #expect(bare.host == "api.example.test")
        #expect(bare.basePath == "")

        let pasted = try #require(
            LLMClient.configuration(endpoint: "https://example.test/v1/chat/completions/", apiKey: "k")
        )
        #expect(pasted.basePath == "/v1")

        let local = try #require(LLMClient.configuration(endpoint: "http://localhost:11434/v1/models", apiKey: "k"))
        #expect(local.port == 11434)
        #expect(local.basePath == "/v1")
    }

    @Test
    func endpointRejectsPlainHTTPToRemoteHostsAndEmbeddedCredentials() {
        #expect(LLMClient.isValidEndpoint("http://example.test/v1") == false)
        #expect(LLMClient.isValidEndpoint("https://user:pass@example.test") == false)
        #expect(LLMClient.isValidEndpoint("https://example.test/v1?key=1") == false)
        #expect(LLMClient.isValidEndpoint("http://127.0.0.1:8080"))
    }

    /// Servers word their errors differently; the user sees the status and
    /// whatever the server says about it.
    @Test(arguments: [
        (401, #"{"error": {"message": "No such key", "code": 401}}"#, "HTTP 401: No such key"),
        (429, #"[{"error": {"message": "Slow down"}}]"#, "HTTP 429: Slow down"),
        (400, #"{"error": "Unknown model"}"#, "HTTP 400: Unknown model"),
        (404, "<html>Not here</html>", "HTTP 404: \(HTTPURLResponse.localizedString(forStatusCode: 404))"),
    ])
    func aFailedAnswerSaysWhatTheServerSaid(status: Int, body: String, message: String) throws {
        let url = try #require(URL(string: "https://example.test/v1/models"))
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)
        let answer = LLMErrorMiddleware().intercept(
            response: response, request: URLRequest(url: url), data: Data(body.utf8)
        )
        let error = try JSONDecoder().decode(APIErrorResponse.self, from: #require(answer.data))
        #expect(error.errorDescription == message)
    }
}
