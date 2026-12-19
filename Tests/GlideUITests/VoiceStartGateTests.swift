import XCTest
@testable import Glide

/// A recognizer with SpeechListener's start/stop semantics: `start` suspends (permission prompt, model
/// setup) until the test resumes it, then listens only if no `stop` or newer `start` came meanwhile.
@MainActor
private final class FakeRecognizer {
    private(set) var isListening = false
    private(set) var stopCalls = 0
    private var startToken = 0
    private var pending: [CheckedContinuation<Void, Never>] = []

    var pendingStarts: Int { pending.count }

    func start() async {
        if isListening { stop() }
        startToken += 1
        let token = startToken
        await withCheckedContinuation { pending.append($0) }
        guard token == startToken, !Task.isCancelled else { return }
        isListening = true
    }

    func stop() {
        stopCalls += 1
        startToken += 1
        isListening = false
    }

    func resumeStart(at index: Int) {
        pending.remove(at: index).resume()
    }
}

@MainActor
final class VoiceStartGateTests: XCTestCase {
    private func waitForPendingStarts(_ recognizer: FakeRecognizer, count: Int) async {
        for _ in 0..<200 where recognizer.pendingStarts < count { await Task.yield() }
        XCTAssertEqual(recognizer.pendingStarts, count)
    }

    private func startSession(_ gate: VoiceStartGate, _ recognizer: FakeRecognizer) -> (UInt64, Task<Bool, Error>) {
        let token = gate.claim()
        let task = Task { @MainActor in
            try await gate.run(token, start: { await recognizer.start() },
                               isListening: { recognizer.isListening },
                               stop: { recognizer.stop() })
        }
        return (token, task)
    }

    /// Push-to-talk: hold, release before the recognizer is up (cancel), hold again. The first start comes
    /// back last. Before the fix it called `stop()` and ended the second hold's listening.
    func testLateCancelledStartDoesNotStopTheNewerSession() async throws {
        let gate = VoiceStartGate()
        let recognizer = FakeRecognizer()

        let (_, first) = startSession(gate, recognizer)
        await waitForPendingStarts(recognizer, count: 1)
        // Release: cancelPTTListening cancels the task, claims the gate and stops the recognizer.
        first.cancel()
        gate.claim()
        recognizer.stop()

        let (_, second) = startSession(gate, recognizer)
        await waitForPendingStarts(recognizer, count: 2)
        recognizer.resumeStart(at: 1) // the second start finishes first
        let secondGoesOn = try await second.value
        XCTAssertTrue(secondGoesOn)
        XCTAssertTrue(recognizer.isListening)

        recognizer.resumeStart(at: 0) // the first one comes back late
        let firstGoesOn = try await first.value
        XCTAssertFalse(firstGoesOn)
        XCTAssertTrue(recognizer.isListening, "the newer session keeps listening")
        XCTAssertEqual(recognizer.stopCalls, 1, "only the explicit stop on release")
    }

    /// ⌘D starts continuous listening; a push-to-talk hold takes over before it is up. The continuous start
    /// coming back must not stop the push-to-talk recognizer.
    func testSupersededManualStartLeavesPushToTalkListening() async throws {
        let gate = VoiceStartGate()
        let recognizer = FakeRecognizer()

        let (_, manual) = startSession(gate, recognizer)
        await waitForPendingStarts(recognizer, count: 1)
        let (_, pushToTalk) = startSession(gate, recognizer)
        await waitForPendingStarts(recognizer, count: 2)

        recognizer.resumeStart(at: 1)
        let pushToTalkGoesOn = try await pushToTalk.value
        XCTAssertTrue(pushToTalkGoesOn)
        recognizer.resumeStart(at: 0)
        let manualGoesOn = try await manual.value
        XCTAssertFalse(manualGoesOn)
        XCTAssertTrue(recognizer.isListening)
        XCTAssertEqual(recognizer.stopCalls, 0)
    }

    /// A cancelled start that is still the newest owner stops what it started.
    func testCancelledStartThatStillOwnsTheRecognizerStopsIt() async throws {
        let gate = VoiceStartGate()
        var listening = false
        var stops = 0
        let token = gate.claim()
        let task = Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            return try await gate.run(token, start: { listening = true },
                                      isListening: { listening }, stop: { stops += 1; listening = false })
        }
        let goesOn = try await task.value
        XCTAssertFalse(goesOn)
        XCTAssertEqual(stops, 1)
        XCTAssertFalse(listening)
    }

    func testEveryClaimSupersedesTheLastOwner() {
        let gate = VoiceStartGate()
        let first = gate.claim()
        XCTAssertTrue(gate.owns(first))
        let second = gate.claim()
        XCTAssertFalse(gate.owns(first))
        XCTAssertTrue(gate.owns(second))
    }
}
