import Foundation

/// Fetches the caller's available models from the Anthropic Models API
/// (`GET /v1/models`). A successful call also validates the API key (a 401
/// means the key is bad), so the UI uses it as a combined "test key + load
/// models" action. Reuses `CleanupError` for failure reporting.
struct ClaudeModelsService {
    let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
    }

    func listModels(apiKey: String) async throws -> [ClaudeModel] {
        guard !apiKey.isEmpty else { throw CleanupError.missingAPIKey }

        // `limit=1000` returns every model in one page (there are far fewer).
        var request = URLRequest(url: URL(string: "https://api.anthropic.com/v1/models?limit=1000")!)
        request.httpMethod = "GET"
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")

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
            let name = (model["display_name"] as? String) ?? id
            return ClaudeModel(id: id, displayName: name)
        }
    }
}
