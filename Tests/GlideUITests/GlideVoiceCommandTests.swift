import XCTest
@testable import Glide

final class GlideVoiceCommandTests: XCTestCase {

    // MARK: - Model Selection

    func testAstra63CommandsAndPurposeSuffixes() {
        let astraCommands = [
            "zmień model na Astrę",
            "Zmień model na Astrę.",
            "przełącz model na Astrę",
            "ustaw model na Astrę",
            "włącz Astrę",
            "wlacz astre",
            "przełącz na Astrę",
            "przełącz model na Astrę do analizy wideo",
            "ustaw model na Astrę do analizy dźwięku",
            "zmień model na Astrę do analizy wideo/dźwięku",
            "ustaw model na Astrę pod analizę wideo i dźwięku",
            "przełącz na Astrę pod analizę audio i wideo",
            "zmień model na GPT-6.3-Astra",
            "przełącz na GPT 6,3 Astrę",
            "ustaw model na Codex GPT 6.3 Astra",
        ]
        for input in astraCommands {
            XCTAssertEqual(GlideVoiceCommand.parse(input), .selectModel("codex/gpt-6.3-astra"), "Failed for: \(input)")
        }
    }

    func testClaudeModelsAndPolishDeclensions() {
        XCTAssertEqual(GlideVoiceCommand.parse("wróć do Sonneta"), .selectModel("sonnet"))
        XCTAssertEqual(GlideVoiceCommand.parse("wroc do soneta."), .selectModel("sonnet"))
        XCTAssertEqual(GlideVoiceCommand.parse("przełącz na Sonnet"), .selectModel("sonnet"))
        XCTAssertEqual(GlideVoiceCommand.parse("włącz Claude Sonneta"), .selectModel("sonnet"))

        XCTAssertEqual(GlideVoiceCommand.parse("przełącz na Opusa"), .selectModel("opus"))
        XCTAssertEqual(GlideVoiceCommand.parse("zmień model na Opus"), .selectModel("opus"))
        XCTAssertEqual(GlideVoiceCommand.parse("wróć do Opusa"), .selectModel("opus"))

        XCTAssertEqual(GlideVoiceCommand.parse("przełącz na Haiku"), .selectModel("haiku"))
        XCTAssertEqual(GlideVoiceCommand.parse("przełącz na hajku"), .selectModel("haiku"))
        XCTAssertEqual(GlideVoiceCommand.parse("ustaw model na Claude Haiku"), .selectModel("haiku"))
    }

    func testExactGPT62SolAndAstra() {
        XCTAssertEqual(GlideVoiceCommand.parse("zmień model na GPT-6.2 Sol"), .selectModel("codex/gpt-6.2-sol"))
        XCTAssertEqual(GlideVoiceCommand.parse("przełącz na GPT 6,2 Sola"), .selectModel("codex/gpt-6.2-sol"))
        XCTAssertEqual(GlideVoiceCommand.parse("ustaw model na GPT-6.2 Astra"), .selectModel("codex/gpt-6.2-astra"))
        XCTAssertEqual(GlideVoiceCommand.parse("przełącz na GPT 6.2 Astrę"), .selectModel("codex/gpt-6.2-astra"))

        // Ambiguous or non-exact 6.2 requests fall back to the normal model.
        XCTAssertNil(GlideVoiceCommand.parse("zmień model na Sol"))
        XCTAssertNil(GlideVoiceCommand.parse("przełącz na Sola"))
        XCTAssertNil(GlideVoiceCommand.parse("zmień model na GPT-6.2"))
        XCTAssertNil(GlideVoiceCommand.parse("zmień model na GPT-4"))
    }

    // MARK: - Effort

    func testEffortCommands() {
        XCTAssertEqual(GlideVoiceCommand.parse("Ustaw effort na ultra"), .effort("ultra"))
        XCTAssertEqual(GlideVoiceCommand.parse("Ustaw effort na persistent"), .effort("persistent"))
        XCTAssertEqual(GlideVoiceCommand.parse("ustaw effort na high"), .effort("high"))
        XCTAssertEqual(GlideVoiceCommand.parse("ustaw effort na wysoki"), .effort("high"))
        XCTAssertEqual(GlideVoiceCommand.parse("ustaw wysoki effort"), .effort("high"))
        XCTAssertEqual(GlideVoiceCommand.parse("ustaw effort na średni"), .effort("medium"))
        XCTAssertEqual(GlideVoiceCommand.parse("ustaw efort na sredni."), .effort("medium"))
        XCTAssertEqual(GlideVoiceCommand.parse("zmień effort na medium"), .effort("medium"))
        XCTAssertEqual(GlideVoiceCommand.parse("ustaw effort na niski"), .effort("low"))
        XCTAssertEqual(GlideVoiceCommand.parse("ustaw effort na low"), .effort("low"))
        XCTAssertEqual(GlideVoiceCommand.parse("ustaw poziom effortu na bardzo wysoki"), .effort("xhigh"))
        XCTAssertEqual(GlideVoiceCommand.parse("ustaw effort na xhigh"), .effort("xhigh"))
        XCTAssertEqual(GlideVoiceCommand.parse("ustaw effort na maksymalny"), .effort("max"))
        XCTAssertEqual(GlideVoiceCommand.parse("effort max"), .effort("max"))
    }

    // MARK: - Open T3 Code

    func testOpenT3CommandsAndSTTVariants() {
        let inputs = [
            "otwórz T3 Code",
            "Otwórz T3 Code (Beta).",
            "odpal T3 Code",
            "odpal T3 Code Beta",
            "uruchom T3 Code (Beta)",
            "otwórz te trzy kod",
            "odpal T trzy Code",
            "uruchom te trzy code",
            "włącz T3 kod",
            "przełącz na T3 Code",
            "otwórz t3",
        ]
        for input in inputs {
            XCTAssertEqual(GlideVoiceCommand.parse(input), .openT3, "Failed for: \(input)")
        }

        // Bare "te trzy" without kod/code must not match ("otwórz te trzy okna" / "otwórz te trzy").
        XCTAssertNil(GlideVoiceCommand.parse("otwórz te trzy"))
        XCTAssertNil(GlideVoiceCommand.parse("otwórz te trzy okna"))
        XCTAssertNil(GlideVoiceCommand.parse("T3 Code"))
    }

    // MARK: - Draft T3 Code

    func testDraftT3CommandsPreserveDictatedText() {
        XCTAssertEqual(
            GlideVoiceCommand.parse("przygotuj w T3 Code prompt: Sprawdź dlaczego testy nie przechodzą."),
            .draftT3("Sprawdź dlaczego testy nie przechodzą.")
        )
        XCTAssertEqual(
            GlideVoiceCommand.parse("Wpisz w T3 Code Napraw kompilację w AppDelegate"),
            .draftT3("Napraw kompilację w AppDelegate")
        )
        XCTAssertEqual(
            GlideVoiceCommand.parse("otwórz T3 Code i wpisz: Cześć, nie usuwaj starych komentarzy!"),
            .draftT3("Cześć, nie usuwaj starych komentarzy!")
        )
        XCTAssertEqual(
            GlideVoiceCommand.parse("Odpal te trzy kod i wpisz tam Zażółć gęślą jaźń — 100%"),
            .draftT3("Zażółć gęślą jaźń — 100%")
        )
        XCTAssertEqual(
            GlideVoiceCommand.parse("Przygotuj w T trzy Code (Beta) prompt:   Zrób review diffa"),
            .draftT3("Zrób review diffa")
        )
        XCTAssertEqual(
            GlideVoiceCommand.parse("Otwórz T3 Code, wpisz: podsumuj zmiany"),
            .draftT3("podsumuj zmiany")
        )
    }

    func testDraftT3RejectsEmptyPayloadAndUnsafeSendVerbs() {
        XCTAssertNil(GlideVoiceCommand.parse("przygotuj w T3 Code prompt"))
        XCTAssertNil(GlideVoiceCommand.parse("przygotuj w T3 Code prompt:   "))
        XCTAssertNil(GlideVoiceCommand.parse("wpisz w T3 Code"))
        XCTAssertNil(GlideVoiceCommand.parse("otwórz T3 Code i wpisz:"))
        XCTAssertNil(GlideVoiceCommand.parse("otwórz T3 Code i wyślij prompt: zrób commit"))
    }

    // MARK: - Bar & Drawings

    func testEffortInPolishAndSpokenEnglish() {
        for (utterance, level) in [
            ("Zmień mi poziom myślenia na średni.", "medium"), ("Ustaw rozumowanie na wysokie", "high"),
            ("Włącz wysoki efort", "high"), ("Ustaw Eford na Hikach", "high"),
            ("Zmień poziom rozumowania na wysoki", "high"), ("Zmienię fort na wysoki.", "high"),
            ("Przyłącz efort na Medium", "medium"), ("Zmień mnie efort na niski", "low"),
            ("Ustaw efort na ekstra haj", "xhigh"), ("Effort iks high", "xhigh"),
            ("Zwiększ effort na wysoki", "high"), ("Rozumowanie na minimum", "low"),
            ("Ustaw poziom rozumowania na wysoki, proszę", "high"),
            ("Włącz wysoki poziom rozumowania.", "high"), ("Zmienię fortna medium.", "medium"),
            ("Przyłącz efort na hitch.", "high")
        ] {
            XCTAssertEqual(GlideVoiceCommand.parse(utterance), .effort(level), utterance)
        }
        for spoken in ["Ustaw efekt na wysoki", "Zmienię Fortnite High", "Ustaw fort na wysoki",
                       "Efekt wysoki", "Nie ustawiaj myślenia na średnie", "Włącz efekt na nagraniu",
                       "Pokaż, jak zmienić wysiłek na duży", "Zmień effort na wysoki i otwórz T3"] {
            XCTAssertNil(GlideVoiceCommand.parse(spoken), spoken)
        }
    }

    func testEffortNeedsExplicitEvidenceWithoutOverridingDictationOrNegation() {
        let apple = "Ustaw effort na high"
        XCTAssertEqual(GlideVoiceCommand.reconciledTranscript(apple: apple, final: "Ustaw efekt na wysoki"), apple)
        for text in ["Ustaw efekt na niski", "Nie ustawiaj efektu na wysoki", "Zapisz notatkę. Ustaw efekt na wysoki", ""] {
            XCTAssertEqual(GlideVoiceCommand.reconciledTranscript(apple: apple, final: text), text)
        }
        XCTAssertEqual(GlideVoiceCommand.reconciledTranscript(apple: "Ustaw efekt na wysoki",
                                                              final: "Ustaw efekt na wysoki"), "Ustaw efekt na wysoki")
    }

    func testHideBarAndClearDrawings() {
        XCTAssertEqual(GlideVoiceCommand.parse("ukryj pasek"), .hideBar)
        XCTAssertEqual(GlideVoiceCommand.parse("Ukryj pasek."), .hideBar)
        XCTAssertEqual(GlideVoiceCommand.parse("schowaj pasek Glide"), .hideBar)

        XCTAssertEqual(GlideVoiceCommand.parse("wyczyść adnotacje"), .clearDrawings)
        XCTAssertEqual(GlideVoiceCommand.parse("wyczysc adnotacje"), .clearDrawings)
        XCTAssertEqual(GlideVoiceCommand.parse("usuń adnotacje Glide"), .clearDrawings)
    }

    func testNewConversationCommandsAndSTTVariants() {
        let matches = [
            "nowy wątek",
            "Nowy wątek.",
            "nowy watek",
            "nowy wontek",
            "otwórz nowy wątek",
            "nowy wątek Glide",
            "nowy wątek, proszę",
            "nowa rozmowa",
            "Nowa rozmowa.",
            "rozpocznij nową rozmowę",
            "nowa rozmowa z Glide",
            "wyczyść historię",
            "wyczysc historie",
            "wyczysc historje",
            "wyczyść historię rozmowy",
            "zacznij od nowa",
            "Zacznij od nowa.",
            "zacznijmy od nowa",
            "zacznij rozmowę od nowa",
        ]
        for input in matches {
            XCTAssertEqual(GlideVoiceCommand.parse(input), .newConversation, "Failed for: \(input)")
        }

        let controlSentences = [
            "wyczyść historię przeglądarki",
            "zacznij od nowa ten dokument",
            "otwórz nowy wątek na Slacku",
            "nowa rozmowa z klientem o 15",
            "nie zaczynaj od nowa",
            "nie czyść historii",
            "powiedz jak wyczyścić historię w Safari",
            "zacznij od nowa od trzeciego akapitu",
        ]
        for input in controlSentences {
            XCTAssertNil(GlideVoiceCommand.parse(input), "Control sentence must go to model: \(input)")
        }
    }

    // MARK: - Negation, Mid-Sentence & Free-Form Negative Cases

    func testNegationsReturnNil() {
        let negated = [
            "nie zmieniaj modelu na Astrę",
            "nie przełączaj na Opusa",
            "nie wracaj do Sonneta",
            "nie ustawiaj effort na high",
            "nie otwieraj T3 Code",
            "nie odpalaj te trzy kod",
            "nie ukrywaj paska",
            "nie czyść adnotacji",
            "anuluj, otwórz T3 Code",
            "bez zmiany modelu na Astrę",
            "nie wpisuj w T3 Code napraw testy",
            "nie przygotowuj w T3 Code promptu: test",
            "nie otwieraj T3 Code i wpisz test",
            "otwórz T3 Code i nie wpisuj nic",
        ]
        for input in negated {
            XCTAssertNil(GlideVoiceCommand.parse(input), "Negation should return nil for: \(input)")
        }
    }

    func testMidSentenceAndFreeFormUtterancesReturnNil() {
        let freeForm = [
            "",
            "   ",
            "...",
            "może później otwórz T3 Code",
            "powiedz mi jak ukryć pasek",
            "zmień model na Astrę i otwórz Safari",
            "otwórz T3 Code i zamknij bieżący wątek",
            "wyczyść adnotacje w tym pliku PDF",
            "ustaw effort na wysoki i sprawdź logi",
            "Astra to ciekawy model do analizy wideo",
            "napisz w Slacku że przełączam na Opusa",
            "zrób zrzut ekranu i prześlij dalej",
        ]
        for input in freeForm {
            XCTAssertNil(GlideVoiceCommand.parse(input), "Expected nil for: \(input)")
        }
    }
}
