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
}
