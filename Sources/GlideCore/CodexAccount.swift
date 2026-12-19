import CryptoKit
import Foundation
import os

private let codexLog = Logger(subsystem: "app.hyperglide", category: "codex")

/// What Glide knows about the Codex CLI and the account it is signed in with. Carries no account data and
/// no text from the server, so it is safe to show and to log.
public enum CodexAccountStatus: Sendable, Equatable {
    /// No `codex` binary.
    case notInstalled
    /// The CLI is there but doesn't start, or stops before it answers.
    case programFailed
    /// The CLI doesn't know a method Glide needs.
    case updateRequired
    /// Codex's configuration sends data elsewhere (`setting` names the entry) or can't be read (nil).
    case configurationRejected(setting: String?)
    /// No account, or OpenAI refused the session.
    case signedOut
    /// A ChatGPT account, confirmed by `account/read`.
    case chatGPT
    /// Signed in with an OpenAI API key.
    case apiKey
    /// Another kind of account.
    case otherAccount(CodexOtherAccount)
    /// The check got no usable answer (no network, a time limit, an unexpected reply): says nothing about
    /// the session.
    case unavailable

    /// The status `failure` proves; nil for a failure that says nothing about the CLI, its configuration or
    /// the account (a time limit, a model, a tool…).
    init?(_ failure: CodexFailure) {
        switch failure {
        case .notInstalled: self = .notInstalled
        case .notSignedIn: self = .signedOut
        case .notChatGPTAccount("apiKey"): self = .apiKey
        case .notChatGPTAccount("amazonBedrock"): self = .otherAccount(.amazonBedrock)
        case .notChatGPTAccount("gcp"): self = .otherAccount(.googleCloud)
        case .notChatGPTAccount: self = .otherAccount(.unknown)
        case .unsupportedMethod: self = .updateRequired
        case let .foreignEndpoint(setting): self = .configurationRejected(setting: setting)
        case let .protocolError(reason) where reason.hasPrefix(CodexAppServer.configReadMethod):
            self = .configurationRejected(setting: nil)
        case .requestRefused(CodexAppServer.configReadMethod, _): self = .configurationRejected(setting: nil)
        default: return nil
        }
    }
}

public enum CodexOtherAccount: Sendable, Equatable {
    case amazonBedrock, googleCloud, unknown
}

/// How the account of the newest `account/read` relates to the one before it, in this run of the app.
public enum CodexAccountContinuity: Sendable, Equatable {
    /// No ChatGPT account was read yet.
    case notRead
    /// The first account read.
    case first
    case same
    case changed
    /// Codex didn't say enough to tell: treat it as another account.
    case uncertain
}

/// The last known Codex account status and the account's revision, shared by every Codex request (checks,
/// model lists, turns, clips). In memory only.
///
/// The account's identity is never kept: only an HMAC of it under a key made anew at every launch, private
/// to this class, to tell "the same account" from "another one".
public final class CodexAccountTracker: @unchecked Sendable {
    public static let shared = CodexAccountTracker()

    /// Posted (from any thread, without any data) after the snapshot changed.
    public static let didChange = Notification.Name("app.hyperglide.codexAccountDidChange")

    public struct Snapshot: Sendable, Equatable {
        /// nil until something was learned.
        public internal(set) var status: CodexAccountStatus?
        /// Goes up whenever the account is, or may be, another one than before. 0 = no account read yet.
        /// Text and images collected under one revision must not be sent under another.
        public internal(set) var accountRevision: UInt64 = 0
        public internal(set) var continuity: CodexAccountContinuity = .notRead
    }

    private let lock = NSLock()
    private var current = Snapshot()
    private var digest: Data?
    private var refreshPending = false
    private var activeTurns = 0
    private var loginRunning = false
    private let key = SymmetricKey(size: .bits256)

    init() {}

    public var snapshot: Snapshot { lock.withLock { current } }

    /// OpenAI refused the session since the last refresh: the next `account/read` asks Codex to renew it.
    var needsSessionRefresh: Bool { lock.withLock { refreshPending } }

    /// Whether a turn or a clip analysis is using the session right now.
    var hasActiveTurn: Bool { lock.withLock { activeTurns > 0 } }
    func beginTurn() { lock.withLock { activeTurns += 1 } }
    func endTurn() { lock.withLock { activeTurns -= 1 } }

    /// Claims the only sign-in there may be; false while another one runs. Balanced by `endLogin()`.
    func beginLogin() -> Bool {
        lock.withLock {
            guard !loginRunning else { return false }
            loginRunning = true
            return true
        }
    }

    func endLogin() { lock.withLock { loginRunning = false } }

    /// `account/read` found a ChatGPT account. Returns the account's revision.
    @discardableResult
    func confirmed(_ identity: CodexAccountIdentity?, refreshed: Bool) -> UInt64 {
        let newDigest = identity.map { Data(HMAC<SHA256>.authenticationCode(for: $0.bytes, using: key)) }
        return update { state in
            if refreshed { refreshPending = false }
            if let newDigest, newDigest == digest {
                state.continuity = .same
            } else {
                state.continuity = newDigest == nil ? .uncertain : (state.accountRevision == 0 ? .first : .changed)
                state.accountRevision += 1
            }
            digest = newDigest
            state.status = .chatGPT
        }
    }

    /// Keeps the status `failure` proves, if any. `sessionConfirmed`: `account/read` had already found a
    /// ChatGPT account in this process, so a sign-in failure means OpenAI refused the session.
    func record(_ failure: CodexFailure, sessionConfirmed: Bool) {
        guard let status = CodexAccountStatus(failure) else { return }
        _ = update { state in
            if failure == .notSignedIn, sessionConfirmed { refreshPending = true }
            state.status = status
        }
    }

    /// OpenAI refused to renew the session: reads that don't renew it can't be trusted until one succeeds.
    func sessionRefused() { lock.withLock { refreshPending = true } }

    private func update(_ change: (inout Snapshot) -> Void) -> UInt64 {
        let (before, after) = lock.withLock { () -> (Snapshot, Snapshot) in
            let before = current
            change(&current)
            return (before, current)
        }
        if before != after { NotificationCenter.default.post(name: Self.didChange, object: self) }
        return after.accountRevision
    }
}

/// What tells two ChatGPT accounts apart in an `account/read` result. Lives only as long as the reply is
/// being handled; prints nothing.
struct CodexAccountIdentity: CustomStringConvertible, CustomReflectable {
    fileprivate let bytes: Data

    var description: String { "CodexAccountIdentity" }
    var customMirror: Mirror { Mirror(self, children: [:]) }

    /// The user and workspace ids when Codex reports both, else the e-mail with the workspace name and plan
    /// (older CLIs). nil when it reports neither.
    init?(accountRead result: [String: Any]) {
        func text(_ value: Any?) -> String? { (value as? String).flatMap { $0.isEmpty ? nil : $0 } }
        let account = result["account"] as? [String: Any]
        let workspace = result["workspaceRouting"] as? [String: Any]
        let parts: [String]
        if let user = text(result["userId"]), let id = text(workspace?["chatgptAccountId"]) {
            parts = ["ids", user, id]
        } else if let email = text(account?["email"]) {
            parts = ["email", email.lowercased(), text(account?["workspaceName"]) ?? "", text(account?["planType"]) ?? ""]
        } else {
            return nil
        }
        guard let data = try? JSONEncoder().encode(parts) else { return nil }
        bytes = data
    }
}

/// Finds out whether Codex can be used, without starting a conversation.
public enum CodexAccountCheck {
    /// Starts a server, checks its configuration, reads the account and ends the server.
    ///
    /// - Parameter refreshingSession: asks Codex to renew the session first. Only for a retry the user asked
    ///   for; a check that merely shows the status leaves the token alone.
    /// - Throws: only `CancellationError`.
    public static func run(refreshingSession: Bool = false) async throws -> CodexAccountStatus {
        try await run(refreshingSession: refreshingSession, launcher: CodexTransport.launcher, tracker: .shared)
    }

    static func run(refreshingSession: Bool, launcher: CodexLauncher,
                    tracker: CodexAccountTracker) async throws -> CodexAccountStatus {
        do {
            try await CodexTransport.withSession(launcher: launcher, tracker: tracker, refreshingSession: refreshingSession) { _, _ in }
            return .chatGPT
        } catch let failure as CodexFailure {
            codexLog.info("Codex account check: \(failure.logDescription, privacy: .public)")
            return status(of: failure)
        } catch {
            // Only a cancellation ends a check without a status.
            if Task.isCancelled || error is CancellationError { throw CancellationError() }
            return .unavailable
        }
    }

    /// The status to show for a check that ended with `failure`.
    static func status(of failure: CodexFailure) -> CodexAccountStatus {
        if let status = CodexAccountStatus(failure) { return status }
        switch failure {
        case .launchFailed, .processExited: return .programFailed
        default: return .unavailable
        }
    }
}

/// The next step a Codex status offers. What it does is up to the view; only `checkAgain` renews the session.
public enum CodexAccountAction: Sendable, Equatable {
    /// First check: `CodexAccountCheck.run()`.
    case check
    /// A retry the user asked for: `CodexAccountCheck.run(refreshingSession: true)`.
    case checkAgain
    /// Signs in through the browser: `CodexLogin.run`. Asks first when Codex uses another account.
    case signIn
    /// Cancels the task that runs the check or the sign-in.
    case cancel
    /// Opens the Codex CLI page.
    case install
    /// Opens the same page, for an update.
    case update
    /// Goes to the OpenAI API provider. Only offered when Codex uses an API key.
    case useOpenAIAPI

    public var title: String {
        switch self {
        case .check: return L10n.tr("codex.status.check")
        case .checkAgain: return L10n.tr("codex.status.check_again")
        case .signIn: return L10n.tr("codex.login.start")
        case .cancel: return L10n.tr("codex.status.cancel")
        case .install: return L10n.tr("provider.ui.get_codex_cli")
        case .update: return L10n.tr("codex.status.update_cli")
        case .useOpenAIAPI: return L10n.tr("codex.status.use_openai_api")
        }
    }
}

/// What to show about the Codex account, in the interface language: Glide's own words only, never account
/// data or text from the server.
public enum CodexAccountDisplay: Sendable, Equatable {
    case notChecked
    case checking
    /// A sign-in is running: Codex prepares the page, then the user is in the browser.
    case signingIn(browserOpened: Bool)
    case signInFailed(CodexLoginProblem)
    case status(CodexAccountStatus)

    /// What to run in Terminal when signing in from Glide doesn't work (`signInCommand`).
    public static let loginCommand = "codex login"

    /// Whether the account is confirmed: the only state in which Codex's models may be offered.
    public var isReady: Bool { self == .status(.chatGPT) }

    /// Whether a check or a sign-in is running.
    public var isBusy: Bool {
        switch self {
        case .checking, .signingIn: return true
        case .notChecked, .signInFailed, .status: return false
        }
    }

    /// What replacing the session of `status` means, to agree to before signing in with ChatGPT; nil when
    /// there is no other account to replace.
    public static func sessionChangeMessage(for status: CodexAccountStatus) -> String? {
        switch status {
        case .apiKey: return L10n.format("codex.login.replace.message", L10n.tr("codex.error.account.api_key"))
        case let .otherAccount(account): return L10n.format("codex.login.replace.message", name(of: account))
        default: return nil
        }
    }

    private static func name(of account: CodexOtherAccount) -> String {
        switch account {
        case .amazonBedrock: return L10n.tr("codex.error.account.bedrock")
        case .googleCloud: return L10n.tr("codex.error.account.gcp")
        case .unknown: return L10n.tr("codex.error.account.other")
        }
    }

    public var title: String {
        switch self {
        case .notChecked: return L10n.tr("codex.status.not_checked")
        case .checking: return L10n.tr("codex.status.checking")
        case .signingIn(browserOpened: false): return L10n.tr("codex.login.preparing")
        case .signingIn(browserOpened: true): return L10n.tr("codex.login.browser")
        case .signInFailed(.updateRequired): return L10n.tr("codex.status.update")
        case .signInFailed(.sessionInUse), .signInFailed(.alreadyRunning): return L10n.tr("codex.login.busy")
        case .signInFailed: return L10n.tr("codex.login.failed")
        case let .status(status):
            switch status {
            case .notInstalled: return L10n.tr("codex.status.not_installed")
            case .programFailed: return L10n.tr("codex.status.failed")
            case .updateRequired: return L10n.tr("codex.status.update")
            case .configurationRejected: return L10n.tr("codex.status.configuration")
            case .signedOut: return L10n.tr("codex.status.signed_out")
            case .chatGPT: return L10n.tr("codex.status.chatgpt")
            case .apiKey: return L10n.tr("codex.status.api_key")
            case .otherAccount: return L10n.tr("codex.status.other")
            case .unavailable: return L10n.tr("codex.status.unavailable")
            }
        }
    }

    public var detail: String {
        switch self {
        case .notChecked: return L10n.tr("codex.status.not_checked.detail")
        case .checking: return L10n.tr("codex.status.checking.detail")
        case .signingIn(browserOpened: false): return L10n.tr("codex.login.preparing.detail")
        case .signingIn(browserOpened: true): return L10n.tr("codex.login.browser.detail")
        case let .signInFailed(problem):
            switch problem {
            case .updateRequired: return L10n.tr("codex.login.problem.update")
            case .refused: return L10n.tr("codex.login.problem.refused")
            case .unsafeAddress: return L10n.tr("codex.login.problem.address")
            case .browserNotOpened: return L10n.tr("codex.login.problem.browser")
            case .browserTimedOut: return L10n.tr("codex.login.problem.timeout")
            case .notCompleted: return L10n.tr("codex.login.problem.not_completed")
            case .notConfirmed: return L10n.tr("codex.login.problem.not_confirmed")
            case .interrupted: return L10n.tr("codex.login.problem.interrupted")
            case .sessionInUse: return L10n.tr("codex.login.problem.in_use")
            case .alreadyRunning: return L10n.tr("codex.login.problem.running")
            }
        case let .status(status):
            switch status {
            case .notInstalled: return L10n.tr("codex.status.not_installed.detail")
            case .programFailed: return L10n.tr("codex.status.failed.detail")
            case .updateRequired: return L10n.tr("codex.status.update.detail")
            case let .configurationRejected(setting?): return L10n.format("codex.status.configuration.setting", setting)
            case .configurationRejected(.none): return L10n.tr("codex.status.configuration.unreadable")
            case .signedOut: return L10n.tr("codex.status.signed_out.detail")
            case .chatGPT: return L10n.tr("codex.status.chatgpt.detail")
            case .apiKey: return L10n.tr("codex.status.api_key.detail")
            case let .otherAccount(account):
                return L10n.format("codex.status.other.detail", Self.name(of: account))
            case .unavailable: return L10n.tr("codex.status.unavailable.detail")
            }
        }
    }

    /// The steps to offer, the most useful one first.
    public var actions: [CodexAccountAction] {
        switch self {
        case .notChecked: return [.check]
        case .checking, .signingIn: return [.cancel]
        case let .signInFailed(problem):
            switch problem {
            case .updateRequired: return [.update, .checkAgain]
            case .notConfirmed: return [.checkAgain, .signIn]
            case .sessionInUse, .alreadyRunning: return [.signIn]
            case .refused, .unsafeAddress, .browserNotOpened, .browserTimedOut, .notCompleted, .interrupted:
                return [.signIn, .checkAgain]
            }
        case let .status(status):
            switch status {
            case .notInstalled: return [.install, .checkAgain]
            case .updateRequired: return [.update, .checkAgain]
            case .apiKey: return [.useOpenAIAPI, .signIn, .checkAgain]
            case .signedOut, .otherAccount: return [.signIn, .checkAgain]
            case .programFailed, .configurationRejected, .chatGPT, .unavailable:
                return [.checkAgain]
            }
        }
    }

    /// The command to show next to the status, where the text refers to one.
    public var signInCommand: String? {
        switch self {
        case .signInFailed(.updateRequired), .signInFailed(.refused), .signInFailed(.unsafeAddress), .signInFailed(.browserNotOpened):
            return Self.loginCommand
        default:
            return nil
        }
    }
}
