import Foundation

/// The one server a saved API key may be sent to: provider, scheme, host and port. Stored next to the key in
/// the same Keychain item, and never contains a path, a query or credentials.
public struct KeyBinding: Codable, Sendable, Equatable {
    public let provider: String
    public let scheme: String
    /// Lowercased, without a trailing dot or IPv6 brackets.
    public let host: String
    /// The port in effect: a default port spelled out and one left out are the same.
    public let port: Int

    /// nil when `url` isn't an http(s) address with a host.
    public init?(provider: String, url: URL) {
        guard !provider.isEmpty, let scheme = url.scheme?.lowercased(),
              let defaultPort = Self.defaultPort(scheme) else { return nil }
        let host = HTTPModelConfig.normalizedHost(url).trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        guard !host.isEmpty else { return nil }
        self.provider = provider
        self.scheme = scheme
        self.host = host
        self.port = url.port ?? defaultPort
    }

    /// Reads what `encoded` wrote; nil for anything else.
    public init?(encoded data: Data) {
        guard let binding = try? JSONDecoder().decode(KeyBinding.self, from: data),
              !binding.provider.isEmpty, !binding.host.isEmpty, Self.defaultPort(binding.scheme) != nil else { return nil }
        self = binding
    }

    public var encoded: Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return try? encoder.encode(self)
    }

    /// The address as shown to the user: "https://api.example.com", "http://192.168.1.4:8000".
    public var address: String {
        let name = host.contains(":") ? "[\(host)]" : host
        return "\(scheme)://\(name)" + (port == Self.defaultPort(scheme) ? "" : ":\(port)")
    }

    private static func defaultPort(_ scheme: String) -> Int? {
        switch scheme {
        case "https": return 443
        case "http": return 80
        default: return nil
        }
    }
}

/// What a conversation is held with. Text and images collected under one identity are never sent under
/// another. Carries no key, account name or digest of one: only counters that go up when they change.
public struct ConnectionIdentity: Sendable, Equatable {
    /// A preset id, or "claude".
    public var provider: String
    /// Where requests go, without credentials or a query.
    public var destination: String
    /// Goes up whenever the provider's saved key is replaced, removed or allowed for another address.
    public var credentialRevision: UInt64
    /// `CodexAccountTracker`'s revision; 0 for other providers and until an account was read.
    public var accountRevision: UInt64

    public init(provider: String, destination: URL? = nil, credentialRevision: UInt64 = 0, accountRevision: UInt64 = 0) {
        self.provider = provider
        self.destination = destination.map(HTTPModelConfig.redactedURLString) ?? ""
        self.credentialRevision = credentialRevision
        self.accountRevision = accountRevision
    }

    /// What the user is told when a task ends because its connection changed. Codex has its own words for an account
    /// found changed before anything was sent (`CodexFailure.accountChanged`).
    static var changedMessage: String { L10n.tr("agent.error.connection_changed") }

    /// Whether a conversation started under `earlier` may go on under `current`. Not when either is unknown. The one
    /// rule for the whole package (the agent, and the app's bar before it sends words put back for the user).
    package static func continues(_ earlier: ConnectionIdentity?, _ current: ConnectionIdentity?) -> Bool {
        guard let earlier, let current else { return earlier == nil && current == nil }
        // The first account ever read is the one the conversation started with: it just wasn't known yet.
        let sameAccount = earlier.accountRevision == current.accountRevision
            || (earlier.accountRevision == 0 && current.accountRevision == 1)
        return sameAccount && earlier.provider == current.provider && earlier.destination == current.destination
            && earlier.credentialRevision == current.credentialRevision
    }
}

extension TurnResult {
    /// `terminalReason` of a turn that was not sent because the account is, or may be, another one than the
    /// conversation was held with. The session has dropped that conversation.
    public static let connectionChangedReason = "connection_changed"
    /// `terminalReason` of a turn that had gone out when the account changed: its reply can't be trusted, and what
    /// it carried belongs to the earlier account. The session has dropped that conversation.
    public static let connectionLostReason = "connection_lost"
    /// `terminalReason` of a turn that was not sent because the server didn't start or is gone, and the conversation
    /// with it. Nothing is known of the account.
    public static let connectionUnavailableReason = "connection_unavailable"

    /// Any of the three.
    var endedWithTheConnection: Bool {
        terminalReason == Self.connectionChangedReason || terminalReason == Self.connectionLostReason
            || terminalReason == Self.connectionUnavailableReason
    }
}

/// The Codex account one `HTTPModelSession` conversation belongs to, as a `CodexAccountTracker` revision.
/// Fixed when the conversation is launched, so what the user sends next goes to the account known at that
/// moment or nowhere. Read by the session, and by the request once Codex answers.
final class CodexConversationAccount: @unchecked Sendable {
    private enum Owner {
        /// No account had been read when the conversation was launched, and no answer came since.
        case undetermined
        case revision(UInt64)
        /// Codex doesn't say enough to tell accounts apart: one request, then nothing may be added to it.
        case unidentified
        case refused
    }

    enum Continuation: Equatable {
        /// Send it if Codex still has this revision (nil: there is none to compare with).
        case expect(UInt64?)
        case changed
    }

    private let lock = NSLock()
    private var owner: Owner

    init(launchedWith known: CodexAccountTracker.Snapshot = .init()) {
        owner = known.accountRevision == 0 ? .undetermined : .revision(known.accountRevision)
    }

    /// Refuses everything: the account changed, and the user hasn't started anything new since.
    static func refusing() -> CodexConversationAccount {
        let account = CodexConversationAccount()
        account.owner = .refused
        return account
    }

    /// What the next request has to find, given the last account read.
    func continuation(_ current: CodexAccountTracker.Snapshot) -> Continuation {
        lock.withLock {
            switch owner {
            case .undetermined where current.accountRevision == 0:
                return .expect(nil)
            case .undetermined where current.accountRevision == 1:
                break // The only account there has been.
            case let .revision(revision) where revision == current.accountRevision:
                break
            default:
                return .changed
            }
            // The next read counts as another account even if it isn't: there is nothing to insist on.
            if current.continuity == .uncertain {
                owner = .unidentified
                return .expect(nil)
            }
            owner = .revision(current.accountRevision)
            return .expect(current.accountRevision)
        }
    }

    /// Whether an account read since the last request shows that the conversation was held with another one. Not for
    /// an unidentified account: every read of it looks like a change, and nothing is added to its conversation anyway.
    func hasChanged(_ current: CodexAccountTracker.Snapshot) -> Bool {
        lock.withLock {
            switch owner {
            case .undetermined: return current.accountRevision > 1
            case let .revision(revision): return revision != current.accountRevision
            case .unidentified, .refused: return false
            }
        }
    }

    /// What a conversation launched without a known account (`isUndetermined`) goes on with once a turn of it ended
    /// without any answer. An account read since that can't be identified may be the one the turn went to, or not:
    /// nothing of the conversation may go anywhere again, not even the same words. Otherwise nothing is known yet.
    static func afterUnansweredTurn(_ current: CodexAccountTracker.Snapshot) -> CodexConversationAccount {
        let account = CodexConversationAccount()
        if current.continuity == .uncertain { account.owner = .unidentified }
        return account
    }

    /// Whether the conversation may belong to another account than there is now: there are signs of a change, or it
    /// went to an account nobody can tell apart from another. Then nothing may be added to it or sent again.
    func mayHaveChanged(_ current: CodexAccountTracker.Snapshot) -> Bool {
        isUnidentified || hasChanged(current)
    }

    /// Codex answered, so it had read the account. `current` was taken after that: if it is the first revision
    /// ever, it is the one that answered; anything later can't be told apart.
    func noteAnswer(_ current: CodexAccountTracker.Snapshot) {
        lock.withLock {
            guard case .undetermined = owner else { return }
            owner = current.accountRevision == 1 && current.continuity != .uncertain ? .revision(1) : .unidentified
        }
    }

    /// Nothing proves whose conversation this is: what was collected must not be sent again.
    var isUndetermined: Bool { lock.withLock { if case .undetermined = owner { return true } else { return false } } }
    var isUnidentified: Bool { lock.withLock { if case .unidentified = owner { return true } else { return false } } }
}
