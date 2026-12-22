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
    /// A real listener, for the tests about the recipient of the voice (R6).
    private var rig: ConversationRig?

    override func tearDown() async throws {
        await rig?.cleanUp()
        rig = nil
    }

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

    // MARK: Recipient of the voice (R6), with a real listener

    private func startSession(_ gate: VoiceStartGate, _ rig: ConversationRig) -> (UInt64, Task<Bool, Error>) {
        let token = gate.claim()
        let task = Task { @MainActor in
            try await gate.run(token, start: { try await rig.speech.start(mode: .continuous) },
                               isListening: { rig.speech.isListening },
                               stop: { rig.speech.stop() })
        }
        return (token, task)
    }

    /// A start without the user's answer reaches whoever pressed, so the bar can say why; nothing is stopped.
    func testAStartWithoutAnAnswerReachesTheCallerAndStopsNothing() async throws {
        let rig = try ConversationRig(appleSpeech: .undecided)
        self.rig = rig
        let gate = VoiceStartGate()
        var stops = 0
        let token = gate.claim()
        do {
            _ = try await gate.run(token, start: { try await rig.speech.start(mode: .continuous) },
                                   isListening: { rig.speech.isListening },
                                   stop: { stops += 1; rig.speech.stop() })
            XCTFail("a start without an answer went on")
        } catch SpeechListenerError.appleSpeechConsentRequired {
            // Refused before anything was asked of macOS.
        } catch {
            XCTFail("expected appleSpeechConsentRequired, got \(error)")
        }
        XCTAssertTrue(gate.owns(token))
        XCTAssertEqual(stops, 0)
        XCTAssertFalse(rig.speech.isListening)
        XCTAssertEqual(rig.microphonesOpened, 0)
    }

    /// The answer is withdrawn while a conversation sets up its recognizer and given again at once; the user starts
    /// again. The first start, coming back last, neither listens nor stops the newer session, whose words go out.
    func testARevocationDuringAStartLeavesTheNewerSessionListening() async throws {
        let rig = try ConversationRig(mode: .fixed)
        self.rig = rig
        let gate = VoiceStartGate()
        rig.holdsRecognizerSetup = true

        let (_, first) = startSession(gate, rig)
        try await rig.waitForSetups(1)
        rig.settings.setAppleSpeechConsent(.denied)
        XCTAssertFalse(rig.speech.isListening)
        rig.settings.setAppleSpeechConsent(.granted)

        let (_, second) = startSession(gate, rig)
        try await rig.waitForSetups(2)
        try rig.resumeSetup(at: 1) // The newer start finishes first.
        let secondGoesOn = try await second.value
        XCTAssertTrue(secondGoesOn)
        try rig.resumeSetup(at: 0) // The revoked one comes back late.
        if case .success(let firstGoesOn) = await first.result { XCTAssertFalse(firstGoesOn) }
        XCTAssertTrue(rig.speech.isListening, "the newer session keeps listening")
        XCTAssertEqual(rig.microphonesOpened, 1, "only the newer session opened a microphone")

        try await rig.listen(0.3)
        try await rig.say("pokaż notatki")
        try await rig.listen(3)
        XCTAssertEqual(rig.texts, ["pokaż notatki"])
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
