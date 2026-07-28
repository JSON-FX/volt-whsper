import Foundation

/// The only piece that touches the network. Sends the plain-text transcript to
/// the Anthropic Messages API and returns cleaned text. No `thinking` field —
/// cleanup is a simple transform.
struct ClaudeCleanupService: CleanupProvider {
    let apiKey: String
    let model: String
    let baseURL: URL
    let session: URLSession
    let systemPrompt: String
    let options: CleanupOptions

    init(apiKey: String,
         model: String,
         baseURL: URL = URL(string: "https://api.anthropic.com")!,
         session: URLSession = .shared,
         systemPrompt: String = CleanupPrompt.system,
         options: CleanupOptions = .init()) {
        self.apiKey = apiKey
        self.model = model
        self.baseURL = baseURL
        self.session = session
        self.systemPrompt = systemPrompt
        self.options = options
    }

    func clean(_ transcript: String) async throws -> CleanupResult {
        guard !apiKey.isEmpty else { throw CleanupError.missingAPIKey }

        var request = URLRequest(url: baseURL.appendingPathComponent("v1/messages"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")

        let body: [String: Any] = [
            "model": model,
            "max_tokens": 4096,
            "system": systemPrompt + CleanupPrompt.styleClause(options.style) + CleanupPrompt.vocabularyClause(options.vocabulary) + CleanupPrompt.appContextClause(options.appContext),
            "messages": [["role": "user", "content": CleanupPrompt.userMessage(for: transcript)]],
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw CleanupError.network(error.localizedDescription)
        }

        guard let http = response as? HTTPURLResponse else { throw CleanupError.invalidResponse }
        guard http.statusCode == 200 else {
            throw CleanupError.apiError(String(data: data, encoding: .utf8) ?? "Unknown error")
        }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CleanupError.invalidResponse
        }
        if (json["stop_reason"] as? String) == "refusal" { throw CleanupError.refused }
        guard let content = json["content"] as? [[String: Any]],
              let text = content.first(where: { ($0["type"] as? String) == "text" })?["text"] as? String
        else { throw CleanupError.invalidResponse }

        // Pull token usage for cost tracking. Anthropic's `input_tokens` EXCLUDES
        // cache reads, so the total is input + cache_read; we send no
        // `cache_control`, making cache_read always 0 today. Reading it anyway
        // costs nothing and keeps the numbers honest if caching is ever added.
        let usage: TokenUsage? = (json["usage"] as? [String: Any]).map { u in
            let cached = (u["cache_read_input_tokens"] as? Int) ?? 0
            return TokenUsage(inputTokens: ((u["input_tokens"] as? Int) ?? 0) + cached,
                              cachedInputTokens: cached,
                              outputTokens: (u["output_tokens"] as? Int) ?? 0)
        }

        return CleanupResult(text: text.trimmingCharacters(in: .whitespacesAndNewlines), usage: usage)
    }
}
