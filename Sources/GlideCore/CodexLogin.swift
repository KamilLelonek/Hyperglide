import Foundation
import os

private let codexLog = Logger(subsystem: "app.hyperglide", category: "codex")

/// How a ChatGPT sign-in through the Codex CLI ended. Carries no address, code, e-mail or server text.
public enum CodexLoginOutcome: Sendable, Equatable {
    /// What Codex reports about the account: `.chatGPT` once it is confirmed (also when it already was and
    /// no sign-in was needed), or the reason why no sign-in was started.
    case account(CodexAccountStatus)
    case failed(CodexLoginProblem)
}

public enum CodexLoginProblem: Sendable, Equatable, CaseIterable {
    /// The CLI has no browser sign-in Glide can use.
    case updateRequired
    /// The CLI refused to start a sign-in.
    case refused
    /// Codex gave an address outside OpenAI's sign-in pages: nothing was opened.
    case unsafeAddress
    case browserNotOpened
    case browserTimedOut
    /// Codex reported that this sign-in failed or was declined.
    case notCompleted
    /// The sign-in finished, but `account/read` didn't confirm a ChatGPT account.
    case notConfirmed
    /// Codex stopped, didn't answer or broke the protocol.
    case interrupted
    /// A task or a clip is using the session.
    case sessionInUse
    /// Another sign-in is running (another window).
    case alreadyRunning
}

struct CodexLoginLimits: Sendable {
    /// For the reply to one request.
    var reply: Duration = CodexTransport.setupLimit
    /// For the user: the page, the password and the second factor.
    var browser: Duration = .seconds(300)
    /// From the end of an attempt until its process is gone.
    var closing: Duration = .seconds(2)
    /// How long Codex may take to switch to the new session after it announced the sign-in.
    var sessionUpdate: Duration = .seconds(1)
}

/// Signs the Codex CLI in with ChatGPT, through its own app-server and the user's browser. Codex runs the
/// callback and keeps the tokens; Glide only opens the page. The session is shared with the Codex CLI.
public enum CodexLogin {
    /// Runs one attempt on one process, which is gone (with the sign-in withdrawn) when this returns or throws.
    ///
    /// - Parameters:
    ///   - replacing: the account the user agreed to replace. Any other one than ChatGPT that Codex turns
    ///     out to use ends the attempt with its status, untouched.
    ///   - isSessionInUse: whether a task uses the session; asked again right before the sign-in starts.
    ///   - openBrowser: opens the checked address; false when that failed.
    /// - Throws: only `CancellationError`.
    public static func run(replacing: CodexAccountStatus? = nil,
                           isSessionInUse: @escaping @Sendable () async -> Bool = { false },
                           openBrowser: @escaping @Sendable (URL) async -> Bool,
                           browserOpened: @escaping @Sendable () -> Void = {}) async throws -> CodexLoginOutcome {
        try await run(replacing: replacing, launcher: CodexTransport.launcher, tracker: .shared, limits: CodexLoginLimits(),
                      isSessionInUse: isSessionInUse, openBrowser: openBrowser, browserOpened: browserOpened)
    }

    static func run(replacing: CodexAccountStatus?, launcher: CodexLauncher, tracker: CodexAccountTracker,
                    limits: CodexLoginLimits, isSessionInUse: @escaping @Sendable () async -> Bool = { false },
                    openBrowser: @escaping @Sendable (URL) async -> Bool,
                    browserOpened: @escaping @Sendable () -> Void = {}) async throws -> CodexLoginOutcome {
        guard let owner = try await claimLogin(tracker, limits: limits) else { return .failed(.alreadyRunning) }
        defer { tracker.endLogin(owner) }
        // The handler runs inside `cancel()`: a retry that starts right after it finds this attempt closing.
        return try await withTaskCancellationHandler {
            try await signIn(replacing: replacing, launcher: launcher, tracker: tracker, limits: limits,
                             isSessionInUse: isSessionInUse, openBrowser: openBrowser, browserOpened: browserOpened)
        } onCancel: {
            tracker.loginCancelled(owner)
        }
    }

    private static func signIn(replacing: CodexAccountStatus?, launcher: CodexLauncher, tracker: CodexAccountTracker,
                               limits: CodexLoginLimits, isSessionInUse: @escaping @Sendable () async -> Bool,
                               openBrowser: @escaping @Sendable (URL) async -> Bool,
                               browserOpened: @escaping @Sendable () -> Void) async throws -> CodexLoginOutcome {
        if tracker.hasActiveTurn { return .failed(.sessionInUse) }
        if await isSessionInUse() { return .failed(.sessionInUse) }
        try Task.checkCancellation()

        let channel: CodexChannel
        do {
            channel = try launcher.launch()
        } catch {
            let failure = error as? CodexFailure ?? .launchFailed(String(describing: type(of: error)))
            tracker.record(failure, sessionConfirmed: false)
            return .account(CodexAccountCheck.status(of: failure))
        }
        let attempt = CodexLoginAttempt(channel: channel, tracker: tracker, limits: limits, replacing: replacing,
                                        isSessionInUse: isSessionInUse, openBrowser: openBrowser, browserOpened: browserOpened)
        let result: Result<CodexLoginOutcome, Error>
        do {
            result = .success(try await attempt.signIn())
        } catch {
            result = .failure(error)
        }
        // In a task of its own: when this one was cancelled, it could no longer wait for Codex's replies.
        await Task.detached { await attempt.close() }.value

        switch result {
        case let .success(outcome):
            return outcome
        case let .failure(error):
            if Task.isCancelled || error is CancellationError { throw CancellationError() }
            return attempt.outcome(of: error as? CodexFailure ?? .protocolError("sign-in"))
        }
    }

    /// One sign-in at a time: the claim's owner, or nil while another attempt runs. Only an attempt that was
    /// cancelled and closes is waited for, so a retry right after a cancellation works; one that still runs
    /// turns this one down at once, also when it ends meanwhile.
    private static func claimLogin(_ tracker: CodexAccountTracker, limits: CodexLoginLimits) async throws -> UInt64? {
        let deadline = ContinuousClock.now + limits.closing + .milliseconds(250)
        while true {
            if let owner = tracker.beginLogin() { return owner }
            guard tracker.isLoginClosing, ContinuousClock.now < deadline else { return nil }
            try await Task.sleep(for: .milliseconds(25))
        }
    }
}

/// One sign-in on one process. Used by one task at a time: `signIn`, then `close`.
private final class CodexLoginAttempt: @unchecked Sendable {
    private enum Login {
        case notStarted
        /// `account/login/start` was sent and not answered yet.
        case starting
        case open(id: String)
        /// Finished, refused or withdrawn: nothing to cancel.
        case ended
    }

    private let connection: CodexConnection
    private let tracker: CodexAccountTracker
    private let limits: CodexLoginLimits
    private let replacing: CodexAccountStatus?
    private let isSessionInUse: @Sendable () async -> Bool
    private let openBrowser: @Sendable (URL) async -> Bool
    private let browserOpened: @Sendable () -> Void
    private var login = Login.notStarted

    init(channel: CodexChannel, tracker: CodexAccountTracker, limits: CodexLoginLimits, replacing: CodexAccountStatus?,
         isSessionInUse: @escaping @Sendable () async -> Bool, openBrowser: @escaping @Sendable (URL) async -> Bool,
         browserOpened: @escaping @Sendable () -> Void) {
        // Every wait below has its own limit; this one only has to be longer than all of them together, and
        // silence while the user is in the browser is normal.
        let total = limits.browser + limits.reply * 8
        connection = CodexConnection(channel: channel, idleTimeout: total, totalTimeout: total)
        self.tracker = tracker
        self.limits = limits
        self.replacing = replacing
        self.isSessionInUse = isSessionInUse
        self.openBrowser = openBrowser
        self.browserOpened = browserOpened
    }

    func signIn() async throws -> CodexLoginOutcome {
        _ = try await CodexTransport.prepare(connection, limit: limits.reply)
        if let status = try await accountToKeep() { return .account(status) }
        if tracker.hasActiveTurn { return .failed(.sessionInUse) }
        if await isSessionInUse() { return .failed(.sessionInUse) }
        try Task.checkCancellation()

        var finished: [String: Bool] = [:]
        let reply: [String: Any]
        login = .starting
        do {
            reply = try await connection.request(CodexAppServer.loginStartMethod, ["type": "chatgpt"], limit: limits.reply) {
                if let end = Self.completion($0, $1) { finished[end.id] = end.success }
            }
        } catch let failure as CodexFailure {
            switch failure {
            case .requestRefused, .unsupportedMethod, .notSignedIn: login = .ended // Codex said no.
            default: break
            }
            throw failure
        }
        guard let id = Self.loginID(reply) else {
            login = .ended
            throw CodexFailure.protocolError("\(CodexAppServer.loginStartMethod) without a login id")
        }
        login = .open(id: id)
        try Task.checkCancellation()
        guard let url = CodexAppServer.loginURL(reply["authUrl"]) else {
            codexLog.error("Codex sign-in: address not allowed")
            return .failed(.unsafeAddress)
        }

        let succeeded: Bool
        if let early = finished[id] {
            succeeded = early
        } else {
            let opened = await openBrowser(url)
            // Cancelled while the page was opening: the sign-in is withdrawn, so neither the page nor a failure
            // to show it is announced.
            try Task.checkCancellation()
            guard opened else { return .failed(.browserNotOpened) }
            browserOpened()
            do {
                succeeded = try await waitForCompletion(of: id)
            } catch CodexFailure.timedOut(_) {
                return .failed(.browserTimedOut)
            }
        }
        login = .ended
        guard succeeded else { return .failed(.notCompleted) }
        return try await confirmAccount()
    }

    /// The status to report instead of signing in: a working ChatGPT session, or an account the user didn't
    /// agree to replace. nil when the sign-in may start.
    private func accountToKeep() async throws -> CodexAccountStatus? {
        let refresh = tracker.needsSessionRefresh
        do {
            let account = try await CodexTransport.readAccount(connection, tracker: tracker, refreshingSession: refresh,
                                                              limit: limits.reply)
            try CodexAppServer.checkAccount(inAccountRead: account)
            tracker.confirmed(CodexAccountIdentity(accountRead: account), refreshed: refresh)
            return .chatGPT
        } catch let failure as CodexFailure {
            switch failure {
            case .notSignedIn:
                tracker.record(failure, sessionConfirmed: false)
                return nil
            case .notChatGPTAccount:
                tracker.record(failure, sessionConfirmed: false)
                let found = CodexAccountCheck.status(of: failure)
                return found == replacing ? nil : found
            default:
                throw failure
            }
        }
    }

    /// Waits for the end of exactly this sign-in; any other notification proves nothing.
    private func waitForCompletion(of id: String) async throws -> Bool {
        let start = ContinuousClock.now
        while true {
            switch try await connection.next(limit: limits.browser, since: start) {
            case let .notification(method, params):
                if let end = Self.completion(method, params), end.id == id { return end.success }
            case let .request(requestID, method):
                try connection.reject(requestID, method: method)
            case .response, .errorResponse:
                continue
            }
        }
    }

    /// The end of the sign-in isn't proof of an account: Codex has to report it.
    private func confirmAccount() async throws -> CodexLoginOutcome {
        do {
            try await waitForSessionUpdate()
            let account = try await connection.request(CodexAppServer.accountReadMethod, ["refreshToken": false], limit: limits.reply)
            try CodexAppServer.checkAccount(inAccountRead: account)
            // The session that needed renewing, if any, is replaced.
            tracker.confirmed(CodexAccountIdentity(accountRead: account), refreshed: true)
            return .account(.chatGPT)
        } catch let failure as CodexFailure {
            tracker.record(failure, sessionConfirmed: false)
            codexLog.info("Codex sign-in not confirmed: \(failure.logDescription, privacy: .public)")
            return .failed(.notConfirmed)
        }
    }

    /// Codex announces the end of a sign-in before it loads the new session, then says so; a read in between
    /// would still find the old account. A CLI that says nothing gets the same time.
    private func waitForSessionUpdate() async throws {
        let start = ContinuousClock.now
        do {
            while true {
                switch try await connection.next(limit: limits.sessionUpdate, since: start) {
                case let .notification(CodexAppServer.accountUpdatedMethod, params) where params["authMode"] as? String == "chatgpt":
                    return
                case let .request(requestID, method):
                    try connection.reject(requestID, method: method)
                default:
                    continue
                }
            }
        } catch CodexFailure.timedOut(_) {}
    }

    // MARK: Ending

    /// Withdraws the sign-in if it is still open, then ends the process; both within `limits.closing`.
    func close() async {
        let deadline = ContinuousClock.now + limits.closing
        await withdraw(until: deadline - limits.closing / 4)
        let left = max(.zero, ContinuousClock.now.duration(to: deadline)).components
        connection.channel.close(killAfter: Double(left.seconds) + Double(left.attoseconds) / 1e18)
    }

    private func withdraw(until deadline: ContinuousClock.Instant) async {
        do {
            if case .starting = login {
                // The id may still be on its way: without it there is nothing to cancel.
                guard let reply = try await response(to: connection.lastRequestID, until: deadline),
                      let id = Self.loginID(reply) else { return }
                login = .open(id: id)
            }
            guard case let .open(id) = login else { return }
            login = .ended
            let cancellation = try connection.send(CodexAppServer.loginCancelMethod, ["loginId": id])
            _ = try await response(to: cancellation, until: deadline)
        } catch {
            // Out of time, or the process is gone: ending it ends the sign-in too.
        }
    }

    /// The result of a request already sent; nil when it was refused.
    private func response(to id: Int, until deadline: ContinuousClock.Instant) async throws -> [String: Any]? {
        while true {
            switch try await connection.next(limit: ContinuousClock.now.duration(to: deadline)) {
            case let .response(replyID, result) where replyID == id: return result
            case let .errorResponse(replyID, _, _) where replyID == id: return nil
            default: continue
            }
        }
    }

    /// What `failure` means: before the sign-in started, something about the CLI or the account.
    func outcome(of failure: CodexFailure) -> CodexLoginOutcome {
        codexLog.info("Codex sign-in: \(failure.logDescription, privacy: .public)")
        if case .notStarted = login {
            tracker.record(failure, sessionConfirmed: false)
            return .account(CodexAccountCheck.status(of: failure))
        }
        switch failure {
        case .unsupportedMethod: return .failed(.updateRequired)
        case .requestRefused, .notSignedIn: return .failed(.refused)
        default: return .failed(.interrupted)
        }
    }

    // MARK: Messages

    private static func loginID(_ reply: [String: Any]) -> String? {
        (reply["loginId"] as? String).flatMap { $0.isEmpty ? nil : $0 }
    }

    private static func completion(_ method: String, _ params: [String: Any]) -> (id: String, success: Bool)? {
        guard method == CodexAppServer.loginCompletedMethod, let id = loginID(params) else { return nil }
        return (id, params["success"] as? Bool ?? false)
    }
}
