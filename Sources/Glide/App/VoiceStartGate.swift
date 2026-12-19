import Foundation

/// Decides which voice start may still touch the recognizer.
///
/// Starting the recognizer awaits permission prompts and model setup, so a start can finish after the user
/// already cancelled it and began a newer session (another hold of the push-to-talk shortcut, or ⌘D). Every
/// start and every explicit stop claims a new token; a start that comes back only goes on, or stops the
/// recognizer, while its token is still the current one. A superseded start leaves the recognizer alone:
/// it belongs to the newer session, and stopping it would end that session's listening.
@MainActor
final class VoiceStartGate {
    private(set) var current: UInt64 = 0

    /// A new owner: a session that starts, or an explicit stop/cancel.
    @discardableResult
    func claim() -> UInt64 {
        current &+= 1
        return current
    }

    func owns(_ token: UInt64) -> Bool { token == current }

    /// Runs `start` for the session holding `token`. Returns true when that session is still the current one
    /// and should go on. A cancelled task that still owns the recognizer stops it; a superseded one never does.
    func run(_ token: UInt64,
             start: () async throws -> Void,
             isListening: () -> Bool,
             stop: () -> Void) async throws -> Bool {
        try await start()
        guard owns(token) else { return false }
        if Task.isCancelled {
            if isListening() { stop() }
            return false
        }
        return true
    }
}
