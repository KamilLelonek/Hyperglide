import Foundation
import XCTest
@testable import Glide

/// Recognition required to stay on this Mac keeps that requirement: no failure retries it without.
final class LegacySpeechEngineTests: XCTestCase {
    private func failure(_ code: Int, domain: String = "kLSRErrorDomain") -> SpeechTaskFailure {
        SpeechTaskFailure(NSError(domain: domain, code: code))
    }

    private func restarts(_ failure: SpeechTaskFailure, onDeviceOnly: Bool, rapidFailures: Int = 0,
                          authorized: Bool = true, available: Bool = true) -> Bool {
        LegacySpeechEngine.shouldRestart(after: failure, onDeviceOnly: onDeviceOnly, rapidFailures: rapidFailures,
                                         authorized: authorized, recognizerAvailable: available)
    }

    func testAMissingModelOnThisMacStopsInsteadOfMovingToTheServers() {
        for code in [102, 300] {
            XCTAssertFalse(restarts(failure(code), onDeviceOnly: true), "kLSRErrorDomain \(code)")
        }
    }

    func testRapidFailuresOnThisMacRetryHereThenStop() {
        let dropped = failure(1110)
        for count in 0..<4 {
            XCTAssertTrue(restarts(dropped, onDeviceOnly: true, rapidFailures: count), "\(count) in a row")
        }
        XCTAssertFalse(restarts(dropped, onDeviceOnly: true, rapidFailures: 4))
    }

    /// Made without the requirement from the start (no model here): the same errors keep their usual retries.
    func testRecognitionMadeWithoutTheRequirementKeepsItsRetries() {
        XCTAssertTrue(restarts(failure(102), onDeviceOnly: false))
        XCTAssertTrue(restarts(failure(1110), onDeviceOnly: false, rapidFailures: 3))
        XCTAssertFalse(restarts(failure(1110), onDeviceOnly: false, rapidFailures: 4))
    }

    /// Checked before every new task: recognition that had to stay here stops once this Mac can't do it any more.
    func testATaskThatMustStayHereBeginsOnlyWhileThisMacSupportsIt() {
        XCTAssertTrue(LegacySpeechEngine.mayBeginTask(onDeviceOnly: true, supportsOnDevice: true))
        XCTAssertFalse(LegacySpeechEngine.mayBeginTask(onDeviceOnly: true, supportsOnDevice: false))
        // Made without the requirement (no model here from the start): unchanged.
        XCTAssertTrue(LegacySpeechEngine.mayBeginTask(onDeviceOnly: false, supportsOnDevice: false))
        XCTAssertTrue(LegacySpeechEngine.mayBeginTask(onDeviceOnly: false, supportsOnDevice: true))
    }

    func testFatalErrorsAndLostPermissionStopOnEitherRoute() {
        for onDeviceOnly in [true, false] {
            XCTAssertFalse(restarts(failure(201), onDeviceOnly: onDeviceOnly), "Siri and Dictation off")
            XCTAssertFalse(restarts(failure(1110), onDeviceOnly: onDeviceOnly, authorized: false))
            XCTAssertFalse(restarts(failure(1110), onDeviceOnly: onDeviceOnly, available: false))
        }
    }
}
