import XCTest
@testable import GlideCore

final class PushToTalkTests: XCTestCase {
    func testShortTapTogglesPanelWithoutStartingVoice() {
        var sm = PushToTalkStateMachine()

        let pressEffects = sm.hotkeyPressed(pttEnabled: true)
        XCTAssertEqual(pressEffects, [.scheduleHoldTimer(sessionID: 1)])
        XCTAssertEqual(sm.state, .pendingHold(sessionID: 1))
        XCTAssertTrue(sm.isKeyDown)

        let releaseEffects = sm.hotkeyReleased()
        XCTAssertEqual(releaseEffects, [.cancelHoldTimer, .togglePanel])
        XCTAssertEqual(sm.state, .idle)
        XCTAssertFalse(sm.isKeyDown)

        // Late timer fire after tap release is ignored.
        XCTAssertEqual(sm.holdThresholdElapsed(sessionID: 1), [])
    }

    func testHoldStartsListeningAndReleaseCommitsOnce() {
        var sm = PushToTalkStateMachine()

        XCTAssertEqual(sm.hotkeyPressed(pttEnabled: true), [.scheduleHoldTimer(sessionID: 1)])
        XCTAssertEqual(sm.holdThresholdElapsed(sessionID: 1), [.beginListening(sessionID: 1)])
        XCTAssertEqual(sm.state, .starting(sessionID: 1))
        XCTAssertTrue(sm.isListeningOrStarting)

        XCTAssertEqual(sm.listeningStarted(sessionID: 1), [])
        XCTAssertEqual(sm.state, .recording(sessionID: 1))
        XCTAssertTrue(sm.isListeningOrStarting)

        XCTAssertEqual(sm.hotkeyReleased(), [.commitListening(sessionID: 1)])
        XCTAssertEqual(sm.state, .idle)
        XCTAssertFalse(sm.isKeyDown)

        // Duplicate release signal (e.g. modifier up + key up) must not double-commit.
        XCTAssertEqual(sm.hotkeyReleased(), [])
    }

    func testKeyRepeatsAreIgnoredWhileHeld() {
        var sm = PushToTalkStateMachine()

        XCTAssertEqual(sm.hotkeyPressed(pttEnabled: true), [.scheduleHoldTimer(sessionID: 1)])
        XCTAssertEqual(sm.hotkeyPressed(pttEnabled: true), [])
        XCTAssertEqual(sm.holdThresholdElapsed(sessionID: 1), [.beginListening(sessionID: 1)])
        XCTAssertEqual(sm.hotkeyPressed(pttEnabled: true), [])
        XCTAssertEqual(sm.listeningStarted(sessionID: 1), [])
        XCTAssertEqual(sm.hotkeyPressed(pttEnabled: true), [])
        XCTAssertEqual(sm.state, .recording(sessionID: 1))
    }

    func testReleaseDuringAsyncStartCancelsAndRejectsLateStart() {
        var sm = PushToTalkStateMachine()

        _ = sm.hotkeyPressed(pttEnabled: true)
        _ = sm.holdThresholdElapsed(sessionID: 1)
        XCTAssertEqual(sm.state, .starting(sessionID: 1))

        // User releases key before SpeechListener.start() finishes.
        XCTAssertEqual(sm.hotkeyReleased(), [.cancelListening(sessionID: 1)])
        XCTAssertEqual(sm.state, .idle)
        XCTAssertFalse(sm.isKeyDown)

        // If the async start finishes late anyway, the state machine immediately cancels it.
        XCTAssertEqual(sm.listeningStarted(sessionID: 1), [.cancelListening(sessionID: 1)])
        XCTAssertEqual(sm.state, .idle)
    }

    func testFailureDuringStartResetsSessionWithoutTogglingOnLaterRelease() {
        var sm = PushToTalkStateMachine()

        _ = sm.hotkeyPressed(pttEnabled: true)
        _ = sm.holdThresholdElapsed(sessionID: 1)
        XCTAssertEqual(sm.listeningFailed(sessionID: 1), [])
        XCTAssertEqual(sm.state, .idle)
        XCTAssertTrue(sm.isKeyDown)

        // Releasing after an error must not toggle the panel or commit anything.
        XCTAssertEqual(sm.hotkeyReleased(), [])
        XCTAssertFalse(sm.isKeyDown)
    }

    func testCancelDuringHoldPreventsCommitAndTogglingOnRelease() {
        var sm = PushToTalkStateMachine()

        _ = sm.hotkeyPressed(pttEnabled: true)
        _ = sm.holdThresholdElapsed(sessionID: 1)
        _ = sm.listeningStarted(sessionID: 1)

        XCTAssertEqual(sm.cancel(), [.cancelListening(sessionID: 1)])
        XCTAssertEqual(sm.state, .idle)
        XCTAssertTrue(sm.isKeyDown)

        // Releasing the still-held shortcut after Escape cancels must do nothing.
        XCTAssertEqual(sm.hotkeyReleased(), [])
        XCTAssertFalse(sm.isKeyDown)

        // Subsequent press starts a fresh session.
        XCTAssertEqual(sm.hotkeyPressed(pttEnabled: true), [.scheduleHoldTimer(sessionID: 2)])
    }

    func testCancelDuringPendingHoldPreventsVoiceAndToggle() {
        var sm = PushToTalkStateMachine()

        _ = sm.hotkeyPressed(pttEnabled: true)
        XCTAssertEqual(sm.cancel(), [.cancelHoldTimer])
        XCTAssertEqual(sm.holdThresholdElapsed(sessionID: 1), [])
        XCTAssertEqual(sm.hotkeyReleased(), [])
    }

    func testManualVoiceToggleCommitsActivePTTWithoutDoubleActionOnRelease() {
        var sm = PushToTalkStateMachine()

        _ = sm.hotkeyPressed(pttEnabled: true)
        _ = sm.holdThresholdElapsed(sessionID: 1)
        _ = sm.listeningStarted(sessionID: 1)

        XCTAssertEqual(sm.manualVoiceStoppedOrCommitted(), [.commitListening(sessionID: 1)])
        XCTAssertEqual(sm.state, .idle)
        XCTAssertEqual(sm.hotkeyReleased(), [])
    }

    func testDisabledPTTOpensPanelImmediatelyOnPress() {
        var sm = PushToTalkStateMachine()

        XCTAssertEqual(sm.hotkeyPressed(pttEnabled: false), [.togglePanel])
        XCTAssertEqual(sm.hotkeyPressed(pttEnabled: false), [])
        XCTAssertEqual(sm.hotkeyReleased(), [])
        XCTAssertEqual(sm.state, .idle)
    }

    func testConsecutivePTTSessionsProduceDistinctSessionIDs() {
        var sm = PushToTalkStateMachine()

        XCTAssertEqual(sm.hotkeyPressed(pttEnabled: true), [.scheduleHoldTimer(sessionID: 1)])
        XCTAssertEqual(sm.holdThresholdElapsed(sessionID: 1), [.beginListening(sessionID: 1)])
        XCTAssertEqual(sm.listeningStarted(sessionID: 1), [])
        XCTAssertEqual(sm.hotkeyReleased(), [.commitListening(sessionID: 1)])

        XCTAssertEqual(sm.hotkeyPressed(pttEnabled: true), [.scheduleHoldTimer(sessionID: 2)])
        XCTAssertEqual(sm.holdThresholdElapsed(sessionID: 2), [.beginListening(sessionID: 2)])
        XCTAssertEqual(sm.listeningStarted(sessionID: 2), [])
        XCTAssertEqual(sm.hotkeyReleased(), [.commitListening(sessionID: 2)])
    }

    func testResetAllClearsKeyDownAndActiveSession() {
        var sm = PushToTalkStateMachine()
        _ = sm.hotkeyPressed(pttEnabled: true)
        _ = sm.holdThresholdElapsed(sessionID: 1)

        XCTAssertEqual(sm.resetAll(), [.cancelListening(sessionID: 1)])
        XCTAssertEqual(sm.state, .idle)
        XCTAssertFalse(sm.isKeyDown)
    }
}
