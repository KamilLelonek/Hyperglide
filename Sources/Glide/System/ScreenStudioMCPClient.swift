import Foundation
import GlideCore

// MARK: - Errors

/// Everything that can go wrong talking to Screen Studio, with the Polish message Glide shows.
enum ScreenStudioError: Error, LocalizedError, Equatable {
    /// Screen Studio (com.timpler.screenstudio) is not installed.
    case notInstalled
    /// Screen Studio is not running and the command does not start it (status, pause, marker…).
    case appNotRunning
    /// Screen Studio runs (or was just started) but its MCP server does not answer.
    case mcpUnavailable
    /// Screen Studio could not be launched.
    case launchFailed(String)
    /// A command that changes the recording got no answer in time. It may or may not have happened,
    /// so it is never repeated on its own.
    case noResponse(action: String, seconds: Int)
    /// The connection broke while a command that changes the recording was in flight.
    case interrupted(action: String)
    /// Screen Studio needs a permission or the user's consent before it does this.
    case permissionNeeded(String)
    /// The recording is in a state where the command makes no sense (nothing to pause, already recording…).
    case invalidState(String)
    /// The previous Screen Studio command is still running.
    case busy
    /// The MCP session expired before a command that changes the recording; it was not executed.
    case sessionExpired(action: String)
    /// Screen Studio refused or failed the call.
    case toolFailed(action: String, message: String)
    /// Not the Screen Studio MCP server, a redirect, an HTTP error or a malformed reply.
    case protocolFailure(String)
    /// A tool outside the small set Glide may call.
    case toolNotAllowed(String)
    /// The area to record is empty or not on any display.
    case invalidArea

    var errorDescription: String? {
        switch self {
        case .notInstalled:
            return L10n.tr("ss.error.not_installed")
        case .appNotRunning:
            return L10n.tr("ss.error.app_not_running")
        case .mcpUnavailable:
            return L10n.tr("ss.error.mcp_unavailable")
        case .launchFailed(let message):
            return L10n.format("ss.error.launch_failed", message)
        case .noResponse(let action, let seconds):
            return L10n.format("ss.error.no_response", action, String(seconds))
        case .interrupted(let action):
            return L10n.format("ss.error.interrupted", action)
        case .permissionNeeded(let message):
            return message
        case .invalidState(let message):
            return message
        case .busy:
            return L10n.tr("ss.error.busy")
        case .sessionExpired(let action):
            return L10n.format("ss.error.session_expired", action)
        case .toolFailed(let action, let message):
            return L10n.format("ss.error.tool_failed", action, message)
        case .protocolFailure(let message):
            return L10n.format("ss.error.protocol", message)
        case .toolNotAllowed(let name):
            return L10n.format("ss.error.tool_not_allowed", name)
        case .invalidArea:
            return L10n.tr("ss.error.invalid_area")
        }
    }
}

// MARK: - Transport

struct ScreenStudioHTTPRequest: Sendable, Equatable {
    var body: Data
    var sessionID: String?
    var protocolVersion: String?
    var timeout: TimeInterval
}

struct ScreenStudioHTTPResponse: Sendable, Equatable {
    var status: Int
    var contentType: String?
    var sessionID: String?
    var body: Data
}

/// Errors of the HTTP layer, before they are turned into `ScreenStudioError` for a given call.
enum ScreenStudioTransportError: Error, Equatable {
    /// Nothing listens on the port (connection refused, host unreachable, connection dropped).
    case unreachable
    case timedOut
    /// A 3xx answer. Redirects are never followed.
    case redirected
    case bodyTooLarge
}

/// One POST to the Screen Studio MCP endpoint. Injected in tests.
protocol ScreenStudioHTTPTransport: Sendable {
    func send(_ request: ScreenStudioHTTPRequest) async throws -> ScreenStudioHTTPResponse
}

/// Refuses every redirect: the reply is then the 3xx response itself, which the client rejects.
final class ScreenStudioNoRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// POSTs to the local Screen Studio MCP server: loopback only, ephemeral session (no cookies, no cache,
/// no proxy), no redirects, bounded body size.
final class ScreenStudioURLSessionTransport: ScreenStudioHTTPTransport, @unchecked Sendable {
    static let maxBodyBytes = 4 * 1024 * 1024

    let endpoint: URL
    private let session: URLSession

    init(endpoint: URL = ScreenStudioMCPClient.endpoint) {
        precondition(endpoint.scheme == "http" && endpoint.host == "127.0.0.1", "Screen Studio MCP is loopback only")
        self.endpoint = endpoint
        let configuration = URLSessionConfiguration.ephemeral
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.connectionProxyDictionary = [:]
        configuration.waitsForConnectivity = false
        configuration.timeoutIntervalForRequest = 180
        configuration.timeoutIntervalForResource = 180
        session = URLSession(configuration: configuration, delegate: ScreenStudioNoRedirectDelegate(), delegateQueue: nil)
    }

    deinit { session.finishTasksAndInvalidate() }

    func send(_ request: ScreenStudioHTTPRequest) async throws -> ScreenStudioHTTPResponse {
        var urlRequest = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData,
                                    timeoutInterval: max(1, request.timeout + 1))
        urlRequest.httpMethod = "POST"
        urlRequest.httpBody = request.body
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        if let sessionID = request.sessionID { urlRequest.setValue(sessionID, forHTTPHeaderField: "Mcp-Session-Id") }
        if let version = request.protocolVersion { urlRequest.setValue(version, forHTTPHeaderField: "MCP-Protocol-Version") }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: urlRequest)
        } catch let error as URLError {
            switch error.code {
            case .timedOut: throw ScreenStudioTransportError.timedOut
            case .cancelled: throw CancellationError()
            case .httpTooManyRedirects, .redirectToNonExistentLocation: throw ScreenStudioTransportError.redirected
            default: throw ScreenStudioTransportError.unreachable
            }
        }
        guard let http = response as? HTTPURLResponse else { throw ScreenStudioTransportError.unreachable }
        if (300..<400).contains(http.statusCode) { throw ScreenStudioTransportError.redirected }
        if data.count > Self.maxBodyBytes { throw ScreenStudioTransportError.bodyTooLarge }
        return ScreenStudioHTTPResponse(status: http.statusCode,
                                        contentType: http.value(forHTTPHeaderField: "Content-Type"),
                                        sessionID: http.value(forHTTPHeaderField: "Mcp-Session-Id"),
                                        body: data)
    }
}

// MARK: - MCP client

/// Minimal MCP (Streamable HTTP, JSON-RPC) client for Screen Studio's local server.
///
/// Calls only the tools in `allowedTools`. Read-only tools are repeated once after an expired session;
/// tools that change the recording are sent exactly once, whatever happens.
///
/// Cancellation: a cancelled task sends nothing, and a late reply never leads to the next request. A control
/// tool already sent is not repeated: `CancellationError` while it is in flight means its outcome is
/// unknown; a reply that arrived is returned, since its change happened.
@MainActor
final class ScreenStudioMCPClient {
    nonisolated static let endpoint = URL(string: "http://127.0.0.1:38240/mcp")!
    nonisolated static let protocolVersion = "2025-03-26"

    /// Tools that only read and may be repeated.
    nonisolated static let readOnlyTools: Set<String> = ["recording_get_state", "app_permissions_get"]
    /// Tools that change Screen Studio. Never repeated automatically. Deliberately absent: recording_cancel,
    /// recording_restart (both discard footage), permission_request, preferences and every project tool.
    nonisolated static let controlTools: Set<String> = [
        "recording_start", "recording_pause", "recording_resume", "recording_add_marker",
        "recording_finish", "recording_open_capture",
    ]
    nonisolated static var allowedTools: Set<String> { readOnlyTools.union(controlTools) }

    private let transport: any ScreenStudioHTTPTransport
    private(set) var sessionID: String?
    private var negotiatedVersion: String?
    private var nextID = 0

    init(transport: any ScreenStudioHTTPTransport) {
        self.transport = transport
    }

    var isConnected: Bool { sessionID != nil }

    func resetSession() {
        sessionID = nil
        negotiatedVersion = nil
    }

    /// Opens an MCP session unless one is open. Throws `ScreenStudioTransportError.unreachable`/`.timedOut`
    /// when nothing answers, so the caller can decide to launch Screen Studio.
    func connect(timeout: TimeInterval) async throws {
        if sessionID != nil { return }
        let params: [String: Any] = [
            "protocolVersion": Self.protocolVersion,
            "capabilities": [String: Any](),
            "clientInfo": ["name": "glide", "version": "1.0"],
        ]
        let (message, response) = try await rpc(method: "initialize", params: params, timeout: timeout, useSession: false)
        try Task.checkCancellation() // a late reply opens no session
        if let error = message["error"] as? [String: Any] {
            throw ScreenStudioError.protocolFailure(L10n.format("ss.state.init_error", error["message"] as? String ?? L10n.tr("ss.state.unknown_error")))
        }
        guard let result = message["result"] as? [String: Any],
              let serverInfo = result["serverInfo"] as? [String: Any],
              Self.isScreenStudio(serverInfo) else {
            throw ScreenStudioError.protocolFailure(L10n.tr("ss.state.other_server"))
        }
        guard let sid = response.sessionID, !sid.isEmpty else {
            throw ScreenStudioError.protocolFailure(L10n.tr("ss.state.no_session_id"))
        }
        sessionID = sid
        negotiatedVersion = result["protocolVersion"] as? String ?? Self.protocolVersion
        // Best effort: the session works without it, and a failure here changes nothing.
        try? await notify(method: "notifications/initialized", timeout: min(timeout, 2))
    }

    /// Calls one allowed tool and returns its decoded text content (JSON object/array, or the raw string).
    func callTool(_ name: String, arguments: [String: Any] = [:], action: String, timeout: TimeInterval) async throws -> Any {
        guard Self.allowedTools.contains(name) else { throw ScreenStudioError.toolNotAllowed(name) }
        let readOnly = Self.readOnlyTools.contains(name)
        let params: [String: Any] = ["name": name, "arguments": arguments]

        try Task.checkCancellation()
        // Opening the session sends nothing to the tool, so its failures stay transport errors.
        try await connect(timeout: timeout)
        try Task.checkCancellation() // connect swallows a cancelled notify
        let message: [String: Any]
        do {
            message = try await rpc(method: "tools/call", params: params, timeout: timeout, useSession: true).0
        } catch ScreenStudioSessionGone.gone {
            resetSession()
            guard readOnly else { throw ScreenStudioError.sessionExpired(action: action) }
            try Task.checkCancellation()
            try await connect(timeout: timeout)
            try Task.checkCancellation()
            do {
                message = try await rpc(method: "tools/call", params: params, timeout: timeout, useSession: true).0
            } catch ScreenStudioSessionGone.gone {
                resetSession()
                throw ScreenStudioError.protocolFailure(L10n.tr("ss.state.session_rejected"))
            }
        } catch let error as ScreenStudioTransportError {
            guard !readOnly else { throw error }
            switch error {
            case .timedOut: throw ScreenStudioError.noResponse(action: action, seconds: Int(timeout.rounded()))
            case .unreachable: resetSession(); throw ScreenStudioError.interrupted(action: action)
            case .redirected: throw ScreenStudioError.protocolFailure(L10n.tr("ss.state.redirect"))
            case .bodyTooLarge: throw ScreenStudioError.protocolFailure(L10n.tr("ss.state.body_too_large"))
            }
        }
        if readOnly { try Task.checkCancellation() } // a late read drives no next step
        return try Self.decodeToolResult(message, action: action)
    }

    // MARK: Wire

    private enum ScreenStudioSessionGone: Error { case gone }

    private func notify(method: String, timeout: TimeInterval) async throws {
        let payload: [String: Any] = ["jsonrpc": "2.0", "method": method]
        let body = try JSONSerialization.data(withJSONObject: payload)
        _ = try await send(ScreenStudioHTTPRequest(body: body, sessionID: sessionID,
                                                   protocolVersion: negotiatedVersion, timeout: timeout))
    }

    private func rpc(method: String, params: [String: Any], timeout: TimeInterval,
                     useSession: Bool) async throws -> ([String: Any], ScreenStudioHTTPResponse) {
        nextID += 1
        let id = nextID
        let payload: [String: Any] = ["jsonrpc": "2.0", "id": id, "method": method, "params": params]
        let body = try JSONSerialization.data(withJSONObject: payload)
        let request = ScreenStudioHTTPRequest(body: body, sessionID: useSession ? sessionID : nil,
                                              protocolVersion: useSession ? negotiatedVersion : nil, timeout: timeout)
        let response = try await send(request)
        switch response.status {
        case 200:
            break
        case 404 where useSession:
            throw ScreenStudioSessionGone.gone
        case 300..<400:
            throw ScreenStudioTransportError.redirected
        default:
            throw ScreenStudioError.protocolFailure(L10n.format("ss.state.http", String(response.status), method))
        }
        guard let message = Self.extractMessage(from: response, id: id) else {
            throw ScreenStudioError.protocolFailure(L10n.format("ss.state.unreadable_reply", method))
        }
        return (message, response)
    }

    /// The transport call with a hard deadline (URLRequest's own timeout only bounds idle time).
    private func send(_ request: ScreenStudioHTTPRequest) async throws -> ScreenStudioHTTPResponse {
        let transport = self.transport
        let nanoseconds = UInt64(max(0.001, request.timeout) * 1_000_000_000)
        return try await withThrowingTaskGroup(of: ScreenStudioHTTPResponse.self) { group in
            group.addTask {
                // A child may start already cancelled, and a transport may not check on entry.
                try Task.checkCancellation()
                return try await transport.send(request)
            }
            group.addTask {
                try await Task.sleep(nanoseconds: nanoseconds)
                throw ScreenStudioTransportError.timedOut
            }
            defer { group.cancelAll() }
            guard let first = try await group.next() else { throw ScreenStudioTransportError.timedOut }
            return first
        }
    }

    // MARK: Decoding (static, tested directly)

    nonisolated static func isScreenStudio(_ serverInfo: [String: Any]) -> Bool {
        let name = (serverInfo["name"] as? String ?? "").lowercased()
        let title = (serverInfo["title"] as? String ?? "").lowercased()
        return name == "screen-studio" || title == "screen studio"
    }

    /// The JSON-RPC response with `id` from a JSON or SSE body. SSE notifications (progress) are skipped.
    nonisolated static func extractMessage(from response: ScreenStudioHTTPResponse, id: Int) -> [String: Any]? {
        let contentType = (response.contentType ?? "").lowercased()
        var candidates: [Data] = []
        if contentType.hasPrefix("text/event-stream") {
            guard let raw = String(data: response.body, encoding: .utf8) else { return nil }
            // "\r\n" is one Character in Swift, so split only after normalizing line ends.
            let text = raw.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            var dataLines: [String] = []
            func flush() {
                if !dataLines.isEmpty { candidates.append(Data(dataLines.joined(separator: "\n").utf8)) }
                dataLines.removeAll()
            }
            for rawLine in text.split(separator: "\n", omittingEmptySubsequences: false) {
                let line = String(rawLine)
                if line.isEmpty {
                    flush()
                } else if line.hasPrefix("data:") {
                    var value = String(line.dropFirst(5))
                    if value.hasPrefix(" ") { value.removeFirst() }
                    dataLines.append(value)
                }
            }
            flush()
        } else if contentType.hasPrefix("application/json") {
            candidates = [response.body]
        } else {
            return nil
        }
        for data in candidates {
            guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            if let messageID = object["id"] as? Int, messageID == id,
               object["result"] != nil || object["error"] != nil {
                return object
            }
        }
        return nil
    }

    /// The tool's text content, decoded as JSON when it is JSON. `isError` and JSON-RPC errors become
    /// `ScreenStudioError` (permission refusals as `.permissionNeeded`).
    nonisolated static func decodeToolResult(_ message: [String: Any], action: String) throws -> Any {
        if let error = message["error"] as? [String: Any] {
            let text = error["message"] as? String ?? L10n.tr("ss.state.unknown_error")
            throw toolError(text, action: action)
        }
        guard let result = message["result"] as? [String: Any] else {
            throw ScreenStudioError.protocolFailure(L10n.format("ss.state.no_result", action))
        }
        let texts = (result["content"] as? [[String: Any]] ?? [])
            .filter { ($0["type"] as? String) == "text" }
            .compactMap { $0["text"] as? String }
        let text = texts.joined(separator: "\n")
        if (result["isError"] as? Bool) == true {
            throw toolError(text.isEmpty ? L10n.tr("ss.state.unknown_error") : text, action: action)
        }
        if let structured = result["structuredContent"], texts.isEmpty { return structured }
        if let data = text.data(using: .utf8),
           let json = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) {
            return json
        }
        return text
    }

    nonisolated private static func toolError(_ text: String, action: String) -> ScreenStudioError {
        let clipped = String(text.prefix(300))
        let lowered = clipped.lowercased()
        let mentionsConsent = ["permission", "not allowed", "denied", "consent", "approve", "authoriz",
                               "screen recording", "accessibility"].contains { lowered.contains($0) }
        if mentionsConsent {
            return .permissionNeeded(L10n.format("ss.error.permission_consent", action, clipped))
        }
        return .toolFailed(action: action, message: clipped)
    }
}
