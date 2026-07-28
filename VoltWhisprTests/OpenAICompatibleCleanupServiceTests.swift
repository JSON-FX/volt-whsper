import XCTest
@testable import VoltWhispr

/// Mirrors `ClaudeCleanupServiceTests` for the OpenAI-compatible wire format
/// (DeepSeek and anything else on that shape).
final class OpenAICompatibleCleanupServiceTests: XCTestCase {
    override func tearDown() {
        MockURLProtocol.response = nil
        MockURLProtocol.lastRequestBody = nil
        MockURLProtocol.lastRequest = nil
        super.tearDown()
    }

    private func service(model: String = "deepseek-v4-flash",
                         key: String = "sk-ds-x") -> OpenAICompatibleCleanupService {
        OpenAICompatibleCleanupService(apiKey: key, model: model,
                                       baseURL: URL(string: "https://api.deepseek.com")!,
                                       session: MockURLProtocol.session())
    }

    private func body(_ content: String, usage: String = "") -> Data {
        Data(#"{"choices":[{"message":{"role":"assistant","content":"\#(content)"},"finish_reason":"stop"}]\#(usage)}"#.utf8)
    }

    func testHappyPathExtractsAndTrimsText() async throws {
        MockURLProtocol.response = (200, body("  Hello world. "))
        let result = try await service().clean("um hello world")
        XCTAssertEqual(result.text, "Hello world.")
    }

    func testRequestBodyAndHeaders() async throws {
        MockURLProtocol.response = (200, body("x"))
        _ = try await service(model: "deepseek-v4-pro").clean("hi")
        let req = MockURLProtocol.lastRequest!
        XCTAssertEqual(req.url?.absoluteString, "https://api.deepseek.com/chat/completions")
        XCTAssertEqual(req.value(forHTTPHeaderField: "Authorization"), "Bearer sk-ds-x")
        XCTAssertEqual(req.value(forHTTPHeaderField: "Content-Type"), "application/json")

        let json = try JSONSerialization.jsonObject(with: MockURLProtocol.lastRequestBody!) as! [String: Any]
        XCTAssertEqual(json["model"] as? String, "deepseek-v4-pro")
        XCTAssertEqual(json["max_tokens"] as? Int, 4096)
        XCTAssertEqual(json["stream"] as? Bool, false)
        // Cleanup is a plain transform: never pay for reasoning tokens.
        XCTAssertNil(json["thinking"])
        XCTAssertNil(json["reasoning_effort"])

        // Unlike Anthropic's top-level `system`, the prompt rides as message 0.
        let messages = json["messages"] as? [[String: Any]]
        XCTAssertEqual(messages?.count, 2)
        XCTAssertEqual(messages?[0]["role"] as? String, "system")
        XCTAssertEqual(messages?[0]["content"] as? String, CleanupPrompt.system)
        XCTAssertEqual(messages?[1]["role"] as? String, "user")
        // Wrapped, not bare, so a dictated question gets cleaned not answered.
        XCTAssertEqual(messages?[1]["content"] as? String, CleanupPrompt.userMessage(for: "hi"))
    }

    /// `prompt_tokens` is the FULL input and already contains the cache-hit
    /// count — treating the two cache fields as additive would double-count.
    func testParsesUsageWithCacheHitSplit() async throws {
        let usage = #","usage":{"prompt_tokens":1000,"prompt_cache_hit_tokens":960,"prompt_cache_miss_tokens":40,"completion_tokens":45}"#
        MockURLProtocol.response = (200, body("ok", usage: usage))
        let result = try await service().clean("hi")
        XCTAssertEqual(result.usage,
                       TokenUsage(inputTokens: 1000, cachedInputTokens: 960, outputTokens: 45))
    }

    /// A provider on this format that reports no cache fields must still price
    /// correctly — everything counts as uncached input.
    func testUsageWithoutCacheFieldsTreatsAllInputAsUncached() async throws {
        let usage = #","usage":{"prompt_tokens":300,"completion_tokens":20}"#
        MockURLProtocol.response = (200, body("ok", usage: usage))
        let result = try await service().clean("hi")
        XCTAssertEqual(result.usage,
                       TokenUsage(inputTokens: 300, cachedInputTokens: 0, outputTokens: 20))
    }

    func testMissingUsageYieldsNilUsage() async throws {
        MockURLProtocol.response = (200, body("ok"))
        let result = try await service().clean("hi")
        XCTAssertNil(result.usage)
    }

    /// A reasoning model returns its scratchpad alongside the answer; only
    /// `content` is the cleaned text.
    func testIgnoresReasoningContent() async throws {
        let raw = #"{"choices":[{"message":{"role":"assistant","reasoning_content":"let me think...","content":"Clean text."},"finish_reason":"stop"}]}"#
        MockURLProtocol.response = (200, Data(raw.utf8))
        let result = try await service().clean("hi")
        XCTAssertEqual(result.text, "Clean text.")
    }

    func testMissingKeyThrows() async {
        do { _ = try await service(key: "").clean("hi"); XCTFail("expected throw") }
        catch { XCTAssertEqual(error as? CleanupError, .missingAPIKey) }
    }

    func testNon200ThrowsApiError() async {
        MockURLProtocol.response = (401, Data(#"{"error":{"message":"Authentication Fails"}}"#.utf8))
        do { _ = try await service().clean("hi"); XCTFail("expected throw") }
        catch {
            guard case .apiError = (error as? CleanupError) else { return XCTFail("wrong error \(error)") }
        }
    }

    func testContentFilterThrowsRefused() async {
        let raw = #"{"choices":[{"message":{"role":"assistant","content":""},"finish_reason":"content_filter"}]}"#
        MockURLProtocol.response = (200, Data(raw.utf8))
        do { _ = try await service().clean("hi"); XCTFail("expected throw") }
        catch { XCTAssertEqual(error as? CleanupError, .refused) }
    }

    func testMalformedResponseThrowsInvalidResponse() async {
        MockURLProtocol.response = (200, Data(#"{"choices":[]}"#.utf8))
        do { _ = try await service().clean("hi"); XCTFail("expected throw") }
        catch { XCTAssertEqual(error as? CleanupError, .invalidResponse) }
    }
}

final class OpenAICompatibleModelsServiceTests: XCTestCase {
    override func tearDown() {
        MockURLProtocol.response = nil
        MockURLProtocol.lastRequest = nil
        super.tearDown()
    }

    private func service() -> OpenAICompatibleModelsService {
        OpenAICompatibleModelsService(baseURL: URL(string: "https://api.deepseek.com")!,
                                      session: MockURLProtocol.session())
    }

    func testListsModelsAndPrefersCuratedNames() async throws {
        let raw = #"{"object":"list","data":[{"id":"deepseek-v4-flash","object":"model"},{"id":"some-new-model","object":"model"}]}"#
        MockURLProtocol.response = (200, Data(raw.utf8))
        let models = try await service().listModels(apiKey: "sk-ds")

        XCTAssertEqual(models.map(\.id), ["deepseek-v4-flash", "some-new-model"])
        // Known id gets its friendly label; unknown id falls back to the id.
        XCTAssertEqual(models[0].displayName, "V4 Flash (fast)")
        XCTAssertEqual(models[1].displayName, "some-new-model")

        let req = MockURLProtocol.lastRequest!
        XCTAssertEqual(req.url?.absoluteString, "https://api.deepseek.com/models")
        XCTAssertEqual(req.value(forHTTPHeaderField: "Authorization"), "Bearer sk-ds")
    }

    /// A 401 here is how the settings UI reports a bad key.
    func testBadKeyThrowsApiError() async {
        MockURLProtocol.response = (401, Data(#"{"error":{"message":"Authentication Fails"}}"#.utf8))
        do { _ = try await service().listModels(apiKey: "nope"); XCTFail("expected throw") }
        catch {
            guard case .apiError = (error as? CleanupError) else { return XCTFail("wrong error \(error)") }
        }
    }

    func testEmptyKeyThrowsBeforeNetwork() async {
        do { _ = try await service().listModels(apiKey: ""); XCTFail("expected throw") }
        catch { XCTAssertEqual(error as? CleanupError, .missingAPIKey) }
    }
}
