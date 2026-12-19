import XCTest
@testable import GlideCore

final class UtteranceEndTests: XCTestCase {
    func testOpenEndingsAskForMoreSilence() {
        for word in ["i", "ale", "że", "oraz", "albo", "bo", "w", "na", "do", "z"] {
            XCTAssertTrue(UtteranceEnd.looksUnfinished("Zapisz to \(word)"), word)
            XCTAssertTrue(UtteranceEnd.looksUnfinished("zapisz to \(word.uppercased())."), "the model adds punctuation: \(word)")
        }
        for text in ["", "  ", "Zapisz to.", "i potem zapisz", "Pokaż ekrani", "Otwórz na dole okno"] {
            XCTAssertFalse(UtteranceEnd.looksUnfinished(text), text)
        }
    }

    func testTheModelsWordsDecideOverAppleWhichLags() {
        func check(_ live: String, _ decoded: String?, _ silence: Double, _ reason: UtteranceEnd.Reason, line: UInt = #line) {
            let end = UtteranceEnd.required(live: live, decoded: decoded)
            XCTAssertEqual(end.silence, silence, line: line)
            XCTAssertEqual(end.reason, reason, line: line)
        }
        check("zapisz", "Zapisz to.", 0.6, .silence)
        check("zapisz to i", "Zapisz to i pokaż.", 0.6, .silence) // Apple is a word behind.
        check("zapisz to", "Zapisz to i", 1.2, .conjunction)
        check("zapisz to i", "Zapisz to.", 1.2, .conjunction) // The model tidied the dangling word away.
        check("zapisz to i", nil, 1.2, .conjunction)
        check("zapisz to", nil, 0.6, .silence)
    }
}
