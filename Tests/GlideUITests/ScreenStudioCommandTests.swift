import XCTest
@testable import Glide

final class ScreenStudioCommandTests: XCTestCase {

    func testCanonicalPhrases() {
        XCTAssertEqual(ScreenStudioCommand.parse("Rozpocznij nagrywanie"), .start)
        XCTAssertEqual(ScreenStudioCommand.parse("Wstrzymaj nagrywanie"), .pause)
        XCTAssertEqual(ScreenStudioCommand.parse("Wznów nagrywanie"), .resume)
        XCTAssertEqual(ScreenStudioCommand.parse("Dodaj marker"), .marker)
        XCTAssertEqual(ScreenStudioCommand.parse("Zakończ nagrywanie"), .finish)
        XCTAssertEqual(ScreenStudioCommand.parse("Status nagrywania"), .status)
        XCTAssertEqual(ScreenStudioCommand.parse("Pokaż panel Screen Studio"), .openControls)
    }

    func testSpeechToTextVariants() {
        XCTAssertEqual(ScreenStudioCommand.parse("rozpocznij nagrywanie."), .start)
        XCTAssertEqual(ScreenStudioCommand.parse("  ROZPOCZNIJ   NAGRYWANIE!  "), .start)
        XCTAssertEqual(ScreenStudioCommand.parse("zacznij nagrywanie"), .start)
        XCTAssertEqual(ScreenStudioCommand.parse("wznow nagrywanie"), .resume)
        XCTAssertEqual(ScreenStudioCommand.parse("zakoncz nagrywanie"), .finish)
        XCTAssertEqual(ScreenStudioCommand.parse("Zakończ nagranie."), .finish)
        XCTAssertEqual(ScreenStudioCommand.parse("Dodaj marker, proszę."), .marker)
        XCTAssertEqual(ScreenStudioCommand.parse("Proszę wstrzymać"), nil)
        XCTAssertEqual(ScreenStudioCommand.parse("proszę wstrzymaj nagrywanie"), .pause)
        XCTAssertEqual(ScreenStudioCommand.parse("Zatrzymaj nagrywanie"), .pause)
        XCTAssertEqual(ScreenStudioCommand.parse("Rozpocznij nagrywanie w Screen Studio"), .start)
        XCTAssertEqual(ScreenStudioCommand.parse("Zakończ nagrywanie w skrin studio"), .finish)
        XCTAssertEqual(ScreenStudioCommand.parse("pokaz panel screenstudio"), .openControls)
        XCTAssertEqual(ScreenStudioCommand.parse("Otwórz panel Screen Studia"), .openControls)
        XCTAssertEqual(ScreenStudioCommand.parse("Postaw marker tutaj"), .marker)
        XCTAssertEqual(ScreenStudioCommand.parse("Zakończ nagrywanie teraz"), .finish)
        XCTAssertEqual(ScreenStudioCommand.parse("Jaki jest status nagrywania?"), .status)
    }

    func testBareWordsNeverTrigger() {
        for text in ["tak", "Tak.", "stop", "Stop!", "start", "nagrywanie", "zakończ", "pauza", "marker", "wznów",
                     "screen studio", "proszę", "", "   ", "..."] {
            XCTAssertNil(ScreenStudioCommand.parse(text), text)
        }
    }

    func testNegationsDoNotTrigger() {
        for text in ["Nie rozpoczynaj nagrywania", "nie zakończ nagrywanie", "Nie, zakończ nagrywanie",
                     "zakończ nagrywanie nie", "nigdy nie dodaj marker"] {
            XCTAssertNil(ScreenStudioCommand.parse(text), text)
        }
    }

    func testQuotedPhrasesDoNotTrigger() {
        for text in ["„Zakończ nagrywanie”", "\"rozpocznij nagrywanie\"", "'dodaj marker'", "«wstrzymaj nagrywanie»",
                     "napisz zakończ nagrywanie", "cytuję zakończ nagrywanie", "zakończ nagrywanie w cudzysłowie"] {
            XCTAssertNil(ScreenStudioCommand.parse(text), text)
        }
    }

    func testPhraseInsideLongerSentenceDoesNotTrigger() {
        for text in [
            "rozpocznij nagrywanie i wyślij maila do Anny",
            "kiedy skończę to zakończ nagrywanie",
            "wczoraj zapomniałem zakończ nagrywanie",
            "zakończ nagrywanie dźwięku w Audacity",
            "dodaj marker do dokumentu",
            String(repeating: "zakończ nagrywanie ", count: 6),
        ] {
            XCTAssertNil(ScreenStudioCommand.parse(text), text)
        }
    }

    func testNormalizationFoldsPolishLetters() {
        XCTAssertEqual(ScreenStudioCommand.normalizedWords("Wznów, ŁĄKA ŻÓŁĆ"), ["wznow", "laka", "zolc"])
        XCTAssertEqual(ScreenStudioCommand.normalizedWords("Screen-Studio"), ["screen", "studio"])
    }
}
