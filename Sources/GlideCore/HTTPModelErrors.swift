import Foundation

/// Why a request failed (internal; turned into a user-facing message by `HTTPModelErrors.message`).
enum HTTPModelFailure: Error, Sendable, Equatable {
    /// The server reported an error: HTTP status (nil when it came inside the stream), the API's error
    /// type (`overloaded_error`, …), its message, and a provider error code (MiniMax `base_resp`).
    case api(status: Int?, type: String?, message: String?, code: Int?)
    /// A `URLError` code: connection refused, timeout, offline…
    case transport(code: Int)
    /// The stream ended before the reply was complete.
    case truncated
    /// The reply finished without any visible text.
    case emptyReply(stopReason: String?)
    case invalidResponse
    /// The request body couldn't be encoded.
    case invalidRequest
    /// The server answered with a redirect to another origin (scheme, host or port), which is never followed:
    /// the request carries the API key and the screen. `host` is where it pointed, if known.
    case redirected(host: String?)

    /// The optional request feature a 4xx response complains about, if `plan` sent it: the thinking setting
    /// (`thinking` / `output_config` / Ollama `think`), `reasoning_effort`, images, or the `max_tokens` field
    /// name. The turn is then retried without it.
    func rejectedFeature(in plan: HTTPModelRequestPlan) -> HTTPModelFeature? {
        guard case let .api(status?, _, message, _) = self else { return nil }
        let lowered = (message ?? "").lowercased()
        let isRequestError = status == 400 || status == 422
        // OpenAI-hosted reasoning models behind another host (Azure, proxies): "Unsupported parameter:
        // 'max_tokens' … Use 'max_completion_tokens' instead."
        if isRequestError, plan.sendsMaxTokensField, lowered.contains("max_completion_tokens") {
            return .maxTokensField
        }
        // Gemini rejects reasoning_effort "none" on thinking-only models without naming it: "Budget 0 is
        // invalid. This model only works in thinking mode."
        // A lower step of the effort ladder may come back as "Unsupported value: 'minimal'", naming only the
        // value. Only "none" and "minimal" are matched that way: a quoted "low" isn't distinctive enough.
        if plan.sendsReasoningField, isRequestError,
           ["reasoning", "think", "budget"].contains(where: { lowered.contains($0) })
            || Self.quotesEffort(plan.config.reasoningEffort, in: lowered) {
            return .reasoningEffort
        }
        if plan.sendsThinkingField, status == 400,
           ["think", "output_config", "effort"].contains(where: { lowered.contains($0) }) {
            return .thinkingSetting
        }
        if plan.sendsImages, plan.messages.contains(where: { !$0.images.isEmpty }) {
            let mentionsImages = ["image", "vision", "multimodal", "multi-modal", "content type"]
                .contains { lowered.contains($0) }
            if mentionsImages, [400, 415, 422].contains(status) { return .images }
            // OpenRouter: "No endpoints found that support image input" (404).
            if status == 404, lowered.contains("image input") { return .images }
            // Text-only models on some OpenAI-compatible servers reject content-part arrays with a schema
            // message that never says "image": "'messages.1.content' : value must be a string" (Groq).
            let newestUserHasImage = plan.messages.last(where: { $0.role == .user })?.images.isEmpty == false
            let wantsString = lowered.contains("must be a string")
                || (lowered.contains("content") && lowered.contains("string"))
            if newestUserHasImage, isRequestError, wantsString { return .images }
        }
        return nil
    }

    /// True when the error says the parameter itself is unknown or unsupported ("Unrecognized request
    /// argument supplied: reasoning_effort", "Unsupported parameter: 'reasoning_effort'"), not just the value
    /// sent. Another value of it would be rejected too, so a rejected `reasoning_effort` is dropped at once
    /// instead of stepping down `ReasoningEffortLadder`.
    var rejectsParameterItself: Bool {
        guard case let .api(_, _, message?, _) = self else { return false }
        let lowered = message.lowercased()
        return ["unrecognized", "unsupported parameter", "unknown parameter", "unknown field", "unknown name",
                "extra inputs are not permitted"].contains { lowered.contains($0) }
    }

    /// True when `message` (lowercased) quotes `effort` and it is "none" or "minimal".
    private static func quotesEffort(_ effort: String?, in message: String) -> Bool {
        guard let effort = effort?.lowercased(), effort == "none" || effort == "minimal" else { return false }
        return message.contains("'\(effort)'") || message.contains("\"\(effort)\"")
    }
}

/// Optional parts of a request that some servers reject. Each one is dropped after a rejection: the turn is
/// retried once without it, and the session remembers that for the model.
enum HTTPModelFeature: String, Sendable, Hashable, CaseIterable {
    /// Anthropic `thinking` / `output_config`, Ollama `think: false`.
    case thinkingSetting
    /// OpenAI-compatible `reasoning_effort`.
    case reasoningEffort
    /// Screenshots (replaced by `HTTPModelHistory.imageUnsupportedNote`).
    case images
    /// The `max_tokens` field name (OpenAI-compatible APIs): `max_completion_tokens` is sent instead.
    case maxTokensField
}

public enum HTTPModelErrors {

    /// Specific provider error reasons that callers may handle specially (e.g. automatic model fallback).
    public enum Reason: Sendable, Equatable {
        /// Anthropic refused the request (HTTP 400) because 30-day data retention is disabled.
        case dataRetentionRequired
    }

    /// Case-insensitive substrings matched in an HTTP 400 error message for Anthropic's 30-day data
    /// retention refusal. Kept in one place so a wording change in the API needs only a single edit.
    /// Source: Anthropic API docs (`platform.claude.com/docs`: `api-and-data-retention` and `api/errors`):
    /// HTTP 400, `error.type = "invalid_request_error"`,
    /// `"In order to access this model, your organization or workspace must have data retention enabled."`.
    static let dataRetentionErrorPhrases = ["must have data retention enabled"]

    /// User-facing reason when Anthropic rejects Opus 5.6 because 30-day data retention is disabled.
    public static var dataRetentionMessage: String { L10n.tr("http.error.data_retention_opus56") }

    /// User-facing reason when Hyperglide automatically switches the active model from Opus 5.6 to Opus 5.5.
    public static var dataRetentionSwitchedMessage: String { L10n.tr("http.error.data_retention_opus56_switched") }

    /// User-facing reason when a late refusal updates the remembered Anthropic choice without changing the active model.
    public static var dataRetentionRememberedMessage: String { L10n.tr("http.error.data_retention_opus56_remembered") }

    /// True when an HTTP 400 error refuses the request because the account lacks required data retention.
    /// Key errors always take precedence (`messageSaysKeyIsInvalid`).
    static func isDataRetentionRefusal(status: Int?, type: String?, message: String?, code: Int? = nil) -> Bool {
        guard effectiveStatus(status: status, type: type, code: code) == 400 else { return false }
        guard !messageSaysKeyIsInvalid(message) else { return false }
        if let type, type != "invalid_request_error", type != "INVALID_ARGUMENT", type != "FAILED_PRECONDITION" {
            return false
        }
        let lowered = (message ?? "").lowercased()
        return !lowered.isEmpty && dataRetentionErrorPhrases.contains { lowered.contains($0) }
    }

    /// True for the built-in Anthropic preset's Opus 5.6 model (not OpenRouter or custom endpoints).
    static func isAnthropicOpus56(_ config: HTTPModelConfig) -> Bool {
        config.isAnthropicPreset && HTTPModelConfig.isOpus56Model(config.model)
    }

    /// Classifies a failure into a specific reason when the response body matches a known pattern.
    static func reason(for failure: HTTPModelFailure) -> Reason? {
        guard case let .api(status, type, message, code) = failure else { return nil }
        if isDataRetentionRefusal(status: status, type: type, message: message, code: code) {
            return .dataRetentionRequired
        }
        return nil
    }

    /// Classifies `error` when it is the built-in Anthropic preset's Opus 5.6 data-retention refusal.
    public static func reason(for error: Error, config: HTTPModelConfig) -> Reason? {
        guard isAnthropicOpus56(config), let failure = error as? HTTPModelFailure else { return nil }
        return reason(for: failure)
    }

    // MARK: Parsing error bodies

    /// A failure for a non-2xx response.
    static func failure(status: Int, body: String) -> HTTPModelFailure {
        if let object = jsonObject(body) ?? firstJSONObjectInArray(body), let failure = failure(json: object, status: status) {
            return failure
        }
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        return .api(status: status, type: nil, message: trimmed.isEmpty ? nil : trimmed, code: nil)
    }

    /// Gemini wraps its error bodies in an array: `[{"error":{…}}]`.
    static func firstJSONObjectInArray(_ text: String) -> [String: Any]? {
        guard let data = text.data(using: .utf8),
              let array = (try? JSONSerialization.jsonObject(with: data)) as? [Any] else { return nil }
        return array.first as? [String: Any]
    }

    /// The error inside a JSON body, if it holds one. Understands Anthropic (`{"type":"error","error":
    /// {"type","message"}}`), OpenAI (`{"error":{"message","type","code"}}`, `code` a string), Gemini and
    /// OpenRouter (`{"error":{"code":401,"message","status"}}`), Ollama (`{"error":"…"}`), MiniMax
    /// (`{"base_resp":{"status_code","status_msg"}}`) and generic `{"message"}` / `{"detail"}` shapes.
    static func failure(json object: [String: Any], status: Int?) -> HTTPModelFailure? {
        if let error = object["error"] as? [String: Any] {
            return .api(status: status, type: errorType(error),
                        message: error["message"] as? String ?? object["message"] as? String,
                        code: jsonInt(error["code"]))
        }
        if let error = object["error"] as? String {
            return .api(status: status, type: object["type"] as? String == "error" ? nil : object["type"] as? String,
                        message: error, code: nil)
        }
        if let base = object["base_resp"] as? [String: Any], let code = jsonInt(base["status_code"]), code != 0 {
            return .api(status: status, type: nil, message: base["status_msg"] as? String, code: code)
        }
        if object["type"] as? String == "error" {
            return .api(status: status, type: nil, message: object["message"] as? String, code: nil)
        }
        if let status, status >= 400 {
            let message = object["message"] as? String ?? object["detail"] as? String
            return .api(status: status, type: nil, message: message, code: nil)
        }
        return nil
    }

    /// The most specific error type in an error object: OpenAI's string `code` when it is more precise than
    /// the generic `invalid_request_error`, else `type`, else Gemini's `status` (`UNAUTHENTICATED`, …).
    private static func errorType(_ error: [String: Any]) -> String? {
        let type = (error["type"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let code = (error["code"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        if let code, type == nil || type == "invalid_request_error" || type == "error" {
            if specificErrorCodes.contains(code) || type == nil { return code }
        }
        return type ?? (error["status"] as? String)
    }

    private static let specificErrorCodes: Set<String> = [
        "invalid_api_key", "model_not_found", "insufficient_quota", "rate_limit_exceeded", "context_length_exceeded",
    ]

    /// True when a server message says the API key is wrong (Gemini answers a bad key with HTTP 400).
    static func messageSaysKeyIsInvalid(_ message: String?) -> Bool {
        let lowered = (message ?? "").lowercased()
        guard lowered.contains("api key") || lowered.contains("api_key") || lowered.contains("apikey") else { return false }
        return ["invalid", "not valid", "incorrect", "expired", "missing", "no auth", "revoked",
                // Google: "Please pass a valid API key" (as HTTP 400).
                "pass a valid", "provide a valid", "requires a valid"].contains { lowered.contains($0) }
    }

    // MARK: User-facing messages

    /// A specific, actionable message for the user. Never contains the API key.
    static func message(for error: Error, config: HTTPModelConfig) -> String {
        if let error = error as? HTTPModelSessionError { return error.errorDescription ?? L10n.tr("http.error.check_settings") }
        if let error = error as? CodexFailure { return error.errorDescription ?? L10n.tr("http.error.codex_failed") }
        if let error = error as? URLError { return transportMessage(code: error.code.rawValue, config: config) }
        guard let failure = error as? HTTPModelFailure else {
            let detail = sanitizedDetail(error.localizedDescription, secret: config.apiKey)
            return L10n.format("http.error.generic", config.providerName, detail.map { L10n.format("http.error.details", $0) } ?? "")
        }
        let provider = config.providerName
        switch failure {
        case let .api(status, type, message, code):
            return apiMessage(status: status, type: type, message: message, code: code, config: config)
        case let .transport(code):
            return transportMessage(code: code, config: config)
        case .truncated:
            return L10n.format("http.error.truncated", provider)
        case let .emptyReply(stopReason):
            switch stopReason {
            case "max_tokens", "length":
                return L10n.format("http.error.empty_max_tokens", config.model, String(config.maxTokens))
            case "refusal":
                return L10n.format("http.error.empty_refusal", provider)
            default:
                return L10n.format("http.error.empty_default", config.model)
            }
        case .invalidResponse:
            return L10n.format("http.error.invalid_response", provider)
        case .invalidRequest:
            return L10n.format("http.error.invalid_request", provider)
        case let .redirected(host):
            let target = host.map { " (\($0))" } ?? ""
            return L10n.format("http.error.redirected", provider, target)
        }
    }

    /// A message for a failed model-list request (`HTTPModelSession.listModels`).
    static func listingMessage(status: Int, body: String, url: URL?, config: HTTPModelConfig) -> String {
        let provider = config.providerName
        if status == 404 {
            let path = url?.path ?? ""
            return L10n.format("http.error.list_404", provider, path.isEmpty ? config.hostDescription : path)
        }
        if status == 401 || status == 403, config.trimmedAPIKey.isEmpty {
            return HTTPModelSessionError.missingAPIKey(provider: provider).errorDescription ?? L10n.tr("http.error.check_settings")
        }
        let failure = failure(status: status, body: body)
        if config.backend == .ollama {
            return L10n.format("http.error.ollama_list", String(status))
        }
        return message(for: failure, config: config)
    }

    private static func apiMessage(status: Int?, type: String?, message: String?, code: Int?,
                                   config: HTTPModelConfig) -> String {
        let provider = config.providerName
        let model = config.model
        let detail = sanitizedDetail(message, secret: config.apiKey)
        let details = detail.map { L10n.format("http.error.details", $0) } ?? ""

        if config.backend == .ollama {
            let lowered = (message ?? "").lowercased()
            if lowered.contains("page not found") {
                return L10n.format("http.error.ollama_wrong_server", config.hostDescription)
            }
            if status == 404 || (lowered.contains("not found") && lowered.contains("model")) {
                return L10n.format("http.error.ollama_missing_model", model, model)
            }
            if status == 401 || status == 403 {
                return L10n.format("http.error.ollama_signin", model)
            }
            if lowered.contains("does not support") && lowered.contains("image") {
                return L10n.format("http.error.ollama_vision", model)
            }
            return L10n.format("http.error.ollama_run", model, details)
        }

        var effective = effectiveStatus(status: status, type: type, code: code)
        if effective == 400 || effective == nil, messageSaysKeyIsInvalid(message) { effective = 401 }
        switch effective {
        case 401:
            return L10n.format("http.error.401", provider)
        case 403:
            return L10n.format("http.error.403", provider, model)
        case 402:
            return L10n.format("http.error.402", provider, model, details)
        case 404:
            return L10n.format("http.error.404", provider, model, details)
        case 413:
            return L10n.format("http.error.413", provider, details)
        case 429:
            return L10n.format("http.error.429", provider, details)
        case 529:
            return L10n.format("http.error.529", provider)
        case 503:
            return L10n.format("http.error.503", provider)
        case 504:
            return L10n.format("http.error.504", provider)
        case let .some(code) where (500...599).contains(code):
            return L10n.format("http.error.5xx", provider, String(code), details)
        case 400:
            if isAnthropicOpus56(config),
               isDataRetentionRefusal(status: status, type: type, message: message, code: code) {
                return dataRetentionMessage
            }
            return L10n.format("http.error.400", provider, details)
        case let .some(code):
            return L10n.format("http.error.http_code", provider, String(code), details)
        case nil:
            return L10n.format("http.error.reported", provider, details)
        }
    }

    /// The HTTP status that best describes an error, using the error type for in-stream errors.
    static func effectiveStatus(status: Int?, type: String?, code: Int?) -> Int? {
        if type == "overloaded_error" { return 529 }
        if status == 401 || status == 403 { return status }
        switch type {
        case "authentication_error": return 401
        case "permission_error": return 403
        case "billing_error": return 402
        case "not_found_error": return 404
        case "request_too_large": return 413
        case "rate_limit_error": return 429
        case "timeout_error": return 504
        case "api_error": return status ?? 500
        case "invalid_request_error": return status ?? 400
        // OpenAI string codes and Gemini statuses.
        case "invalid_api_key", "UNAUTHENTICATED": return 401
        case "PERMISSION_DENIED": return 403
        case "insufficient_quota": return 402
        case "model_not_found", "NOT_FOUND": return status ?? 404
        case "rate_limit_exceeded", "RESOURCE_EXHAUSTED": return 429
        case "UNAVAILABLE": return status ?? 503
        case "DEADLINE_EXCEEDED": return status ?? 504
        case "INTERNAL": return status ?? 500
        case "INVALID_ARGUMENT", "FAILED_PRECONDITION", "context_length_exceeded": return status ?? 400
        default: break
        }
        // MiniMax `base_resp.status_code` values (best effort).
        switch code {
        case 1004, 2049: return 401
        case 1008: return 402
        case 1002, 1039: return 429
        case 1000, 1001, 1013: return status ?? 500
        case 2013: return status ?? 400
        // OpenRouter and Gemini put the HTTP status in `code` (that's all an in-stream error carries).
        case let .some(code) where status == nil && (400...599).contains(code): return code
        default: return status
        }
    }

    static func transportMessage(code rawCode: Int, config: HTTPModelConfig) -> String {
        let provider = config.providerName
        let host = config.hostDescription
        let seconds = Int(config.requestTimeout.rounded())
        let ollama = config.backend == .ollama
        let code = URLError.Code(rawValue: rawCode)
        switch code {
        case .cannotConnectToHost where ollama && config.isLoopbackHost,
             .cannotFindHost where ollama && config.isLoopbackHost:
            return L10n.tr("http.error.ollama_offline")
        case .cannotConnectToHost where config.backend == .openAI && config.isLoopbackHost:
            return L10n.format("http.error.local_openai_offline", provider, host)
        case .cannotConnectToHost:
            return ollama
                ? L10n.format("http.error.ollama_unreachable", host)
                : L10n.format("http.error.host_unreachable", host)
        case .timedOut:
            return ollama
                ? L10n.format("http.error.ollama_timeout", String(seconds))
                : L10n.format("http.error.timeout", provider, String(seconds))
        case .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff:
            return L10n.tr("http.error.offline")
        case .cannotFindHost, .dnsLookupFailed:
            return L10n.format("http.error.dns", host)
        case .networkConnectionLost:
            return L10n.format("http.error.connection_lost", provider)
        case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
             .serverCertificateNotYetValid, .serverCertificateHasUnknownRoot, .clientCertificateRejected,
             .clientCertificateRequired:
            return L10n.format("http.error.tls", host)
        case .appTransportSecurityRequiresSecureConnection:
            return L10n.format("http.error.ats", host)
        case .badURL, .unsupportedURL:
            return L10n.format("http.error.bad_url", provider)
        case .cancelled:
            return L10n.format("http.error.cancelled", provider)
        default:
            return L10n.format("http.error.transport_generic", provider, URLError(code).localizedDescription)
        }
    }

    // MARK: Secrets

    /// A short, single-line excerpt of a server message that is safe to show: HTML pages are dropped, the
    /// API key is redacted, and if the text still echoes part of the key the detail is dropped entirely.
    static func sanitizedDetail(_ message: String?, secret: String, limit: Int = 240) -> String? {
        guard let raw = message?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        let lowered = raw.lowercased()
        if lowered.hasPrefix("<!doctype") || lowered.contains("<html") { return nil }
        let collapsed = raw.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        guard var safe = redacted(collapsed, secret: secret) else { return nil }
        if safe.count > limit { safe = String(safe.prefix(limit - 1)) + "…" }
        return safe
    }

    /// `text` with the secret replaced, or nil if 10+ consecutive characters of it remain (a partial echo).
    static func redacted(_ text: String, secret: String) -> String? {
        let key = secret.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return text }
        let output = text.replacingOccurrences(of: key, with: "[redacted]")
        let window = 10
        let characters = Array(key)
        if characters.count >= window {
            for start in 0...(characters.count - window)
            where output.contains(String(characters[start..<(start + window)])) {
                return nil
            }
        }
        return output
    }
}
