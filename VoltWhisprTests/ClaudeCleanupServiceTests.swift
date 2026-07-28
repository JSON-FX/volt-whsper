import XCTest
@testable import VoltWhispr

final class ClaudeCleanupServiceTests: XCTestCase {
    override func tearDown() {
        MockURLProtocol.response = nil
        MockURLProtocol.lastRequestBody = nil
        MockURLProtocol.lastRequest = nil
        super.tearDown()
    }

    private func service(model: String = "claude-haiku-4-5", key: String = "sk-ant-x") -> ClaudeCleanupService {
        ClaudeCleanupService(apiKey: key, model: model, session: MockURLProtocol.session())
    }

    func testHappyPathExtractsAndTrimsText() async throws {
        let body = #"{"content":[{"type":"text","text":"  Hello world. "}],"stop_reason":"end_turn"}"#
        MockURLProtocol.response = (200, Data(body.utf8))
        let result = try await service().clean("um hello world")
        XCTAssertEqual(result.text, "Hello world.")
    }

    func testParsesTokenUsageFromResponse() async throws {
        let body = #"{"content":[{"type":"text","text":"ok"}],"usage":{"input_tokens":123,"output_tokens":45}}"#
        MockURLProtocol.response = (200, Data(body.utf8))
        let result = try await service().clean("hi")
        XCTAssertEqual(result.usage, TokenUsage(inputTokens: 123, cachedInputTokens: 0, outputTokens: 45))
    }

    func testMissingUsageYieldsNilUsage() async throws {
        MockURLProtocol.response = (200, Data(#"{"content":[{"type":"text","text":"ok"}]}"#.utf8))
        let result = try await service().clean("hi")
        XCTAssertNil(result.usage)
    }

    func testRequestBodyAndHeaders() async throws {
        MockURLProtocol.response = (200, Data(#"{"content":[{"type":"text","text":"x"}]}"#.utf8))
        _ = try await service(model: "claude-opus-4-8").clean("hi")
        let req = MockURLProtocol.lastRequest!
        XCTAssertEqual(req.url?.absoluteString, "https://api.anthropic.com/v1/messages")
        XCTAssertEqual(req.value(forHTTPHeaderField: "anthropic-version"), "2023-06-01")
        XCTAssertEqual(req.value(forHTTPHeaderField: "x-api-key"), "sk-ant-x")
        let json = try JSONSerialization.jsonObject(with: MockURLProtocol.lastRequestBody!) as! [String: Any]
        XCTAssertEqual(json["model"] as? String, "claude-opus-4-8")
        XCTAssertEqual(json["max_tokens"] as? Int, 4096)
        XCTAssertNil(json["thinking"])
        XCTAssertEqual(json["system"] as? String, CleanupPrompt.system)
        XCTAssertEqual(req.value(forHTTPHeaderField: "Content-Type"), "application/json")
        let messages = json["messages"] as? [[String: Any]]
        XCTAssertEqual(messages?.count, 1)
        XCTAssertEqual(messages?.first?["role"] as? String, "user")
        // The transcript is sent wrapped (delimiters + "don't answer it" framing),
        // not bare, so a dictated question gets cleaned rather than answered.
        XCTAssertEqual(messages?.first?["content"] as? String, CleanupPrompt.userMessage(for: "hi"))
    }

    func testMissingKeyThrows() async {
        do { _ = try await service(key: "").clean("hi"); XCTFail("expected throw") }
        catch { XCTAssertEqual(error as? CleanupError, .missingAPIKey) }
    }

    func testNon200ThrowsApiError() async {
        MockURLProtocol.response = (401, Data(#"{"error":"bad key"}"#.utf8))
        do { _ = try await service().clean("hi"); XCTFail("expected throw") }
        catch {
            guard case .apiError = (error as? CleanupError) else { return XCTFail("wrong error \(error)") }
        }
    }

    func testRefusalThrows() async {
        MockURLProtocol.response = (200, Data(#"{"stop_reason":"refusal","content":[]}"#.utf8))
        do { _ = try await service(model: "claude-fable-5").clean("hi"); XCTFail("expected throw") }
        catch { XCTAssertEqual(error as? CleanupError, .refused) }
    }
}
