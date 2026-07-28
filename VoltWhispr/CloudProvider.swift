import Foundation

/// A metered, network-backed cleanup backend (as opposed to free on-device
/// Apple Intelligence).
///
/// Everything provider-specific lives in the switch tables in this file, so
/// adding a fourth provider is a new case plus one row per table — no new
/// branches in `DictationController`, the settings UI, or the pricing code.
enum CloudProvider: String, CaseIterable, Codable, Identifiable, Sendable {
    /// `rawValue` "claude" is load-bearing: it is the exact string the
    /// pre-multi-provider build persisted for `CleanupEngine.claude`, so an
    /// existing install decodes straight into `.cloud(.claude)` with no
    /// migration step. Don't rename it.
    case claude
    case deepseek

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .claude: return "Claude"
        case .deepseek: return "DeepSeek"
        }
    }

    /// Who the transcript is actually sent to — used in the UI's privacy copy,
    /// where naming the vendor matters more than naming the model family.
    var vendorName: String {
        switch self {
        case .claude: return "Anthropic"
        case .deepseek: return "DeepSeek"
        }
    }

    /// Keychain account this provider's API key lives under. `.claude`'s value
    /// predates multi-provider support and MUST NOT change — renaming it would
    /// orphan the key the user has already saved.
    var keychainAccount: String {
        switch self {
        case .claude: return "anthropic-api-key"
        case .deepseek: return "deepseek-api-key"
        }
    }

    /// Where the user goes to mint a key, linked from Settings.
    var consoleURL: URL {
        switch self {
        case .claude: return URL(string: "https://console.anthropic.com/settings/keys")!
        case .deepseek: return URL(string: "https://platform.deepseek.com/api_keys")!
        }
    }

    /// The wire protocol and host this provider speaks.
    var api: CloudAPI {
        switch self {
        case .claude:
            return .anthropic(baseURL: URL(string: "https://api.anthropic.com")!)
        case .deepseek:
            return .openAICompatible(baseURL: URL(string: "https://api.deepseek.com")!)
        }
    }

    /// Fallback model list, used until the user fetches their live models from
    /// the API via "Test & Save".
    var builtInModels: [CleanupModel] {
        switch self {
        case .claude:
            return [
                CleanupModel(id: "claude-haiku-4-5", displayName: "Haiku 4.5 (fast)"),
                CleanupModel(id: "claude-sonnet-5", displayName: "Sonnet 5"),
                CleanupModel(id: "claude-opus-4-8", displayName: "Opus 4.8"),
                CleanupModel(id: "claude-fable-5", displayName: "Fable 5"),
            ]
        case .deepseek:
            return [
                CleanupModel(id: "deepseek-v4-flash", displayName: "V4 Flash (fast)"),
                CleanupModel(id: "deepseek-v4-pro", displayName: "V4 Pro"),
            ]
        }
    }

    var defaultModelID: String {
        switch self {
        case .claude: return "claude-haiku-4-5"
        // Flash, not Pro: cleanup is a plain text transform, and Pro is a
        // reasoning model whose thinking tokens bill as output.
        case .deepseek: return "deepseek-v4-flash"
        }
    }

    // MARK: - Factories

    /// The cleanup backend for this provider. Anthropic gets its own service
    /// because its wire format is bespoke; everything else is OpenAI-compatible.
    func cleanupService(apiKey: String,
                        model: String,
                        options: CleanupOptions,
                        session: URLSession = .shared) -> CleanupProvider {
        switch api {
        case .anthropic(let baseURL):
            return ClaudeCleanupService(apiKey: apiKey, model: model, baseURL: baseURL,
                                        session: session, options: options)
        case .openAICompatible(let baseURL):
            return OpenAICompatibleCleanupService(apiKey: apiKey, model: model, baseURL: baseURL,
                                                  session: session, options: options)
        }
    }

    /// The "list my models" backend, which doubles as the API-key validator.
    func modelsService(session: URLSession = .shared) -> ModelListing {
        switch api {
        case .anthropic(let baseURL):
            return ClaudeModelsService(baseURL: baseURL, session: session)
        case .openAICompatible(let baseURL):
            return OpenAICompatibleModelsService(baseURL: baseURL, session: session)
        }
    }
}

/// The request/response shape a provider speaks. Anthropic's Messages API and
/// the OpenAI chat-completions format differ in endpoint, auth header, message
/// envelope, and usage fields — everything else about a provider is shared.
enum CloudAPI: Sendable {
    case anthropic(baseURL: URL)
    case openAICompatible(baseURL: URL)
}

/// A model the user can pick for cleanup. Provider-agnostic: the id is whatever
/// string that provider's API expects in its `model` field.
struct CleanupModel: Identifiable, Hashable, Codable, Sendable {
    let id: String
    let displayName: String
}

/// Fetches the caller's available models, which also validates the API key (a
/// 401 means the key is bad) — the UI uses it as a combined "test key + load
/// models" action.
protocol ModelListing: Sendable {
    func listModels(apiKey: String) async throws -> [CleanupModel]
}
