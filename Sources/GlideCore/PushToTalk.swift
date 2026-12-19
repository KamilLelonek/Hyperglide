import Foundation

public enum PushToTalkTuning {
    /// How long the global shortcut must be held before entering Push-to-Talk instead of toggling the panel.
    public static let holdThreshold: Duration = .milliseconds(200)
}

public enum PushToTalkState: Equatable, Sendable {
    case idle
    case pendingHold(sessionID: UInt64)
    case starting(sessionID: UInt64)
    case recording(sessionID: UInt64)
}

public enum PushToTalkEffect: Equatable, Sendable {
    case scheduleHoldTimer(sessionID: UInt64)
    case cancelHoldTimer
    case togglePanel
    case beginListening(sessionID: UInt64)
    case cancelListening(sessionID: UInt64)
    case commitListening(sessionID: UInt64)
}

/// Pure state machine coordinating short-press panel toggling vs hold-to-talk (PTT) on a global shortcut.
///
/// Handles key auto-repeats, duplicate release signals, async audio/recognizer startup,
/// early release during startup, and explicit cancellation without leaving a microphone open.
public struct PushToTalkStateMachine: Sendable {
    public private(set) var state: PushToTalkState = .idle
    public private(set) var isKeyDown = false
    private var nextSessionID: UInt64 = 0

    public init() {}

    public var isSessionActive: Bool { state != .idle }

    public var isListeningOrStarting: Bool {
        switch state {
        case .starting, .recording: return true
        case .idle, .pendingHold: return false
        }
    }

    public mutating func hotkeyPressed(pttEnabled: Bool) -> [PushToTalkEffect] {
        guard !isKeyDown else { return [] }
        isKeyDown = true

        guard pttEnabled else {
            return [.togglePanel]
        }

        var effects: [PushToTalkEffect] = []
        switch state {
        case .idle:
            break
        case .pendingHold:
            effects.append(.cancelHoldTimer)
        case .starting(let oldID), .recording(let oldID):
            effects.append(.cancelListening(sessionID: oldID))
        }

        nextSessionID &+= 1
        if nextSessionID == 0 { nextSessionID = 1 }
        let sessionID = nextSessionID
        state = .pendingHold(sessionID: sessionID)
        effects.append(.scheduleHoldTimer(sessionID: sessionID))
        return effects
    }

    public mutating func holdThresholdElapsed(sessionID: UInt64) -> [PushToTalkEffect] {
        guard isKeyDown, state == .pendingHold(sessionID: sessionID) else { return [] }
        state = .starting(sessionID: sessionID)
        return [.beginListening(sessionID: sessionID)]
    }

    public mutating func listeningStarted(sessionID: UInt64) -> [PushToTalkEffect] {
        guard state == .starting(sessionID: sessionID) else {
            return [.cancelListening(sessionID: sessionID)]
        }
        guard isKeyDown else {
            state = .idle
            return [.cancelListening(sessionID: sessionID)]
        }
        state = .recording(sessionID: sessionID)
        return []
    }

    public mutating func listeningFailed(sessionID: UInt64) -> [PushToTalkEffect] {
        switch state {
        case .starting(let id) where id == sessionID,
             .recording(let id) where id == sessionID:
            state = .idle
            return []
        default:
            return []
        }
    }

    public mutating func hotkeyReleased() -> [PushToTalkEffect] {
        guard isKeyDown else { return [] }
        isKeyDown = false

        switch state {
        case .idle:
            return []
        case .pendingHold:
            state = .idle
            return [.cancelHoldTimer, .togglePanel]
        case .starting(let sessionID):
            state = .idle
            return [.cancelListening(sessionID: sessionID)]
        case .recording(let sessionID):
            state = .idle
            return [.commitListening(sessionID: sessionID)]
        }
    }

    /// Cancels any active or pending PTT session without committing speech.
    /// Keeps `isKeyDown` unchanged so a later physical release does not toggle the panel.
    public mutating func cancel() -> [PushToTalkEffect] {
        switch state {
        case .idle:
            return []
        case .pendingHold:
            state = .idle
            return [.cancelHoldTimer]
        case .starting(let sessionID), .recording(let sessionID):
            state = .idle
            return [.cancelListening(sessionID: sessionID)]
        }
    }

    /// Stops or commits the current PTT session when the user clicks the listening control or presses ⌘D.
    public mutating func manualVoiceStoppedOrCommitted() -> [PushToTalkEffect] {
        switch state {
        case .idle:
            return []
        case .pendingHold:
            state = .idle
            return [.cancelHoldTimer]
        case .starting(let sessionID):
            state = .idle
            return [.cancelListening(sessionID: sessionID)]
        case .recording(let sessionID):
            state = .idle
            return [.commitListening(sessionID: sessionID)]
        }
    }

    /// Full reset (e.g. system sleep, hotkey reconfiguration, or app shutdown).
    public mutating func resetAll() -> [PushToTalkEffect] {
        isKeyDown = false
        return cancel()
    }
}
