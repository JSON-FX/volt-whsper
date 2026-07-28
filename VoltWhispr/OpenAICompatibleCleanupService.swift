import Foundation

/// Cleanup over the OpenAI chat-completions wire format, which DeepSeek (and
/// most non-Anthropic vendors) speak. The base URL is injected, so a new
/// provider on this format is a `CloudProvider` table row rather than a new
/// file.
///
/// Deliberately omits `thinking` / `reasoning_effort`: cleanup is a plain text
/// transform, and on a reasoning model those tokens bill as output for no
/// quality gain. Omitting the field leaves the provider's own default in place.
struct OpenAICompatibleCleanupService: CleanupProvider {
    let apiKey: String
    let model: String
    let baseURL: URL
    let session: URLSession
    let systemPrompt: String
    let options: CleanupOptions

    init(apiKey: String,
         model: String,
         baseURL: URL,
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

        var request = URLRequest(url: baseURL.appendingPathComponent("chat/completions"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")

        // Unlike Anthropic's top-level `system` field, the OpenAI format carries
        // the system prompt as the first message in the array.
        let system = systemPrompt
            + CleanupPrompt.styleClause(options.style)
            + CleanupPrompt.vocabularyClause(options.vocabulary)
            + CleanupPrompt.appContextClause(options.appContext)
        let body: [String: Any] = [
            "model": model,
            "max_tokens": 4096,
            "stream": false,
            "messages": [
                ["role": "system", "content": system],
                ["role": "user", "content": CleanupPrompt.userMessage(for: transcript)],
            ],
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
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choice = (json["choices"] as? [[String: Any]])?.first
        else { throw CleanupError.invalidResponse }

        if (choice["finish_reason"] as? String) == "content_filter" { throw CleanupError.refused }

        // `content` only — a reasoning model also returns `reasoning_content`,
        // which is its scratchpad, not the cleaned text.
        guard let message = choice["message"] as? [String: Any],
              let text = message["content"] as? String
        else { throw CleanupError.invalidResponse }

        return CleanupResult(text: text.trimmingCharacters(in: .whitespacesAndNewlines),
                             usage: Self.usage(from: json["usage"] as? [String: Any]))
    }

    /// Maps the OpenAI-format usage block onto `TokenUsage`.
    ///
    /// `prompt_tokens` is the FULL input count and already includes
    /// `prompt_cache_hit_tokens` — the two cache fields are a split of it, not
    /// additions to it. That matters for cost: DeepSeek bills cache hits at
    /// roughly 1/50th of the miss rate, and its context caching is automatic
    /// (no opt-in), so a constant system prompt makes hits the common case.
    static func usage(from raw: [String: Any]?) -> TokenUsage? {
        guard let raw else { return nil }
        return TokenUsage(
            inputTokens: (raw["prompt_tokens"] as? Int) ?? 0,
            cachedInputTokens: (raw["prompt_cache_hit_tokens"] as? Int) ?? 0,
            outputTokens: (raw["completion_tokens"] as? Int) ?? 0
        )
    }
}

/// Lists models over the OpenAI-compatible `GET /models` endpoint. The response
/// carries bare ids with no display name, so the id doubles as the label unless
/// the provider's built-in table has a friendlier one.
struct OpenAICompatibleModelsService: ModelListing {
    let baseURL: URL
    let session: URLSession

    init(baseURL: URL, session: URLSession = .shared) {
        self.baseURL = baseURL
        self.session = session
    }

    func listModels(apiKey: String) async throws -> [CleanupModel] {
        guard !apiKey.isEmpty else { throw CleanupError.missingAPIKey }

        var request = URLRequest(url: baseURL.appendingPathComponent("models"))
        request.httpMethod = "GET"
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw CleanupError.network(error.localizedDescription)
        }

        guard let http = response as? HTTPURLResponse else { throw CleanupError.invalidResponse }
        guard http.statusCode == 200 else {
            throw CleanupError.apiError(String(data: data, encoding: .utf8) ?? "HTTP \(http.statusCode)")
        }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let models = json["data"] as? [[String: Any]] else {
            throw CleanupError.invalidResponse
        }

        return models.compactMap { model in
            guard let id = model["id"] as? String else { return nil }
            return CleanupModel(id: id, displayName: Self.label(for: id))
        }
    }

    /// Prefer a curated display name when we have one; otherwise show the id.
    private static func label(for id: String) -> String {
        for provider in CloudProvider.allCases {
            if let known = provider.builtInModels.first(where: { $0.id == id }) {
                return known.displayName
            }
        }
        return id
    }
}
