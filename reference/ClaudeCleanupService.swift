import Foundation

/// The only piece of this app that touches the network. Sends the raw,
/// on-device transcript to Claude and gets back a cleaned-up version —
/// filler words removed, punctuation fixed, meaning untouched.
enum ClaudeCleanupService {
    enum ServiceError: Error {
        case missingAPIKey
        case invalidResponse
        case apiError(String)
    }

    private static let systemPrompt = """
    You clean up raw speech-to-text dictation transcripts. Remove filler \
    words and false starts, fix punctuation and capitalization, but never \
    change the speaker's meaning or add content that wasn't spoken. \
    Output only the cleaned text and nothing else — no preamble, no quotes.
    """

    static func clean(transcript: String) async throws -> String {
        guard let apiKey = KeychainHelper.shared.readAPIKey(), !apiKey.isEmpty else {
            throw ServiceError.missingAPIKey
        }

        var request = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")

        let body: [String: Any] = [
            "model": "claude-haiku-4-5-20251001",
            "max_tokens": 1024,
            "system": systemPrompt,
            "messages": [
                ["role": "user", "content": transcript]
            ]
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await URLSession.shared.data(for: request)

        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            let message = String(data: data, encoding: .utf8) ?? "Unknown error"
            throw ServiceError.apiError(message)
        }

        guard
            let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
            let content = json["content"] as? [[String: Any]],
            let text = content.first(where: { ($0["type"] as? String) == "text" })?["text"] as? String
        else {
            throw ServiceError.invalidResponse
        }

        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
