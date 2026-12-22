#if compiler(>=6.2)
import XCTest
@testable import Glide

/// The next utterance's analyzer starts reading its queued audio only for the utterance it was made for, while its
/// engine exists and hasn't ended. No SpeechAnalyzer, microphone or model is made here.
final class AnalyzerSpeechEngineTests: XCTestCase {
    func testAnAnalyzerStartsOnlyForItsOwnUtteranceOfALiveEngine() throws {
        guard #available(macOS 26, *) else { throw XCTSkip("SpeechAnalyzer needs macOS 26") }
        XCTAssertTrue(AnalyzerSpeechEngine.mayStartAnalyzer(ownerAlive: true, ended: false, startedFor: 3, current: 3))
    }

    func testAnEndedReplacedOrGoneEngineNeverStartsTheLateAnalyzer() throws {
        guard #available(macOS 26, *) else { throw XCTSkip("SpeechAnalyzer needs macOS 26") }
        // `end`, or the consent withdrawn, while the analyzer was preparing.
        XCTAssertFalse(AnalyzerSpeechEngine.mayStartAnalyzer(ownerAlive: true, ended: true, startedFor: 3, current: 3))
        // The utterance was replaced by the next one meanwhile.
        XCTAssertFalse(AnalyzerSpeechEngine.mayStartAnalyzer(ownerAlive: true, ended: false, startedFor: 3, current: 4))
        // The engine is gone.
        XCTAssertFalse(AnalyzerSpeechEngine.mayStartAnalyzer(ownerAlive: false, ended: false, startedFor: 3, current: 3))
    }
}
#endif
