import Foundation
import os

private let codexLog = Logger(subsystem: "app.hyperglide", category: "codex")

/// One Codex request: the model, the instructions that replace Codex's own system prompt, the input and
/// the limits.
struct CodexTurnRequest: Sendable {
    var model: String
    var baseInstructions: String
    var input: [CodexInput]
    /// `low`, `medium`, … (the model's default when nil).
    var effort: String?
    /// Fails the request when nothing arrives from Codex for this long.
    var idleTimeout: Duration
    /// Fails the request when it runs longer than this, whatever arrives.
    var totalTimeout: Duration
}

/// Runs model requests through a local `codex app-server` signed in with the user's ChatGPT account.
///
/// Every request gets its own server process, its own empty working directory and an ephemeral thread,
/// and both are gone when the request ends (reply, failure, timeout or cancellation): nothing outlives a
/// request, nothing is written to disk by Glide, and no conversation is kept by Codex. Glide's own
/// history (`HTTPModelSession`) is sent with each request as a transcript.
///
/// Nothing the user says or sees is logged: only the kind of failure.
enum CodexTransport {
    // MARK: Launcher

    private static let launcherOverride = OSAllocatedUnfairLock<CodexLauncher?>(initialState: nil)

    /// The launcher requests use: the real `codex` process, unless a test installed a fake.
    static var launcher: CodexLauncher {
        launcherOverride.withLock { $0 } ?? CodexProcessLauncher()
    }

    /// Tests only: replaces the process (nil restores it).
    static func setLauncherForTesting(_ launcher: CodexLauncher?) {
        launcherOverride.withLock { $0 = launcher }
    }

    // MARK: HTTPModelSession requests

    /// Sends `plan` (Glide's system prompt and conversation) to Codex and reports the reply to `emit`, in
    /// the same events an HTTP stream produces. Called by `HTTPModelTransport.run` for `.codex`.
    static func run(_ plan: HTTPModelRequestPlan, emit: (HTTPStreamEvent) -> Void) async throws {
        let config = plan.config
        let idle = max(config.requestTimeout, 5)
        let request = CodexTurnRequest(
            model: config.model.trimmingCharacters(in: .whitespacesAndNewlines),
            baseInstructions: config.systemPrompt,
            input: input(for: plan),
            effort: config.reasoningEffort,
            idleTimeout: .seconds(idle),
            totalTimeout: .seconds(max(idle * 5, 300)))
        try await runTurn(request, launcher: launcher, emit: emit)
    }

    /// The conversation as Codex input: earlier turns (and the example exchange) as one transcript, then the
    /// newest user message with its screenshot. Screenshots of earlier turns are never sent again.
    static func input(for plan: HTTPModelRequestPlan) -> [CodexInput] {
        var messages = plan.messages
        let latest: HTTPChatMessage
        if let last = messages.last, last.role == .user {
            latest = messages.removeLast()
        } else {
            latest = .user([.text("Continue.")])
        }
        var preamble = ""
        let config = plan.config
        if !config.exampleUser.isEmpty, !config.exampleReply.isEmpty {
            preamble += "<example_exchange>\n[User]\n\(config.exampleUser)\n[Assistant]\n\(config.exampleReply)\n</example_exchange>\n\n"
        }
        if !messages.isEmpty {
            preamble += "<conversation_so_far>\n"
            for message in messages {
                preamble += message.role == .user ? "[User]\n" : "[Assistant]\n"
                for block in message.blocks {
                    switch block {
                    case let .text(text): preamble += text + "\n"
                    case .jpeg: preamble += HTTPModelHistory.omittedScreenshotNote + "\n"
                    }
                }
            }
            preamble += "</conversation_so_far>\n\nThe newest user message follows; reply to it.\n\n"
        }
        var input: [CodexInput] = []
        var text = preamble
        for block in latest.blocks {
            switch block {
            case let .text(part):
                text += (text.isEmpty || text.hasSuffix("\n") ? "" : "\n\n") + part
            case let .jpeg(data):
                if plan.sendsImages {
                    input.append(.jpeg(data))
                } else {
                    text += (text.isEmpty || text.hasSuffix("\n") ? "" : "\n\n") + HTTPModelHistory.imageUnsupportedNote
                }
            }
        }
        return [.text(text)] + input
    }

    // MARK: Model list

    /// The models the signed-in account can use (`model/list`), default first.
    static func listModels(launcher: CodexLauncher = launcher) async throws -> [String] {
        let channel = try launcher.launch()
        defer { channel.close() }
        return try await withTaskCancellationHandler {
            let connection = CodexConnection(channel: channel, idleTimeout: .seconds(20), totalTimeout: .seconds(30))
            _ = try await connection.request("initialize", CodexAppServer.initializeParams())
            try channel.send(CodexAppServer.notificationLine(method: "initialized"))
            let result = try await connection.request("model/list", ["includeHidden": false])
            let entries = result["data"] as? [[String: Any]] ?? []
            let sorted = entries.sorted { ($0["isDefault"] as? Bool ?? false) && !($1["isDefault"] as? Bool ?? false) }
            return sorted.compactMap { $0["id"] as? String ?? $0["model"] as? String }
        } onCancel: {
            channel.close()
        }
    }

    // MARK: One turn

    /// Starts a server, signs in check, opens a locked-down ephemeral thread, runs one turn and ends the
    /// server. Text arrives as `.text` events as it streams; `.finished` once the turn completed.
    static func runTurn(_ request: CodexTurnRequest, launcher: CodexLauncher,
                        emit: (HTTPStreamEvent) -> Void) async throws {
        try Task.checkCancellation()
        let channel = try launcher.launch()
        defer { channel.close() }
        let ids = CodexTurnIDs()
        do {
            try await withTaskCancellationHandler {
                let connection = CodexConnection(channel: channel, idleTimeout: request.idleTimeout,
                                                 totalTimeout: request.totalTimeout)
                try await drive(request, connection: connection, ids: ids, emit: emit)
            } onCancel: {
                // Stop the model first (best effort), then end the process.
                if let line = ids.interruptLine() { try? channel.send(line) }
                channel.close()
            }
        } catch {
            if Task.isCancelled { throw CancellationError() }
            if let failure = error as? CodexFailure {
                // A turn may still be running on the server: stop it before the process goes.
                if let line = ids.interruptLine() { try? channel.send(line) }
                codexLog.error("Codex request failed: \(failure.logDescription, privacy: .public)")
            }
            throw error
        }
    }

    private static func drive(_ request: CodexTurnRequest, connection: CodexConnection, ids: CodexTurnIDs,
                              emit: (HTTPStreamEvent) -> Void) async throws {
        _ = try await connection.request("initialize", CodexAppServer.initializeParams())
        try connection.channel.send(CodexAppServer.notificationLine(method: "initialized"))

        // Only a ChatGPT sign-in: an API key, Bedrock or Google Cloud account fails here, before any content.
        try CodexAppServer.checkAccount(inAccountRead: try await connection.request("account/read", [:]))

        let cwd = (connection.channel as? CodexProcessChannel)?.workDirectory.path ?? NSTemporaryDirectory()
        // Fails closed on a missing or malformed config: servers Glide can't name can't be switched off.
        let names = try CodexAppServer.configuredNames(inConfigRead: try await connection.request("config/read", ["cwd": cwd]))
        let thread = try await connection.request("thread/start", CodexAppServer.threadStartParams(
            model: request.model, baseInstructions: request.baseInstructions, cwd: cwd,
            mcpServers: names.mcpServers, plugins: names.plugins))
        // The thread exists but nothing was sent yet: a substituted model or a project instruction file
        // stops the request here.
        let threadID = try CodexAppServer.checkThreadStart(thread, model: request.model,
                                                            codexHome: CodexAppServer.codexHome())
        ids.setThread(threadID)

        let turn = CodexTurnState(threadID: threadID, model: request.model)
        let started = try await connection.request(
            "turn/start", CodexAppServer.turnStartParams(threadID: threadID, input: request.input, effort: request.effort),
            onNotification: { try turn.handle($0, $1).forEach(emit) })
        if let turnID = (started["turn"] as? [String: Any])?["id"] as? String { ids.setTurn(turnID) }

        while !turn.isDone {
            switch try await connection.next() {
            case let .notification(method, params):
                try turn.handle(method, params).forEach(emit)
            case let .request(id, method):
                try connection.reject(id, method: method)
            case .response, .errorResponse:
                continue
            }
        }
        try turn.finish().forEach(emit)
    }
}

/// The ids needed to interrupt the running turn, readable from the cancellation handler.
final class CodexTurnIDs: @unchecked Sendable {
    private let lock = NSLock()
    private var threadID: String?
    private var turnID: String?

    func setThread(_ id: String) { lock.withLock { threadID = id } }
    func setTurn(_ id: String) { lock.withLock { turnID = id } }

    /// `turn/interrupt` for the running turn, once its ids are known.
    func interruptLine() -> Data? {
        let (thread, turn) = lock.withLock { (threadID, turnID) }
        guard let thread, let turn else { return nil }
        return try? CodexAppServer.requestLine(id: 999_999, method: "turn/interrupt",
                                               params: ["threadId": thread, "turnId": turn])
    }
}

/// Requests and replies on one channel, with the request's time limits.
final class CodexConnection {
    let channel: CodexChannel
    let idleTimeout: Duration
    private let deadline: ContinuousClock.Instant
    private let totalSeconds: Int
    private var nextID = 1

    init(channel: CodexChannel, idleTimeout: Duration, totalTimeout: Duration) {
        self.channel = channel
        self.idleTimeout = idleTimeout
        self.deadline = ContinuousClock.now + totalTimeout
        self.totalSeconds = Int(totalTimeout.components.seconds)
    }

    /// The next JSON-RPC message (other lines are skipped). Throws `processExited` at the end of the output,
    /// `timedOut` past either limit.
    func next() async throws -> CodexMessage {
        while true {
            let now = ContinuousClock.now
            guard now < deadline else { throw CodexFailure.timedOut(seconds: totalSeconds) }
            let remaining = now.duration(to: deadline)
            guard let line = try await channel.nextLine(timeout: min(idleTimeout, remaining)) else {
                try Task.checkCancellation()
                throw CodexFailure.processExited
            }
            if let message = CodexAppServer.parse(line) { return message }
        }
    }

    /// Sends a request and waits for its reply. Notifications that arrive first go to `onNotification`;
    /// server requests are rejected.
    func request(_ method: String, _ params: [String: Any],
                 onNotification: (String, [String: Any]) throws -> Void = { _, _ in }) async throws -> [String: Any] {
        let id = nextID
        nextID += 1
        try channel.send(CodexAppServer.requestLine(id: id, method: method, params: params))
        while true {
            switch try await next() {
            case let .response(replyID, result) where replyID == id:
                return result
            case let .errorResponse(replyID, _, message) where replyID == id:
                throw CodexTurnState.failure(rpcMethod: method, message: message)
            case let .request(requestID, requestMethod):
                try reject(requestID, method: requestMethod)
            case let .notification(name, notificationParams):
                try onNotification(name, notificationParams)
            case .response, .errorResponse:
                continue
            }
        }
    }

    /// Rejects a server request. Anything but a token refresh or attestation also ends the request.
    func reject(_ id: CodexRequestID, method: String) throws {
        if let line = try? CodexAppServer.rejectionLine(id: id) { try? channel.send(line) }
        guard CodexAppServer.harmlessServerRequests.contains(method) else { throw CodexFailure.serverRequest(method) }
    }
}

/// What one turn has produced so far, and the safety checks on what it does.
final class CodexTurnState {
    let threadID: String
    let model: String
    private(set) var isDone = false
    private var status: String?
    private var turnError: [String: Any]?
    private var lastError: [String: Any]?
    private var usage = HTTPUsage()
    private var text = ""
    private var currentMessageID: String?
    private var messagesWithDeltas: Set<String> = []
    /// Events produced by the notification being handled.
    private var events: [HTTPStreamEvent] = []

    init(threadID: String, model: String) {
        self.threadID = threadID
        self.model = model
    }

    var hasText: Bool { !text.isEmpty }

    /// Takes in one notification; returns the events it produces, in order. Throws when the turn started a
    /// tool or a hook.
    func handle(_ method: String, _ params: [String: Any]) throws -> [HTTPStreamEvent] {
        events = []
        defer { events = [] }
        try apply(method, params)
        return events
    }

    private func emit(_ event: HTTPStreamEvent) { events.append(event) }

    private func apply(_ method: String, _ params: [String: Any]) throws {
        if let thread = params["threadId"] as? String, thread != threadID { return }
        switch method {
        case "turn/started":
            emit(.started)
        case "item/started", "item/completed":
            guard let item = params["item"] as? [String: Any], let type = item["type"] as? String else { return }
            guard CodexAppServer.allowedItemTypes.contains(type) else { throw CodexFailure.toolAttempt(type) }
            guard type == "agentMessage", let id = item["id"] as? String else { return }
            if method == "item/started" {
                beginMessage(id)
            } else if !messagesWithDeltas.contains(id), let full = item["text"] as? String, !full.isEmpty {
                // A message that arrived whole, without deltas.
                beginMessage(id)
                append(full, messageID: id)
            }
        case "item/agentMessage/delta":
            guard let delta = params["delta"] as? String, !delta.isEmpty else { return }
            let id = params["itemId"] as? String ?? currentMessageID ?? ""
            if id != currentMessageID { beginMessage(id) }
            append(delta, messageID: id)
        case "hook/started":
            throw CodexFailure.toolAttempt("hook")
        case "thread/tokenUsage/updated":
            if let last = (params["tokenUsage"] as? [String: Any])?["last"] as? [String: Any] {
                usage = HTTPUsage(input: jsonInt(last["inputTokens"]), output: jsonInt(last["outputTokens"]),
                                  cacheRead: jsonInt(last["cachedInputTokens"]))
            }
        case "error":
            if !(params["willRetry"] as? Bool ?? false) { lastError = params["error"] as? [String: Any] }
        case "turn/completed":
            let turn = params["turn"] as? [String: Any] ?? [:]
            status = turn["status"] as? String
            turnError = turn["error"] as? [String: Any]
            isDone = true
        default:
            break
        }
    }

    /// A new agent message: separated from the text before it by a line break, so lines never merge.
    private func beginMessage(_ id: String) {
        guard id != currentMessageID else { return }
        currentMessageID = id
        if !text.isEmpty, !text.hasSuffix("\n") { append("\n", messageID: nil) }
    }

    private func append(_ part: String, messageID: String?) {
        if let messageID { messagesWithDeltas.insert(messageID) }
        text += part
        emit(.text(part))
    }

    /// After `turn/completed`: the closing events, or the failure.
    func finish() throws -> [HTTPStreamEvent] {
        switch status {
        case "completed":
            return [.usage(usage), .stopReason("end_turn"), .finished]
        case "interrupted":
            throw CodexFailure.turnFailed("the turn was interrupted")
        default:
            throw Self.failure(error: turnError ?? lastError, model: model)
        }
    }

    /// The failure a `TurnError` stands for.
    static func failure(error: [String: Any]?, model: String) -> CodexFailure {
        let message = error?["message"] as? String
        let info = error?["codexErrorInfo"]
        let kind = (info as? String) ?? (info as? [String: Any])?.keys.first
        switch kind {
        case "unauthorized": return .notSignedIn
        case "usageLimitExceeded": return .usageLimit(message.map(shortened))
        case "modelNotFound": return .modelNotFound(model)
        case "contextWindowExceeded": return .contextTooLong
        default: return .turnFailed(message.map(shortened) ?? "no details")
        }
    }

    /// A JSON-RPC error reply to `rpcMethod`.
    static func failure(rpcMethod: String, message: String) -> CodexFailure {
        let lowered = message.lowercased()
        if lowered.contains("not logged in") || lowered.contains("unauthorized") || lowered.contains("login") {
            return .notSignedIn
        }
        return .turnFailed("\(rpcMethod): \(shortened(message))")
    }

    /// The first line of a server message, at most 300 characters.
    static func shortened(_ message: String) -> String {
        let line = message.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return trimmed.count > 300 ? String(trimmed.prefix(300)) + "…" : trimmed
    }
}
