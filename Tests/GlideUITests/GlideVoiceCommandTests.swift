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

    func testRetiredModePhrasesDoNotToggleAnything() {
        for input in ["Przełącz na Pokaż mi", "przełącz na tryb pokaż mi.", "Włącz tryb Pokaż mi", "Tryb pokaż mi",
                      "przełącz się na tryb Pokaż mi", "zmień tryb na pokaż mi", "Switch to Show Me",
                      "Show Me mode.", "turn on show me mode", "przełącz na Show Me", "Tryb pokaż mi, proszę"] {
            XCTAssertNil(GlideVoiceCommand.parse(input), input)
        }
        for input in ["Przełącz na Zrób za mnie", "włącz tryb zrób za mnie", "Tryb Zrób za mnie.",
                      "Switch to Do It For Me", "Do It For Me mode", "enable do it for me mode",
                      "przylacz na zrob za mnie"] {
            XCTAssertNil(GlideVoiceCommand.parse(input), input)
        }
    }

    func testInstructionsNegationsAndDictationRemainLiteral() {
        for input in ["pokaż mi", "Pokaż mi, gdzie kliknąć", "zrób za mnie", "zrób to za mnie",
                      "Show me", "do it for me", "show me the settings",
                      "nie przełączaj na zrób za mnie", "nie włączaj trybu pokaż mi", "don't switch to do it for me",
                      "przełącz na zrób za mnie i otwórz Safari", "powiedz, jak przełączyć na tryb pokaż mi",
                      "switch to do it for me later"] {
            XCTAssertNil(GlideVoiceCommand.parse(input), "Must stay with the model or be ignored: \(input)")
        }
        XCTAssertEqual(GlideVoiceCommand.parse("zrób za mnie notatkę"), .clarifyNote)
        XCTAssertEqual(GlideVoiceCommand.parse("Wpisz w T3 Code: przełącz na tryb pokaż mi"),
                       .draftT3("przełącz na tryb pokaż mi"), "dictated text stays a draft")
        XCTAssertEqual(GlideVoiceCommand.parse("Zapisz na półce: tryb zrób za mnie"),
                       .note(.save(.text, "tryb zrób za mnie")), "a note stays a note")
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

    // MARK: - Shelf Audit Regressions

    func testShelfTransferVerbsAndExplicitColonDictation() {
        XCTAssertEqual(
            GlideVoiceCommand.parse("Wstaw do T3 ostatni wpis z półki"),
            .note(.draftT3(newThread: false, position: 1, content: .entry))
        )
        XCTAssertEqual(
            GlideVoiceCommand.parse("Wrzuć do T3 screen z półki"),
            .note(.draftT3(newThread: false, position: nil, content: .image))
        )
        XCTAssertEqual(
            GlideVoiceCommand.parse("Wklej w T3 Code. Ostatni wpis z półki"),
            .note(.draftT3(newThread: false, position: 1, content: .entry))
        )
        // Explicit colon preserves literal payload after T3.
        XCTAssertEqual(
            GlideVoiceCommand.parse("Wklej w T3 Code: ostatni wpis z półki"),
            .draftT3("ostatni wpis z półki")
        )
        XCTAssertEqual(
            GlideVoiceCommand.parse("Wstaw do T3: screen z półki"),
            .draftT3("screen z półki")
        )
        XCTAssertEqual(
            GlideVoiceCommand.parse("Wrzuć do T3: screen z półki"),
            .draftT3("screen z półki")
        )
        XCTAssertEqual(
            GlideVoiceCommand.parse("Wpisz w T3 Code: popraw testy"),
            .draftT3("popraw testy")
        )
        XCTAssertEqual(
            GlideVoiceCommand.parse("Wpisz w T3 Code: wklej screen z półki"),
            .draftT3("wklej screen z półki")
        )
        XCTAssertEqual(
            GlideVoiceCommand.parse("Wpisz w T3 Code bez wysyłania: popraw testy"),
            .draftT3("popraw testy")
        )
        XCTAssertEqual(
            GlideVoiceCommand.parse("Wpisz w T3 Code: bez wysyłania: popraw testy"),
            .draftT3("bez wysyłania: popraw testy")
        )
        XCTAssertEqual(
            GlideVoiceCommand.parse("Wpisz w T3 Code: prompt: popraw testy"),
            .draftT3("prompt: popraw testy")
        )
        XCTAssertEqual(
            GlideVoiceCommand.parse("Wrzuć na półkę: nie pomiń testów"),
            .note(.save(.text, "nie pomiń testów"))
        )
        XCTAssertEqual(
            GlideVoiceCommand.parse("Otwórz T3 Code i wpisz ostatni wpis z półki"),
            .draftT3("ostatni wpis z półki")
        )
    }

    func testQuotedCommandsNeverTrigger() {
        for quoted in [
            "„Otwórz T3 Code”",
            "„„Otwórz T3 Code””",
            "\"Otwórz T3 Code\"",
            "«Otwórz T3 Code»",
            "„Wpisz w T3 Code: popraw testy”",
            "„Przełącz na Astrę”",
            "„Ustaw effort na wysoki”",
            "„Ukryj pasek”",
            "„Nowy wątek”",
            "„Pokaż półkę”",
            "„Zapisz to”",
        ] {
            XCTAssertNil(GlideVoiceCommand.parse(quoted), "Quoted command must not run: \(quoted)")
        }
    }

    func testShelfSaveVariantsAndNegatedSaveClarification() {
        for (input, expected) in [
            ("Zapisz ekran na pułce", GlideVoiceCommand.note(.save(.screen, ""))),
            ("Zapisz ekran do półki", .note(.save(.screen, ""))),
            ("Zapisz ekran na półkę", .note(.save(.screen, ""))),
            ("Zapisz zaznaczenie na pułce", .note(.save(.selection, ""))),
            ("Zapisz zaznaczenie do półki", .note(.save(.selection, ""))),
            ("Zapisz zaznaczenie na półkę", .note(.save(.selection, ""))),
            ("Zapisz schowek na pułce", .note(.save(.clipboard, ""))),
            ("Zapisz schowek do półki", .note(.save(.clipboard, ""))),
            ("Zapisz schowek na półkę", .note(.save(.clipboard, ""))),
            ("Zapisz screen na półce z opisem: dobry kadr", .note(.save(.screen, "dobry kadr"))),
            ("Zapisz zrzut ekranu na półce z opisem: błąd układu", .note(.save(.screen, "błąd układu"))),
            ("Zapisz ten ekran na półce z opisem: intro", .note(.save(.screen, "intro"))),
            ("Zapisz screen na pułce", .note(.save(.screen, ""))),
            ("Zapisz screen do półki: bez opisu", .note(.save(.screen, "bez opisu"))),
        ] {
            XCTAssertEqual(GlideVoiceCommand.parse(input), expected, input)
        }
        for negated in [
            "Nie zapisuj na pułce",
            "Nie zapisuj tego na półce",
            "Nie zapisuj tego na pułce",
            "Nie zapisuj tego do półki",
            "Nie zapisuj tego na półkę",
        ] {
            XCTAssertEqual(GlideVoiceCommand.parse(negated), .clarifyNote, negated)
        }
    }

    func testShelfOrdinalDeclensionsAndTypedCopySelect() {
        XCTAssertEqual(
            GlideVoiceCommand.parse("Skopiuj drugą notatkę z półki"),
            .note(.copyEntry(2, content: .entry))
        )
        XCTAssertEqual(
            GlideVoiceCommand.parse("Skopiuj drugie zdjęcie z półki"),
            .note(.copyEntry(2, content: .image, scope: .images))
        )
        XCTAssertEqual(
            GlideVoiceCommand.parse("Skopiuj drugiego screena z półki"),
            .note(.copyEntry(2, content: .image, scope: .images))
        )
        XCTAssertEqual(
            GlideVoiceCommand.parse("Skopiuj drugi screen z półki"),
            .note(.copyEntry(2, content: .image, scope: .images))
        )
        XCTAssertEqual(
            GlideVoiceCommand.parse("Skopiuj ostatnie zdjęcie z półki"),
            .note(.copyEntry(1, content: .image, scope: .images))
        )
        XCTAssertEqual(
            GlideVoiceCommand.parse("Skopiuj mi drugi wpis z półki Hyperglide"),
            .note(.copyEntry(2, content: .entry, scope: .all))
        )
        XCTAssertEqual(
            GlideVoiceCommand.parse("Skopiuj drugi tekst z półki"),
            .note(.copyEntry(2, content: .text, scope: .texts))
        )
        XCTAssertEqual(
            GlideVoiceCommand.parse("Wybierz drugą notatkę z półki"),
            .note(.select(2, content: .entry, scope: .all))
        )
        XCTAssertEqual(
            GlideVoiceCommand.parse("Pokaż drugie zdjęcie na półce"),
            .note(.select(2, content: .image, scope: .images))
        )
        XCTAssertEqual(
            GlideVoiceCommand.parse("Wybierz drugiego screena z półki Hyperglide"),
            .note(.select(2, content: .image, scope: .images))
        )
        XCTAssertEqual(
            GlideVoiceCommand.parse("Wklej ostatnie zdjęcie z półki do T3"),
            .note(.draftT3(newThread: false, position: 1, content: .image, scope: .images))
        )
        XCTAssertEqual(
            GlideVoiceCommand.parse("Wklej drugą notatkę z półki do T3"),
            .note(.draftT3(newThread: false, position: 2, content: .entry, scope: .all))
        )
        // Preserve copyLatest for the canonical latest-entry phrase.
        XCTAssertEqual(
            GlideVoiceCommand.parse("Skopiuj ostatni wpis z półki"),
            .note(.copyLatest)
        )
    }

    func testImageWithCaptionNaturalVariantsAndAmbiguity() {
        XCTAssertEqual(
            GlideVoiceCommand.parse("Wklej screen plus opis z półki do T3"),
            .note(.draftT3(newThread: false, position: nil, content: .imageWithCaption))
        )
        XCTAssertEqual(
            GlideVoiceCommand.parse("Wklej screen + opis z półki do T3"),
            .note(.draftT3(newThread: false, position: nil, content: .imageWithCaption))
        )
        XCTAssertEqual(
            GlideVoiceCommand.parse("Wklej screen+opis z półki do T3"),
            .note(.draftT3(newThread: false, position: nil, content: .imageWithCaption))
        )
        XCTAssertEqual(
            GlideVoiceCommand.parse("Wklej screen z półki razem z opisem do nowego wątku w T3 Code"),
            .note(.draftT3(newThread: true, position: nil, content: .imageWithCaption))
        )
        XCTAssertEqual(
            GlideVoiceCommand.parse("Wklej drugi screen + opis z półki do T3"),
            .note(.draftT3(newThread: false, position: 2, content: .imageWithCaption, scope: .images))
        )
        // Existing contract preserved.
        XCTAssertEqual(
            GlideVoiceCommand.parse("Wklej screen z opisem z półki do nowego wątku w T3 Code"),
            .note(.draftT3(newThread: true, position: nil, content: .imageWithCaption, scope: .all))
        )
        XCTAssertEqual(
            GlideVoiceCommand.parse("Wklej screen z półki do T3"),
            .note(.draftT3(newThread: false, position: nil, content: .image, scope: .all))
        )
        // Ambiguous phrases never execute.
        for ambiguous in [
            "Wklej screen opis z półki do T3",
            "Wklej screen / opis z półki do T3",
            "Wklej screen + opis z półki do T3 i wyślij",
            "Wklej screen plus opis i wyślij z półki do T3",
            "Wklej z półki razem z opisem do T3",
        ] {
            XCTAssertEqual(GlideVoiceCommand.parse(ambiguous), .clarifyShelfTransfer, ambiguous)
        }
    }

    // MARK: - Preview 5: Typed Scopes & Shortened Active-T3 Commands

    func testScopedFullCommandsAndUnifiedShowSelectCopy() {
        for phrase in ["Wklej drugi screen z półki do obecnego wątku w T3 Code",
                       "Wklej drugi screen z półki w bieżącym wątku w T3"] {
            XCTAssertEqual(GlideVoiceCommand.parse(phrase),
                           .note(.draftT3(newThread: false, position: 2, content: .image, scope: .images, activeT3Only: true)))
        }
        XCTAssertEqual(
            GlideVoiceCommand.parse("Wklej drugi wpis z opisem z półki do T3"),
            .note(.draftT3(newThread: false, position: 2, content: .imageWithCaption, scope: .all))
        )
        XCTAssertEqual(
            GlideVoiceCommand.parse("Wklej drugi wpis + opis z półki do nowego wątku w T3 Code"),
            .note(.draftT3(newThread: true, position: 2, content: .imageWithCaption, scope: .all))
        )
        XCTAssertEqual(
            GlideVoiceCommand.parse("Wklej wpis nr 2 + opis z półki do T3"),
            .note(.draftT3(newThread: false, position: 2, content: .imageWithCaption, scope: .all))
        )
        XCTAssertEqual(
            GlideVoiceCommand.parse("Wklej drugi screen z opisem z półki do T3"),
            .note(.draftT3(newThread: false, position: 2, content: .imageWithCaption, scope: .images))
        )
        XCTAssertEqual(
            GlideVoiceCommand.parse("Wklej screen numer 2 z opisem z pułki do te trzy"),
            .note(.draftT3(newThread: false, position: 2, content: .imageWithCaption, scope: .images))
        )
        XCTAssertEqual(
            GlideVoiceCommand.parse("Wklej pierwszy tekst z półki do T3"),
            .note(.draftT3(newThread: false, position: 1, content: .text, scope: .texts))
        )
        XCTAssertEqual(
            GlideVoiceCommand.parse("Wklej tekst nr 1 z półki do nowego wątku w T3 Code"),
            .note(.draftT3(newThread: true, position: 1, content: .text, scope: .texts))
        )
        XCTAssertEqual(
            GlideVoiceCommand.parse("Pokaż drugi wpis z opisem z półki"),
            .note(.select(2, content: .imageWithCaption, scope: .all))
        )
        XCTAssertEqual(
            GlideVoiceCommand.parse("Wybierz drugi screen z opisem na półce"),
            .note(.select(2, content: .imageWithCaption, scope: .images))
        )
        XCTAssertEqual(
            GlideVoiceCommand.parse("Wybierz pierwszy tekst z półki"),
            .note(.select(1, content: .text, scope: .texts))
        )
        XCTAssertEqual(
            GlideVoiceCommand.parse("Pokaż drugi screen na półce"),
            .note(.select(2, content: .image, scope: .images))
        )
        XCTAssertEqual(
            GlideVoiceCommand.parse("Skopiuj pierwszy tekst z półki"),
            .note(.copyEntry(1, content: .text, scope: .texts))
        )
        // Copying imageWithCaption must clarify instead of silently dropping the caption.
        for ambiguous in [
            "Skopiuj drugi wpis z opisem z półki",
            "Skopiuj drugi screen z opisem z półki",
            "Wklej pierwszy tekst z opisem z półki do T3",
            "Wklej drugi wpis z opisem z półki do T3 i wyślij",
            "Wklej pierwszy tekst z półki do T3 i wyślij",
        ] {
            XCTAssertEqual(GlideVoiceCommand.parse(ambiguous), .clarifyShelfTransfer, ambiguous)
        }
        // Unnumbered defaults stay in .all scope so open=selected, closed=latest without searching.
        XCTAssertEqual(
            GlideVoiceCommand.parse("Wklej screen z półki do nowego wątku w T3 Code"),
            .note(.draftT3(newThread: true, position: nil, content: .image, scope: .all))
        )
    }

    func testShortenedActiveT3ShelfCommandsAndNumberVariants() {
        let cases: [(String, NoteCommand)] = [
            ("Wklej drugi wpis z opisem", .paste(2, content: .imageWithCaption, scope: .all)),
            ("Wklej wpis nr 2 z opisem", .paste(2, content: .imageWithCaption, scope: .all)),
            ("Wklej wpis numer 2 + opis", .paste(2, content: .imageWithCaption, scope: .all)),
            ("Wklej drugi screen z opisem", .paste(2, content: .imageWithCaption, scope: .images)),
            ("Wklej drugi screen + opis", .paste(2, content: .imageWithCaption, scope: .images)),
            ("Wklej 2. screen z opisem", .paste(2, content: .imageWithCaption, scope: .images)),
            ("Wklej screen numer 2 razem z opisem", .paste(2, content: .imageWithCaption, scope: .images)),
            ("Wklej drugi screen", .paste(2, content: .image, scope: .images)),
            ("Wklej drugiego screena", .paste(2, content: .image, scope: .images)),
            ("Wklej 2. screen", .paste(2, content: .image, scope: .images)),
            ("Wklej screen nr 2", .paste(2, content: .image, scope: .images)),
            ("Wklej drugi zrzut ekranu", .paste(2, content: .image, scope: .images)),
            ("Wklej drugi wpis", .paste(2, content: .entry, scope: .all)),
            ("Wklej 2. wpis", .paste(2, content: .entry, scope: .all)),
            ("Wklej wpis numer 2", .paste(2, content: .entry, scope: .all)),
            ("Wklej pierwszy tekst", .paste(1, content: .text, scope: .texts)),
            ("Wklej 1. tekst", .paste(1, content: .text, scope: .texts)),
            ("Wklej tekst nr 1", .paste(1, content: .text, scope: .texts)),
            ("Proszę, wklej drugi screen bez wysyłania", .paste(2, content: .image, scope: .images)),
            ("Wklej pierwszy tekst, ale nie wysyłaj", .paste(1, content: .text, scope: .texts)),
            ("Hej Hyperglide, wklej ostatni screen", .paste(1, content: .image, scope: .images)),
            ("Wklej drugi wpis z opisem, nic nie wysyłaj.", .paste(2, content: .imageWithCaption, scope: .all)),
        ]
        for (input, expected) in cases {
            XCTAssertEqual(GlideVoiceCommand.parse(input), .note(expected), input)
        }
    }

    func testShelfNumberRejectsQuotedArgumentsAndUnicodeMinusBeforeRouting() {
        for phrase in ["Wklej wpis nr ‑2", "Wklej wpis nr ‑2 z półki do T3", "Wklej −2. screen",
                       "Wklej „drugi screen” z półki do T3", "Wklej `drugi wpis` z półki do T3",
                       "Wklej drugi screen z opisem i prześlij go Annie", "Wklej drugi wpis i przesyłaj dalej"] {
            XCTAssertEqual(GlideVoiceCommand.parse(phrase), .clarifyShelfTransfer, phrase)
        }
        XCTAssertNil(GlideVoiceCommand.parse("Wklej `drugi screen`"))
        for quoted in ["＂drugi screen z opisem＂", "「drugi screen」", "『drugi screen』"] {
            XCTAssertNil(GlideVoiceCommand.parse("Wklej \(quoted)"))
            XCTAssertEqual(GlideVoiceCommand.parse("Wklej \(quoted) z półki do T3"), .clarifyShelfTransfer)
        }
        XCTAssertEqual(GlideVoiceCommand.parse("Zapisz na półce: „drugi screen”"), .note(.save(.text, "„drugi screen”")))
    }

    func testShortenedCommandsRejectSendPlainPasteDictationNegationAndForeignTargets() {
        for sendVariant in [
            "Wklej drugi wpis i wyślij",
            "Wklej drugi screen i wyślij",
            "Wklej pierwszy tekst i wyślij",
            "Wklej drugi wpis z opisem i wyślij",
            "Wklej drugi screen z opisem i wyślij",
            "Wklej drugi screen i wyślij go",
            "Wklej drugi screen i wyślij teraz",
            "Wklej drugi screen z opisem i od razu wyślij do Anny",
            "Wklej zerowy screen",
            "Wklej 0 wpis",
            "Wklej wpis numer -2",
        ] {
            XCTAssertEqual(GlideVoiceCommand.parse(sendVariant), .clarifyShelfTransfer, sendVariant)
        }

        for untouched in [
            "Wklej",
            "Wklej to",
            "Wklej tutaj",
            "Wklej screen",
            "Wklej wpis",
            "Wklej tekst",
            "Wklej notatkę",
            "Wklej drugi element",
            "Wklej drugi ekran",
            "Wklej drugi akapit",
            "Wklej: drugi screen",
            "Wklej „drugi screen”",
            "Wklej «drugi wpis z opisem»",
            "Wklej drugi wpis: bez wysyłania",
            "Nie wklejaj drugiego screena",
            "Nie wklejaj drugiego wpisu",
            "Nie wklejaj pierwszego tekstu",
            "Bez wklejania drugiego screena",
            "Wklej nie drugi screen",
            "Wklej drugi wpis do Safari",
            "Wklej pierwszy tekst do maila",
            "Wklej drugi screen ze schowka",
            "Wklej drugi screen opis",
            "Wklej pierwszy tekst z opisem",
            "Wklej drugi wpis i drugi screen",
            "„Wklej drugi screen”",
            "Pokaż drugi screen",
            "Wybierz drugi wpis",
            "Skopiuj pierwszy tekst",
            "Hyper Glide, wklej: drugi screen",
        ] {
            XCTAssertNil(GlideVoiceCommand.parse(untouched), "Must not intercept: \(untouched)")
        }
        // A numbered note is refused with a hint instead of reaching the model.
        XCTAssertEqual(GlideVoiceCommand.parse("Wklej drugą notatkę"), .clarifyShelfPaste(scope: .all, position: 2))

        // Colon dictation and saving to shelf stay literal payloads.
        XCTAssertEqual(
            GlideVoiceCommand.parse("Wpisz w T3 Code: wklej drugi screen"),
            .draftT3("wklej drugi screen")
        )
        XCTAssertEqual(
            GlideVoiceCommand.parse("Zapisz na półce: wklej drugi screen"),
            .note(.save(.text, "wklej drugi screen"))
        )
    }

    func testPostNounNumbersCardinalsAndOptionalT3Destinations() {
        let cases: [(String, NoteCommand)] = [
            // Exact reproduced RED utterance:
            ("wklej screen 4 do t3 code", .draftT3(newThread: false, position: 4, content: .image, scope: .images, activeT3Only: true)),
            ("Wklej screen 4", .paste(4, content: .image, scope: .images)),
            ("Wklej screen 4 do T3", .draftT3(newThread: false, position: 4, content: .image, scope: .images, activeT3Only: true)),
            ("Wklej screen 4 w T3 Code", .draftT3(newThread: false, position: 4, content: .image, scope: .images, activeT3Only: true)),
            ("Wklej screen 4 do te trzy", .draftT3(newThread: false, position: 4, content: .image, scope: .images, activeT3Only: true)),
            ("Wklej screen 4 do te trzy kod", .draftT3(newThread: false, position: 4, content: .image, scope: .images, activeT3Only: true)),
            ("Wklej screen 4 do T3 Code (Beta)", .draftT3(newThread: false, position: 4, content: .image, scope: .images, activeT3Only: true)),
            ("Wklej screen 4 do obecnego wątku w T3 Code", .draftT3(newThread: false, position: 4, content: .image, scope: .images, activeT3Only: true)),
            ("Wklej screen 4 do nowego wątku w T3", .draftT3(newThread: true, position: 4, content: .image, scope: .images, activeT3Only: false)),
            ("Wklej screen 4 do nowego wątku w T3 Code", .draftT3(newThread: true, position: 4, content: .image, scope: .images, activeT3Only: false)),
            ("Wklej screen 4 do nowego wątku w te trzy kod", .draftT3(newThread: true, position: 4, content: .image, scope: .images, activeT3Only: false)),
            ("Wklej screen 4 w nowym wątku w T3", .draftT3(newThread: true, position: 4, content: .image, scope: .images, activeT3Only: false)),
            ("Wklej screen 4 do T3 w nowym wątku", .draftT3(newThread: true, position: 4, content: .image, scope: .images, activeT3Only: false)),
            ("Otwórz nowy wątek w T3 i wklej screen 4", .draftT3(newThread: true, position: 4, content: .image, scope: .images, activeT3Only: false)),
            ("Wklej do T3 Code screen 4", .draftT3(newThread: false, position: 4, content: .image, scope: .images, activeT3Only: true)),
            ("Wklej do nowego wątku w T3 screen 4", .draftT3(newThread: true, position: 4, content: .image, scope: .images, activeT3Only: false)),
            ("Wklej screen cztery", .paste(4, content: .image, scope: .images)),
            ("Wklej screen cztery do t3 code", .draftT3(newThread: false, position: 4, content: .image, scope: .images, activeT3Only: true)),
            ("Wklej screen numer cztery", .paste(4, content: .image, scope: .images)),
            ("Wklej screen numer cztery do te trzy kod", .draftT3(newThread: false, position: 4, content: .image, scope: .images, activeT3Only: true)),
            ("Wklej screen trzy do te trzy", .draftT3(newThread: false, position: 3, content: .image, scope: .images, activeT3Only: true)),
            ("Wklej czwarty screen do t3 code", .draftT3(newThread: false, position: 4, content: .image, scope: .images, activeT3Only: true)),
            ("Wklej 4. screen do t3 code", .draftT3(newThread: false, position: 4, content: .image, scope: .images, activeT3Only: true)),
            ("Wklej screen czwarty do t3 code", .draftT3(newThread: false, position: 4, content: .image, scope: .images, activeT3Only: true)),
            ("Wklej screen 4 z opisem", .paste(4, content: .imageWithCaption, scope: .images)),
            ("Wklej screen 4 + opis", .paste(4, content: .imageWithCaption, scope: .images)),
            ("Wklej screen cztery + opis do t3 code", .draftT3(newThread: false, position: 4, content: .imageWithCaption, scope: .images, activeT3Only: true)),
            ("Wklej screen 4 z opisem do T3 Code", .draftT3(newThread: false, position: 4, content: .imageWithCaption, scope: .images, activeT3Only: true)),
            ("Wklej screen 4 do T3 z opisem", .draftT3(newThread: false, position: 4, content: .imageWithCaption, scope: .images, activeT3Only: true)),
            ("Wklej screen 4 z opisem do nowego wątku w T3 Code", .draftT3(newThread: true, position: 4, content: .imageWithCaption, scope: .images, activeT3Only: false)),
            ("Wklej screen 4 bez wysyłania", .paste(4, content: .image, scope: .images)),
            ("Wklej screen 4 do T3 Code, bez wysyłania", .draftT3(newThread: false, position: 4, content: .image, scope: .images, activeT3Only: true)),
            ("Wklej screen 4 do T3 i nie wysyłaj", .draftT3(newThread: false, position: 4, content: .image, scope: .images, activeT3Only: true)),
            ("Wklej zdjęcie 2 do te trzy", .draftT3(newThread: false, position: 2, content: .image, scope: .images, activeT3Only: true)),
            ("Wklej zrzut 3 do t3", .draftT3(newThread: false, position: 3, content: .image, scope: .images, activeT3Only: true)),
            ("Wklej zrzut ekranu 3 + opis do t3 code", .draftT3(newThread: false, position: 3, content: .imageWithCaption, scope: .images, activeT3Only: true)),
            ("Wklej wpis 2", .paste(2, content: .entry, scope: .all)),
            ("Wklej wpis 2 do T3 Code", .draftT3(newThread: false, position: 2, content: .entry, scope: .all, activeT3Only: true)),
            ("Wklej wpis 2 z opisem do T3 Code", .draftT3(newThread: false, position: 2, content: .imageWithCaption, scope: .all, activeT3Only: true)),
            ("Wklej wpis 2 + opis do nowego wątku w T3", .draftT3(newThread: true, position: 2, content: .imageWithCaption, scope: .all, activeT3Only: false)),
            ("Wklej tekst 1", .paste(1, content: .text, scope: .texts)),
            ("Wklej tekst 1 do t3 code", .draftT3(newThread: false, position: 1, content: .text, scope: .texts, activeT3Only: true)),
            ("Wklej tekst jeden do nowego wątku w te trzy kod", .draftT3(newThread: true, position: 1, content: .text, scope: .texts, activeT3Only: false)),
            ("Wstaw screen 4 do T3", .draftT3(newThread: false, position: 4, content: .image, scope: .images, activeT3Only: true)),
            ("Wrzuć screen 4 do T3 Code", .draftT3(newThread: false, position: 4, content: .image, scope: .images, activeT3Only: true)),
            ("Załącz screen 4 do nowego wątku w T3", .draftT3(newThread: true, position: 4, content: .image, scope: .images, activeT3Only: false)),
            // Full contracts with explicit Shelf source keep activeT3Only: false unless current thread is named:
            ("Wklej screen 4 z półki do T3", .draftT3(newThread: false, position: 4, content: .image, scope: .images, activeT3Only: false)),
            ("Wklej screen cztery z półki do T3", .draftT3(newThread: false, position: 4, content: .image, scope: .images, activeT3Only: false)),
            ("Wklej screen 4 + opis z półki do T3", .draftT3(newThread: false, position: 4, content: .imageWithCaption, scope: .images, activeT3Only: false)),
            ("Wklej screen numer cztery z półki do nowego wątku w T3 Code", .draftT3(newThread: true, position: 4, content: .image, scope: .images, activeT3Only: false)),
            ("Wklej wpis 2 z półki do obecnego wątku w T3", .draftT3(newThread: false, position: 2, content: .entry, scope: .all, activeT3Only: true)),
            ("Skopiuj screen 4 z półki", .copyEntry(4, content: .image, scope: .images)),
            ("Pokaż wpis 2 z półki", .select(2, content: .entry, scope: .all)),
        ]
        for (input, expected) in cases {
            XCTAssertEqual(GlideVoiceCommand.parse(input), .note(expected), input)
        }
    }

    /// No destination, T3 named in the short form and the full form are three different results.
    func testResultTellsTheThreeWaysToNameTheDestinationApart() {
        let named: (Bool) -> GlideVoiceCommand = {
            .note(.draftT3(newThread: false, position: 4, content: .image, scope: .images, activeT3Only: $0))
        }
        for tolerant in [true, false] {
            XCTAssertEqual(GlideVoiceCommand.parse("Wklej screen 4", tolerant: tolerant),
                           .note(.paste(4, content: .image, scope: .images)))
            XCTAssertEqual(GlideVoiceCommand.parse("Wklej screen 4 do T3 Code", tolerant: tolerant), named(true))
            XCTAssertEqual(GlideVoiceCommand.parse("Wklej screen 4 z półki do T3 Code", tolerant: tolerant), named(false))
        }
        // Naming the Shelf without a destination is the same as the short form.
        XCTAssertEqual(GlideVoiceCommand.parse("Wklej screen 4 z półki"), .note(.paste(4, content: .image, scope: .images)))
    }

    func testNamingTheShelfWithoutADestinationIsAPasteWhereTheUserWorks() {
        for (input, expected) in [
            ("Wklej tekst 1 z półki", NoteCommand.paste(1, content: .text, scope: .texts)),
            ("Wklej pierwszy tekst z półki", .paste(1, content: .text, scope: .texts)),
            ("Wstaw proszę tekst 2 z mojej półki", .paste(2, content: .text, scope: .texts)),
            ("W klej pierwszy text z pułki", .paste(1, content: .text, scope: .texts)),
            ("Wklej wpis 3 z półki Hyperglide, bez wysyłania", .paste(3)),
            ("Wklej screen 4 z opisem z półki", .paste(4, content: .imageWithCaption, scope: .images)),
        ] {
            XCTAssertEqual(GlideVoiceCommand.parse(input), .note(expected), input)
        }
        for refused in ["Wklej tekst z półki", "Wklej z półki", "Wklej tekst 0 z półki", "Wklej tekst 1 z półki i wyślij",
                        "Nie wklejaj tekstu 1 z półki", "Wklej tekst 1 z półki do Safari", "Wklej tekst 1 z półki do nowego wątku",
                        "Wrzuć tekst 1 z półki", "Wklej tekst 1 i screen 2 z półki"] {
            XCTAssertEqual(GlideVoiceCommand.parse(refused), .clarifyShelfTransfer, refused)
        }
    }

    /// Where T3 is the one in front, a paste without a destination is the short form for it.
    func testPasteWithoutADestinationStillMeansTheActiveT3() {
        XCTAssertEqual(NoteCommand.paste(2, content: .text, scope: .texts).withDestination,
                       .draftT3(newThread: false, position: 2, content: .text, scope: .texts, activeT3Only: true))
        for other in [NoteCommand.show, .copyEntry(2), .draftT3(newThread: true, position: 2), .draftT3(newThread: false)] {
            XCTAssertEqual(other.withDestination, other)
        }
        XCTAssertEqual(CommandFamily(.glide(.note(.paste(2)))), .shelfT3)
    }

    func testPostNounNumberedT3NegativesClarifyAndNonInterception() {
        for clarify in [
            "Wklej screen 4 do t3 code i wyślij",
            "Wklej screen 4 do nowego wątku w T3 i wyślij",
            "Wklej screen 4 do T3 i prześlij",
            "Wklej screen 4 do T3 i opublikuj",
            "Wklej do T3 Code screen 4 i wyślij",
            "Nie wklejaj screen 4 do T3 Code",
            "Nie wklejaj drugiego screena do T3",
            "Nie wklejaj drugiego zdjęcia do T3",
            "Nie wklejaj drugiego wpisu do T3",
            "Nie wklejaj pierwszego tekstu do T3",
            "Bez wklejania screen 4 do T3",
            "Wklej nie screen 4 do T3",
            "Wklej screen 0 do T3 Code",
            "Wklej screen zero",
            "Wklej screen zero do T3 Code",
            "Wklej screen numer zero do T3 Code",
            "Wklej screen -4 do T3 Code",
            "Wklej screen nr −4 do T3 Code",
            "Wklej screen 2.5",
            "Wklej screen 2.5 do T3 Code",
            "Wklej screen 2,5 do T3 Code",
            "Wklej screen 99999999999999999999 do T3 Code",
            "Wklej screen nr",
            "Wklej screen nr do T3 Code",
            "Wklej screen numer do T3 Code",
            "Wklej 2. screen numer 3",
            "Wklej tekst 1 z opisem do T3 Code",
            "Wklej tekst 1 + opis do T3 Code",
            "Wklej screen 4 opis do T3 Code",
            "Wklej screen 4 / opis do T3 Code",
            "Wklej screen 4 i 5 do T3 Code",
            "Wklej drugi wpis i drugi screen do T3",
            "Wklej screen 4 do obecnego albo nowego wątku w T3",
            "Wklej „screen 4” do T3 Code",
            "Wklej `screen 4` do T3",
            "Wklej screen 4 do te trzy i wyślij",
        ] {
            XCTAssertEqual(GlideVoiceCommand.parse(clarify), .clarifyShelfTransfer, clarify)
        }

        for untouched in [
            "Wklej screen 4.png",
            "Wklej screen 4.png do T3 Code",
            "Wklej screen_4.png",
            "Wklej screen-4.png",
            "Wklej zrzut ekranu 4.png do T3 Code",
            "Wklej screen 4 do te trzy pola",
            "Wklej screen 4 do maila",
            "Wklej screen 4 do Safari",
            "Wklej dwa screeny",
            "Wklej dwie notatki",
            "Wklej screen 4: sprawdź błąd",
            "„wklej screen 4 do t3 code”",
        ] {
            XCTAssertNil(GlideVoiceCommand.parse(untouched), "Must not intercept: \(untouched)")
        }

        // Unnumbered image with explicit T3 destination but no source must clarify locally.
        XCTAssertEqual(GlideVoiceCommand.parse("Wklej screen do T3"), .clarifyShelfTransfer)

        // Dictation payloads with colon or freeform prose without colon stay draftT3.
        XCTAssertEqual(
            GlideVoiceCommand.parse("Wklej do T3: screen 4"),
            .draftT3("screen 4")
        )
        XCTAssertEqual(
            GlideVoiceCommand.parse("Wklej w T3 Code: wklej screen 4 do t3 code"),
            .draftT3("wklej screen 4 do t3 code")
        )
        XCTAssertEqual(
            GlideVoiceCommand.parse("Wklej w T3 Code popraw screen 4"),
            .draftT3("popraw screen 4")
        )
        XCTAssertEqual(
            GlideVoiceCommand.parse("Wklej do T3 Code napisz opis dla screen 4"),
            .draftT3("napisz opis dla screen 4")
        )
        XCTAssertEqual(
            GlideVoiceCommand.parse("Zapisz na półce: wklej screen 4 do t3 code"),
            .note(.save(.text, "wklej screen 4 do t3 code"))
        )
    }

    func testNeonAuditShelfRefusalsSavePrefixesAndNaturalVariants() {
        // 1. Unsupported shelf operations and spoken "spółki" mishearings stay local without executing.
        for clarify in [
            "Usuń ostatni wpis z półki",
            "Skasuj screen 2 z półki",
            "Wyczyść półkę",
            "Zamknij półkę",
            "Ukryj półkę",
            "Przeczytaj pierwszy tekst z półki",
            "Edytuj opis screena 2 na półce",
            "Cofnij wklejenie z półki",
            "Wklej screen spółki do T3",
            "Wklej drugi wpis spółki do T3",
            "Skopiuj ostatni wpis spółki",
        ] {
            XCTAssertEqual(GlideVoiceCommand.parse(clarify), .clarifyShelfTransfer, clarify)
        }
        XCTAssertEqual(GlideVoiceCommand.parse("Nie zapisuj tego ekranu na półce"), .clarifyNote)

        // Ordinary conversations, Apple Notes, and colon dictation remain untouched.
        for untouched in [
            "Jak zbudować półkę na książki?",
            "Otwórz Notatki Apple",
            "Skopiuj NIP spółki",
            "Wklej screen ze schowka do T3",
            "Wklej screen.png do T3 Code",
            "Wklej 1-szy tekst.txt",
            "Wklej tekst",
            "Wklej",
        ] {
            XCTAssertNil(GlideVoiceCommand.parse(untouched), untouched)
        }

        // 2. Wake prefixes, product-name destinations, feminine note adjective, literal tails & incomplete saves.
        XCTAssertEqual(
            GlideVoiceCommand.parse("Hej Hyperglide, zapisz na półce: kup mikrofon"),
            .note(.save(.text, "kup mikrofon"))
        )
        XCTAssertEqual(
            GlideVoiceCommand.parse("Hyperglide, zapisz ekran na półce"),
            .note(.save(.screen, ""))
        )
        XCTAssertEqual(
            GlideVoiceCommand.parse("Zapisz na Półce Hyperglide: dobry kadr"),
            .note(.save(.text, "dobry kadr"))
        )
        XCTAssertEqual(
            GlideVoiceCommand.parse("Dodaj nową notatkę na półkę: kup mikrofon"),
            .note(.save(.text, "kup mikrofon"))
        )
        XCTAssertEqual(
            GlideVoiceCommand.parse("Zapisz na półce: Hyperglide: nie usuwaj tego!"),
            .note(.save(.text, "Hyperglide: nie usuwaj tego!"))
        )
        XCTAssertEqual(
            GlideVoiceCommand.parse("Hej Hyperglide, zapisz na półce: wklej screen 4 do T3"),
            .note(.save(.text, "wklej screen 4 do T3"))
        )
        for incomplete in [
            "Dodaj nową notatkę na półkę: …",
            "Dodaj nową notatkę na półkę",
            "Zapisz na Półce Hyperglide:",
            "Zapisz na Półce Hyperglide",
            "Hej Hyperglide, zapisz na półce",
        ] {
            XCTAssertEqual(GlideVoiceCommand.parse(incomplete), .clarifyNote, incomplete)
        }

        // 3. Natural phrasing, genitive noun, hyphenated ordinal, wstaw, destination-first & caption ("z podpisem").
        for (input, expected) in [
            ("wklej proszę pierwszy tekst", NoteCommand.paste(1, content: .text, scope: .texts)),
            ("wklej pierwszego tekstu", .paste(1, content: .text, scope: .texts)),
            ("wklej 1-szy tekst", .paste(1, content: .text, scope: .texts)),
            ("wstaw pierwszy tekst", .paste(1, content: .text, scope: .texts)),
            ("wklej do T3 czwarty screen", .draftT3(newThread: false, position: 4, content: .image, scope: .images, activeT3Only: true)),
            ("wklej screena numer cztery z podpisem do T3", .draftT3(newThread: false, position: 4, content: .imageWithCaption, scope: .images, activeT3Only: true)),
        ] {
            XCTAssertEqual(GlideVoiceCommand.parse(input), .note(expected), input)
        }

        // Unnumbered image without source but with T3 destination clarifies locally instead of hitting the model.
        for ambiguous in [
            "Wklej screen z opisem do T3",
            "Wklej screen z podpisem do T3",
            "Wklej screen + opis do T3",
            "Wklej screen do T3 Code",
            "Wklej do T3 screen",
            "Wklej screen do nowego wątku w T3",
            "Wklej screen do T3 i wyślij",
        ] {
            XCTAssertEqual(GlideVoiceCommand.parse(ambiguous), .clarifyShelfTransfer, ambiguous)
        }
        XCTAssertEqual(
            GlideVoiceCommand.parse("Wklej w T3 Code: wklej screen z opisem do T3"),
            .draftT3("wklej screen z opisem do T3")
        )
        XCTAssertEqual(
            GlideVoiceCommand.parse("Wklej w T3 Code screen nie działa"),
            .draftT3("screen nie działa")
        )
    }

    /// Guard for the tolerant “Wklej pierwszy tekst”: other nouns, other destinations and negation stay with the model.
    func testFirstTextToleranceLeavesOtherRequestsAndDictationAlone() {
        for untouched in ["Przenieś pierwszy akapit", "Wklej pierwszy tekst do maila",
                          "Nie wklejaj pierwszego tekstu", "Wklej pierwszy test"] {
            XCTAssertNil(LocalCommand.recognize(untouched), "Must not intercept: \(untouched)")
        }
        XCTAssertEqual(LocalCommand.recognize("Wklej w T3 Code text do poprawy"), .glide(.draftT3("text do poprawy")))
    }

    func testMisheardShelfPasteRunsAsTheCanonicalCommand() {
        let first = NoteCommand.paste(1, content: .text, scope: .texts)
        let firstToT3 = NoteCommand.draftT3(newThread: false, position: 1, content: .text, scope: .texts, activeT3Only: true)
        let fullFirst = NoteCommand.draftT3(newThread: false, position: 1, content: .text, scope: .texts)
        let fourth = NoteCommand.paste(4, content: .image, scope: .images)
        let fourthToT3 = NoteCommand.draftT3(newThread: false, position: 4, content: .image, scope: .images, activeT3Only: true)
        let cases: [(String, NoteCommand)] = [
            ("W klej pierwszy tekst", first), ("Wklei pierwszy tekst", first), ("Wkleić pierwszy tekst", first),
            ("Wklejaj pierwszy tekst", first), ("Hej Hyperglide, wklei pierwszy tekst", first),
            ("Wklej pierwszy text", first), ("Wklej pierwszego textu", first), ("Wklej text 1 do T3 Code", firstToT3),
            ("Okej, wklej pierwszy tekst", first), ("Ok wklej pierwszy tekst", first), ("Dobra, wklej pierwszy tekst", first),
            ("No wklej pierwszy tekst", first), ("No to w klej pierwszy text", first),
            ("Okej, Hyperglide, proszę wklej pierwszy tekst", first),
            ("Wklej pierwszy tekst tutaj", first), ("Wklej tekst nr 1 teraz, ale nie wysyłaj", first),
            ("Wklej screen 4 tu", fourth), ("Wklei screen 4 tutaj do T3 Code", fourthToT3),
            ("Wklej drugi wpis teraz", .paste(2, content: .entry, scope: .all)),
            // The full command that names the Shelf.
            ("Wkleić pierwszy tekst z półki do T3", fullFirst), ("W klej pierwszy tekst z półki do T3", fullFirst),
            ("Wklejaj pierwszy text z pułki do T3 Code", fullFirst), ("Okej, wklej pierwszy tekst z półki do T3", fullFirst),
            ("Wklei pierwszy tekst z półki do nowego wątku w T3 Code",
             .draftT3(newThread: true, position: 1, content: .text, scope: .texts)),
        ]
        for (input, expected) in cases {
            XCTAssertEqual(GlideVoiceCommand.parse(input), .note(expected), input)
        }
        // The safeguards of the canonical form hold for the misheard one.
        for refused in ["Wklei pierwszy tekst i wyślij", "Okej, wklej pierwszy text i wyślij", "Wklej drugi screen tutaj i wyślij",
                        "Wkleić pierwszy tekst z półki do T3 i wyślij"] {
            XCTAssertEqual(GlideVoiceCommand.parse(refused), .clarifyShelfTransfer, refused)
        }
    }

    func testIncompleteShelfPasteIsRefusedWithItsKindAndNumber() {
        let cases: [(String, NoteCommand.PositionScope?, Int?)] = [
            ("Wklej pierwszy", nil, 1), ("Wklej drugi", nil, 2), ("Okej, wklei pierwszy", nil, 1), ("Wklej pierwszy do T3", nil, 1),
            ("Wklej pierwszy teks", .texts, 1), ("Wklej teks 3", .texts, 3), ("Wklej pierwsze teksty", .texts, 1),
            ("Wklej jeden tekst", .texts, 1), ("Wklej jeden text", .texts, 1),
            ("Wklej pierwszą notatkę", .all, 1), ("Wklej notatkę nr 2 do T3 Code", .all, 2),
            ("Wkleję pierwszy tekst", .texts, 1), ("Wkleję drugi screen", .images, 2), ("Wkleję drugi wpis", .all, 2),
            ("Wkleję pierwszy tekst z półki do T3", .texts, 1), ("Wkleję pierwszy teks", .texts, 1),
            // An unusable number is not repeated.
            ("Wklej zerową notatkę", .all, nil), ("Wklej notatkę nr -2", .all, nil),
        ]
        for (input, scope, position) in cases {
            XCTAssertEqual(GlideVoiceCommand.parse(input), .clarifyShelfPaste(scope: scope, position: position), input)
        }
    }

    func testShelfPasteToleranceKeepsDictationQuotesNegationAndForeignTargets() {
        for untouched in [
            "Przenieś pierwszy akapit", "Wklej pierwszy tekst do maila", "Wklei pierwszy tekst do maila",
            "Wklej pierwszy text do maila", "Wkleję pierwszy tekst do maila", "Wklej pierwszą notatkę do maila",
            "Wklej jeden tekst do Safari", "Nie wklejaj pierwszego tekstu", "Okej, nie wklejaj pierwszego tekstu",
            "Nie wkleję pierwszego tekstu", "Wklej pierwszy test", "Wklej mój tekst", "Wklej text", "Wklej dwa teksty",
            "Wklej „pierwszy teks”", "„Wklej pierwszy”", "Wklej: pierwszy", "Wklei: pierwszy tekst",
            "Okej, pierwszy tekst", "Wklej pierwszy text.txt", "Okej, wklej w T3: ostatni wpis z półki",
        ] {
            XCTAssertNil(GlideVoiceCommand.parse(untouched), "Must not intercept: \(untouched)")
        }
        for (input, draft) in [
            ("Wklej w T3 Code text do poprawy", "text do poprawy"), ("Wklej w T3 Code text 1", "text 1"),
            ("Wklej w T3 Code: pierwszy text", "pierwszy text"), ("Wklej do T3 pierwszy", "pierwszy"),
            ("Wpisz w T3 Code: wklei pierwszy text", "wklei pierwszy text"),
        ] {
            XCTAssertEqual(GlideVoiceCommand.parse(input), .draftT3(draft), input)
        }
        XCTAssertEqual(GlideVoiceCommand.parse("Zapisz na półce: okej, wklej pierwszy text"),
                       .note(.save(.text, "okej, wklej pierwszy text")))
        // Saving with an unknown noun was refused locally and still is.
        XCTAssertEqual(GlideVoiceCommand.parse("Wrzuć text na półkę"), .clarifyShelfTransfer)
    }

    func testTextToT3WithoutASourceAsksForTheSource() {
        for phrase in [
            "Wklej tekst do T3", "wklej tekst do t3 code", "wklej tekst do t3code", "Wklej tekst do T3 Code (Beta).",
            "Wklej wpis do T3 Code", "Wklej tekst w T3", "Wstaw tekst do T3", "Wklej text do T3", "Wklej teks do T3",
            "Okej, wklei tekst do te trzy", "Hej Hyperglide, wklej tekst do T3, proszę", "Wkleję tekst do T3",
            "Wklej tekst do nowego wątku w T3", "Wklej tekst do T3, bez wysyłania", "Wklej tekst do T3 i nie wysyłaj",
            "Wklej tekst do T3 i wyślij", "Wklej tekst do T3 i od razu wyślij", "Wklej wpis do T3 Code, a potem wyślij to",
        ] {
            XCTAssertEqual(GlideVoiceCommand.parse(phrase), .clarifyPasteSource, phrase)
        }
        for untouched in [
            "Wklej tekst", "Wklej wpis", "Wklej tekst i wyślij", "Wklej tekst ze schowka do T3", "Wklej tekst.txt do T3",
            "Wklej mój tekst do T3", "Wklej tekst do T3 i popraw testy", "Wklej tekst do maila", "Wklej tekst do maila i wyślij",
            "Nie wklejaj tekstu do T3", "Wklej „tekst” do T3", "Wklej tekst do T3: popraw testy",
        ] {
            XCTAssertNil(LocalCommand.recognize(untouched), "Must not intercept: \(untouched)")
        }
        for (input, draft) in [
            ("Wklej do T3: tekst", "tekst"), ("Wklej do T3: tekst i wyślij", "tekst i wyślij"),
            ("Wklej w T3 tekst popraw testy", "popraw testy"), ("Wklej w T3 tekst wyślij raport", "wyślij raport"),
            ("Wpisz w T3 Code: wklej tekst do T3", "wklej tekst do T3"),
        ] {
            XCTAssertEqual(GlideVoiceCommand.parse(input), .draftT3(draft), input)
        }
        XCTAssertEqual(GlideVoiceCommand.parse("Wklej tekst z półki do T3"),
                       .note(.draftT3(newThread: false, content: .text)))
        XCTAssertEqual(GlideVoiceCommand.parse("Zapisz na półce: wklej tekst do T3"),
                       .note(.save(.text, "wklej tekst do T3")))
    }

    func testIncompleteShelfPasteWithASendRequestIsRefusedWithTheSameHint() {
        let cases: [(String, NoteCommand.PositionScope?, Int?)] = [
            ("Wklej pierwszy teks i wyślij", .texts, 1), ("Wklej pierwszy i wyślij", nil, 1),
            ("Wklej pierwszy do T3 i wyślij", nil, 1), ("Wklej drugi, a potem wyślij to", nil, 2),
            ("Wklej pierwsze teksty i prześlij", .texts, 1), ("Wklej jeden tekst i wyślij", .texts, 1),
            ("Wklej pierwszą notatkę i od razu wyślij", .all, 1), ("Okej, wklei pierwszy i wyślij wiadomość", nil, 1),
            ("Wkleję pierwszy tekst i wyślij", .texts, 1), ("Wkleję drugi screen i wyślij", .images, 2),
        ]
        for (input, scope, position) in cases {
            XCTAssertEqual(GlideVoiceCommand.parse(input), .clarifyShelfPaste(scope: scope, position: position), input)
        }
        for untouched in ["Wklej pierwszy akapit i wyślij", "Wklej pierwszy i wyślij do Ani",
                          "Wklej pierwszy teks do maila i wyślij", "Wklej i wyślij", "„Wklej pierwszy” i wyślij"] {
            XCTAssertNil(LocalCommand.recognize(untouched), "Must not intercept: \(untouched)")
        }
        // A complete command with a send request keeps its own refusal.
        XCTAssertEqual(GlideVoiceCommand.parse("Wklej pierwszy tekst i wyślij"), .clarifyShelfTransfer)
    }

    /// A question orders nothing: neither a corrected mishearing nor a new refusal answers it.
    func testQuestionAboutAPasteStaysWithTheModel() {
        for question in [
            "Okej, wkleić pierwszy tekst?", "Wkleić pierwszy tekst?", "Wklei pierwszy tekst?", "W klej pierwszy tekst ?",
            "Okej, wklej pierwszy tekst?", "Wklej pierwszy text?", "Wklej pierwszy tekst tutaj?", "Wkleję pierwszy tekst?!",
            "Wklej pierwszy?", "Wklej pierwszy teks?", "Wklej pierwszą notatkę?", "Wklej tekst do T3?",
            "Wklej pierwszy teks i wyślij go do T3?",
        ] {
            XCTAssertNil(LocalCommand.recognize(question), "Must not intercept: \(question)")
        }
        // The canonical form worked with a question mark before the tolerance and still does.
        let first = NoteCommand.paste(1, content: .text, scope: .texts)
        XCTAssertEqual(GlideVoiceCommand.parse("Wklej pierwszy tekst?"), .note(first))
        XCTAssertEqual(GlideVoiceCommand.parse("Wklej pierwszy tekst i wyślij?"), .clarifyShelfTransfer)
        // Only the end counts.
        XCTAssertEqual(GlideVoiceCommand.parse("Okej? Wklei pierwszy tekst."), .note(first))
    }

    /// The grammar the user's own shortcuts are checked against: no correction, no hint, the rest unchanged.
    func testStrictGrammarLeavesOutCorrectionsAndHintsOnly() {
        for tolerated in [
            "W klej pierwszy tekst", "Wklei pierwszy tekst", "Okej, wklej screen do T3", "Wklej pierwszy text",
            "Wklej pierwszy tekst tutaj", "Wklej pierwszy", "Wklej tekst do T3", "Wkleję pierwszy tekst", "Wklej drugą notatkę",
        ] {
            XCTAssertNil(GlideVoiceCommand.parse(tolerated, tolerant: false), tolerated)
            XCTAssertNotNil(GlideVoiceCommand.parse(tolerated), tolerated)
        }
        for canonical in [
            "Wklej pierwszy tekst", "Wklej screen 4 do T3 Code", "Wklej drugi screen z opisem", "Wklej screen do T3",
            "Wklej pierwszy tekst i wyślij", "Wklej drugi tekst z półki do nowego wątku w T3 Code", "Pokaż półkę",
            "Zapisz na półce: okej, wklej pierwszy text", "Wpisz w T3 Code: wklei tekst", "Otwórz T3 Code",
        ] {
            XCTAssertNotNil(GlideVoiceCommand.parse(canonical, tolerant: false), canonical)
            XCTAssertEqual(GlideVoiceCommand.parse(canonical, tolerant: false), GlideVoiceCommand.parse(canonical), canonical)
        }
    }

    func testIncompleteShelfPasteSentToT3IsRefusedWithTheSameHint() {
        let cases: [(String, NoteCommand.PositionScope?, Int?)] = [
            ("Wklej pierwszy teks i wyślij go do T3", .texts, 1), ("Wklej pierwszy teks i wyślij to do T3 Code", .texts, 1),
            ("Wklej pierwszy teks, wyślij w T3", .texts, 1), ("Wklej drugi teks, a potem od razu wyślij go do te trzy", .texts, 2),
            ("Wklej pierwszy i wyślij wiadomość do T3 Code (Beta).", nil, 1), ("Wklej pierwszy teks i wyślij go teraz do T3", .texts, 1),
            ("Wklej pierwszy teks i wyślij do T3 od razu, proszę", .texts, 1),
            ("Wklej pierwszą notatkę do T3 i wyślij to w T3", .all, 1), ("Wkleję pierwszy tekst i wyślij go do T3", .texts, 1),
        ]
        for (input, scope, position) in cases {
            XCTAssertEqual(GlideVoiceCommand.parse(input), .clarifyShelfPaste(scope: scope, position: position), input)
        }
        XCTAssertEqual(GlideVoiceCommand.parse("Wklej tekst i wyślij go do T3"), .clarifyPasteSource)
        for untouched in [
            "Wklej pierwszy teks i wyślij go do maila", "Wklej pierwszy teks i wyślij go do Ani w T3",
            "Wklej pierwszy teks i wyślij go do T3 i popraw testy", "Wklej pierwszy akapit i wyślij go do T3",
            "Wklej i wyślij do T3", "Wklej tekst i wyślij",
        ] {
            XCTAssertNil(LocalCommand.recognize(untouched), "Must not intercept: \(untouched)")
        }
        // A complete command with a send request keeps its own refusal.
        XCTAssertEqual(GlideVoiceCommand.parse("Wklej pierwszy tekst i wyślij go do T3"), .clarifyShelfTransfer)
    }

    func testIncompleteShelfPasteSentLaterIsRefusedWithTheSameHint() {
        for conjunction in ["a następnie", "następnie", "i następnie", "a później", "później", "po czym"] {
            for (ending, input) in [
                ("bare", "Wklej pierwszy teks, \(conjunction) wyślij"),
                ("object and T3", "Wklej pierwszy teks, \(conjunction) wyślij go do T3"),
                ("at once", "Wklej pierwszy teks do T3 Code, \(conjunction) od razu to wyślij"),
            ] {
                XCTAssertEqual(GlideVoiceCommand.parse(input), .clarifyShelfPaste(scope: .texts, position: 1),
                               "\(ending): \(input)")
            }
            XCTAssertEqual(GlideVoiceCommand.parse("Wklej tekst do T3, \(conjunction) wyślij"), .clarifyPasteSource, conjunction)
            for untouched in ["Wklej pierwszy teks do maila, \(conjunction) wyślij",
                              "Wklej pierwszy teks, \(conjunction) wyślij go do maila",
                              "Wklej pierwszy teks, \(conjunction) popraw testy"] {
                XCTAssertNil(LocalCommand.recognize(untouched), "Must not intercept: \(untouched)")
            }
        }
    }

    func testIncompleteShelfPasteRemembersTheNewThread() {
        let cases: [(String, NoteCommand.PositionScope?, Int?, Bool)] = [
            ("Wklej drugi teks do nowego wątku w T3", .texts, 2, true), ("Wklej drugi w nowym wątku w T3 Code", nil, 2, true),
            ("Wklej drugą notatkę do T3 w nowym wątku", .all, 2, true), ("Wkleję drugi screen do nowego wątku w T3", .images, 2, true),
            ("Wklej drugi teks i wyślij go do nowego wątku w T3", .texts, 2, true),
            ("Wklej drugi teks do bieżącego wątku w T3", .texts, 2, false), ("Wklej drugi teks do T3", .texts, 2, false),
        ]
        for (input, scope, position, newThread) in cases {
            XCTAssertEqual(GlideVoiceCommand.parse(input),
                           .clarifyShelfPaste(scope: scope, position: position, newThread: newThread), input)
        }
    }

    /// Guard for the refusal of “wklej tekst do T3”: dictated words and a numbered text keep their meaning.
    func testTextToT3RefusalLeavesDictationAndNumberedTextAlone() {
        XCTAssertEqual(LocalCommand.recognize("Wklej do T3: tekst"), .glide(.draftT3("tekst")))
        XCTAssertEqual(LocalCommand.recognize("Wklej w T3 tekst popraw testy"), .glide(.draftT3("popraw testy")))
        XCTAssertEqual(
            LocalCommand.recognize("Wklej tekst 1 do T3"),
            .glide(.note(.draftT3(newThread: false, position: 1, content: .text, scope: .texts, activeT3Only: true)))
        )
    }

    // MARK: - Families turned off together

    /// Every phrasing, corrected mishearing and hint of a command belongs to the one that Settings turns off.
    func testEveryPhrasingBelongsToTheFamilyOfItsCommand() {
        let cases: [(CommandFamily, [String])] = [
            (.model, ["Przełącz na Astrę", "wlacz astre", "Zmień model na GPT 6.2 Sol", "Przełącz na haiku", "Wróć do Sonneta."]),
            (.effort, ["Ustaw poziom rozumowania na niski", "Ustaw effort na wysoki", "effort na max"]),
            (.saveScreen, ["Zapisz ekran na półce", "Zapisz ekran na półce z opisem: dobry kadr"]),
            (.note, ["Zapisz na półce: plan", "Dodaj do półki: plan"]),
            (.quote, ["Zapisz zaznaczenie na półce"]),
            (.paste, ["Zapisz schowek na półce"]),
            (.recall, ["Skopiuj ostatni wpis z półki", "Skopiuj drugi wpis z półki"]),
            (.show, ["Pokaż półkę", "Pokaż drugi wpis z półki"]),
            (.shelfT3, ["Wklej trzeci screen", "Wklej z półki do T3", "Wklei pierwszy tekst", "Wklej pierwszy", "Wklej tekst do T3"]),
            (.draftT3, ["Wpisz w T3 Code: popraw testy", "Wklej do T3: tekst"]),
            (.marker, ["Dodaj marker", "postaw znacznik", "Dodaj marker tutaj"]),
            (.pause, ["Wstrzymaj nagrywanie", "Zatrzymaj nagrywanie"]),
            (.finish, ["Zakończ nagrywanie", "Stop nagrywania"]),
            (.endConversation, ["Zakończ rozmowę", "Wyłącz rozmowę"]),
        ]
        for (family, phrases) in cases {
            for phrase in phrases { XCTAssertEqual(CommandFamily.owner(of: phrase), family, phrase) }
        }
        for free in ["co jest na ekranie", "Nie przełącz na Astrę", "Nie dodaj marker", "Dodaj marker i zapisz ekran",
                     "„Dodaj marker”", "Stop", "Anuluj", "Nie zapisuj na półce", "Zapisz notatkę"] {
            XCTAssertNil(CommandFamily.owner(of: free), free)
        }
    }

    /// The parser alone refuses “Zapisz na półce” and leaves “Wpisz w T3 Code” to the model: they still have an owner.
    func testCommandWithoutItsDictationStillHasAFamily() {
        XCTAssertEqual(LocalCommand.recognize("Zapisz na półce"), .glide(.clarifyNote))
        XCTAssertNil(LocalCommand.recognize("Wpisz w T3 Code"))
        for strict in [false, true] {
            XCTAssertEqual(CommandFamily.owner(of: "Zapisz na półce", strict: strict), .note)
            XCTAssertEqual(CommandFamily.owner(of: "Wpisz w T3 Code", strict: strict), .draftT3)
        }
    }

    /// A closing colon hides a short paste from the parser, not from its switch. A distorted phrase stays free.
    func testShortPasteWithAClosingColonStillHasAFamily() {
        XCTAssertNil(LocalCommand.recognize("Wklej pierwszy tekst:"))
        for phrase in ["Wklej pierwszy tekst:", "Wklej drugi screen : ", "Wklej screen 4 do T3 Code:"] {
            XCTAssertEqual(CommandFamily.owner(of: phrase), .shelfT3, phrase)
        }
        for free in ["Okej, wklej pierwszy tekst:", "Wklei pierwszy tekst:", "Wklej pierwszy tekst: plan", ":", ""] {
            XCTAssertNil(CommandFamily.owner(of: free), free)
        }
    }

    func testDisabledCommandGivesAwayOnlyItsOwnPrefixes() {
        for words in [["wpisz", "w", "t3"], ["wklej", "pierwszy"]] {
            XCTAssertTrue(GlideVoiceCommand.conflictsWithPayloadCommandPrefix(words), "\(words)")
        }
        XCTAssertFalse(GlideVoiceCommand.conflictsWithPayloadCommandPrefix(["wpisz", "w", "t3"], disabled: [.draftT3]))
        XCTAssertTrue(GlideVoiceCommand.conflictsWithPayloadCommandPrefix(["wpisz", "w", "t3"], disabled: [.shelfT3]))
        XCTAssertFalse(GlideVoiceCommand.conflictsWithPayloadCommandPrefix(["wklej", "pierwszy"], disabled: [.shelfT3]))
        XCTAssertTrue(GlideVoiceCommand.conflictsWithPayloadCommandPrefix(["wklej", "pierwszy"], disabled: [.draftT3]))
    }

    // MARK: - Misheard T3 Code Destinations

    func testMisheardT3CodeDestinationMatchesCanonicalShelfCommands() {
        let shortScreen4 = GlideVoiceCommand.note(
            .draftT3(newThread: false, position: 4, content: .image, scope: .images, activeT3Only: true)
        )
        let shortScreen3 = GlideVoiceCommand.note(
            .draftT3(newThread: false, position: 3, content: .image, scope: .images, activeT3Only: true)
        )
        let shortScreen4WithCaption = GlideVoiceCommand.note(
            .draftT3(newThread: false, position: 4, content: .imageWithCaption, scope: .images, activeT3Only: true)
        )
        let fullScreen4 = GlideVoiceCommand.note(
            .draftT3(newThread: false, position: 4, content: .image, scope: .images, activeT3Only: false)
        )
        let newThreadScreen4 = GlideVoiceCommand.note(
            .draftT3(newThread: true, position: 4, content: .image, scope: .images, activeT3Only: false)
        )

        // Exact reported STT phrase and parity with canonical forms.
        XCTAssertEqual(GlideVoiceCommand.parse("Wklej screen 4 dote trzy kołd"),
                       GlideVoiceCommand.parse("Wklej screen 4 do T3 Code"))
        XCTAssertEqual(GlideVoiceCommand.parse("Wklej screen 4 z półki dote trzy kołd"),
                       GlideVoiceCommand.parse("Wklej screen 4 z półki do T3 Code"))

        // Closed list of accepted "Code" forms (existing code/kod + non-word mishearings) with both "dote" and "do te".
        let codeForms = ["kod", "kołd", "kold", "kołt", "kolt", "koud", "code"]
        for form in codeForms {
            for phrase in [
                "Wklej screen 4 dote trzy \(form)",
                "Wklej screen 4 do te trzy \(form)",
                "Wklej screen 4 dote 3 \(form)",
                "Wklej screen 4 do t3 \(form)",
                "Wklej screen 4 do t 3 \(form)",
                "Wklej screen 4 dot3 \(form)",
                "Wklej screen 4 dote3 \(form)",
                "Wklej screen cztery dote trzy \(form)",
            ] {
                XCTAssertEqual(GlideVoiceCommand.parse(phrase, tolerant: true), shortScreen4, phrase)
            }
            XCTAssertEqual(GlideVoiceCommand.parse("Wklej screen 4 z półki dote trzy \(form)", tolerant: true),
                           fullScreen4, form)
            XCTAssertEqual(GlideVoiceCommand.parse("Wklej screen 4 do nowego wątku w te trzy \(form)", tolerant: true),
                           newThreadScreen4, form)
        }

        let cases: [(String, GlideVoiceCommand)] = [
            ("Wklej screen 4 dote trzy", shortScreen4),
            ("Wklej screen 4 dot3", shortScreen4),
            ("Wklej screen 4 dote3", shortScreen4),
            ("Wklej screen 4 dote 3", shortScreen4),
            ("Wklej screen 4 dote trzy kołd beta", shortScreen4),
            ("Wklej screen 4 dote trzy beta", shortScreen4),
            ("Wklej screen 4 dot3 beta", shortScreen4),
            ("Wklej screen 4 dote3 beta", shortScreen4),
            ("Wklej screen cztery do te trzy kołd", shortScreen4),
            ("Wklej screen 3 dote trzy kołd", shortScreen3),
            ("Wklej screen 4 z opisem dote trzy kołd", shortScreen4WithCaption),
            ("Wklej screen 4 z opisem do te trzy kołd", shortScreen4WithCaption),
            ("Wklej screen 4 dote trzy kołd, bez wysyłania", shortScreen4),
            ("Wstaw screen 4 dote trzy kołd", shortScreen4),
            ("Wklej screen 4 z półki dot3", fullScreen4),
            ("Wklej screen 4 z półki dote3", fullScreen4),
            ("Wklej screen 4 z półki dote 3 kołd", fullScreen4),
            ("Wklej screen 4 z półki dote trzy", fullScreen4),
            ("Wklej screen 4 z półki do te trzy kołd", fullScreen4),
            ("Wklej screen 4 z półki do nowego wątku w te trzy kołd", newThreadScreen4),
            ("Wklej tekst 1 dote trzy kołd", .note(.draftT3(newThread: false, position: 1, content: .text, scope: .texts, activeT3Only: true))),
            ("Wklej wpis 2 do t3 kołd", .note(.draftT3(newThread: false, position: 2, content: .entry, scope: .all, activeT3Only: true))),
        ]
        for (input, expected) in cases {
            XCTAssertEqual(GlideVoiceCommand.parse(input, tolerant: true), expected, input)
        }

        // Strict grammar (`tolerant: false`, used by CommandAlias collision checks) stays unchanged.
        for toleratedOnly in [
            "Wklej screen 4 dote trzy kołd",
            "Wklej screen 4 do te trzy kołd",
            "Wklej screen 4 dot3",
            "Wklej screen 4 dote3",
            "Wklej screen 4 dote 3 kołd",
            "Wklej screen 4 do nowego wątku w te trzy kołd",
        ] {
            XCTAssertNil(GlideVoiceCommand.parse(toleratedOnly, tolerant: false), toleratedOnly)
        }
        XCTAssertEqual(GlideVoiceCommand.parse("Wklej screen 4 do t3 kołd", tolerant: false),
                       .clarifyShelfTransfer)
        XCTAssertEqual(GlideVoiceCommand.parse("Wklej screen 4 z półki dote trzy kołd", tolerant: false),
                       .clarifyShelfTransfer)
        XCTAssertEqual(GlideVoiceCommand.parse("Wklej screen 4 do T3 Code", tolerant: false), shortScreen4)
        XCTAssertEqual(GlideVoiceCommand.parse("Wklej screen 4 z półki do T3 Code", tolerant: false), fullScreen4)
    }

    func testMisheardT3CodeDestinationRespectsSafetyBoundaries() {
        // Without an entry number, the whitelist does not match and the base result stands.
        XCTAssertEqual(GlideVoiceCommand.parse("Wklej screen do T3 Code"), .clarifyShelfTransfer)
        for clarify in [
            "Wklej tekst 1 do t3 kot",
            "Wklej wpis 2 w te 3 kody",
            "Wklej screen 4 do t3 cold",
            "Wklej screen 4 do t3 coat",
            "Wklej screen 4 do t3 coda",
            "Wklej screen 4 do t3 kodu",
            "Wklej screen 4 do t3 kołd QR",
            "Wklej screen 4 z półki w te trzy kold QR",
            "Wklej do T3 kołd screen 4 z półki",
        ] {
            XCTAssertEqual(GlideVoiceCommand.parse(clarify, tolerant: true), .clarifyShelfTransfer, clarify)
        }

        // Existing T3 dictation keeps precedence over misheard destination words.
        for (input, payload) in [
            ("Wklej do T3 kot screen 4", "kot screen 4"),
            ("Wklej do T3 kołd screen 4", "kołd screen 4"),
            ("Wklej do T3 kołt screen 4", "kołt screen 4"),
            ("Wklej do T3 koud screen 4", "koud screen 4"),
            ("Wklej do T3 cold screen 4", "cold screen 4"),
            ("Wklej do T3 kody screen 4", "kody screen 4"),
            ("Wklej do T3 kodu screen 4", "kodu screen 4"),
            ("Wklej do T3 coat screen 4", "coat screen 4"),
            ("Wklej do T3 coda screen 4", "coda screen 4"),
        ] {
            XCTAssertEqual(GlideVoiceCommand.parse(input, tolerant: true), .draftT3(payload), input)
            XCTAssertEqual(GlideVoiceCommand.parse(input, tolerant: false), .draftT3(payload), input)
        }

        // A send request is outside the whitelist; the unchanged base grammar asks instead of acting.
        XCTAssertEqual(GlideVoiceCommand.parse("Wklej screen 4 dote trzy kołd i wyślij", tolerant: true), .clarifyShelfTransfer)
        XCTAssertEqual(GlideVoiceCommand.parse("Wklej screen 4 dote trzy kołd i wyślij", tolerant: false), .clarifyShelfTransfer)

        // Dictation, foreign destinations, removed real words, unnumbered/quoted/send phrases outside whitelist stay untouched (base: nil).
        for untouched in [
            "napisz, że dote trzy koty śpią",
            "wklej to do trzech kodów",
            "te trzy kody są złe",
            "Wklej tekst 1 w te trzy kody",
            "Wklej tekst 1 w te trzy kody QR",
            "Wklej tekst 1 w te trzy kold QR",
            "Wklej screen 4 do te trzy kody",
            "Wklej screen 4 do te trzy kodu",
            "Wklej screen 4 do te trzy kot",
            "Wklej screen 4 do te trzy cold",
            "Wklej screen 4 do te trzy coat",
            "Wklej screen 4 do te trzy coda",
            "Wklej screen 4 dote trzy kołd QR",
            "Wklej screen 4 dot3 kołd QR",
            "Wklej screen 4 dote3 kołd QR",
            "Wklej screen 4 dote 3 kołd QR",
            "Wklej screen dote trzy kołd",
            "Wklej screen dote 3 kołd",
            "Wklej screen dot3",
            "Wklej screen dote3",
            "Wklej screen do te trzy kołd",
            "Wklej „screen 4” dote trzy kołd",
            "Wklej screen 4 do Safari",
            "Wklej screen 4 do kodu",
            "Wklej screen 4 do trzech plików",
            "Wklej screen 4 dote trzy koty",
            "Wklej screen 4 do te trzy koty",
            "Wklej screen 4 dote trzy pola",
            "Wklej screen 4 dote3kold",
            "Wklej screen 4 dot3kold",
            "Wklej screen 4 do dote trzy kołd",
            "Wklej screen 4 dote trzy kołd?",
            "Wklej screen 4: dote trzy kołd",
            "Wklej screen 4.png dote trzy kołd",
        ] {
            XCTAssertNil(GlideVoiceCommand.parse(untouched, tolerant: true), untouched)
            XCTAssertNil(GlideVoiceCommand.parse(untouched, tolerant: false), untouched)
        }
    }

    func testMisheardT3CodeDestinationOutsideCanonicalSlotKeepsBaseResult() {
        let baseCases: [(String, GlideVoiceCommand?)] = [
            // Round 3 audit cases: destination before entry, trailing entry noun, future tense verb.
            ("Wklej mi dote trzy kołd screen 4", nil),
            ("Wklej do nowego wątku w te trzy kołd screen 4", nil),
            ("Wklej mi dote trzy kołd screen 4 z półki", .clarifyShelfTransfer),
            ("Wklej screen 4 dote trzy kołd tekst", nil),
            ("Wkleję screen 4 dote trzy kołd", nil),
            // Every other base grammar alternative where destination precedes entry or an entry noun/thread follows destination.
            ("Otwórz nowy wątek w dote trzy kołd i wklej screen 4", nil),
            ("Wklej do obecnego wątku w te trzy kołd screen 4", nil),
            // Final audit: a question mark inside the utterance and a current-thread phrase stay outside the whitelist.
            ("Wklej screen 4 dote trzy kołd? Bez wysyłania.", nil),
            ("Wklej screen 4 do obecnego wątku w te trzy kołd", nil),
            ("Skopiuj screen 4 z półki i wklej dote trzy kołd", .clarifyShelfTransfer),
            ("Weź screen 4 z półki i wklej dote trzy kołd", .clarifyShelfTransfer),
            ("Wklej screen 4 dote trzy kołd z opisem", nil),
            ("Wklej screen 4 dote trzy kołd do nowego wątku", nil),
            ("Wklej screen 4 dote trzy kołd w nowym wątku", nil),
            ("Wklej tekst 1 z opisem dote trzy kołd", nil),
            // An unusable number is outside the whitelist; the base grammar asks which entry is meant.
            ("Wklej screen 0 dote trzy kołd", .clarifyShelfTransfer),
            ("Wklej zerowy screen dote trzy kołd", .clarifyShelfTransfer),
            ("Wklej screen 2.5 dote trzy kołd", .clarifyShelfTransfer),
            ("Wklej screen -4 dote trzy kołd", .clarifyShelfTransfer),
            // Unnumbered Shelf requests stay .clarifyShelfTransfer (never a transfer with position: nil).
            ("Wklej z półki dote trzy kołd", .clarifyShelfTransfer),
            ("Półka dote trzy kołd", .clarifyShelfTransfer),
            ("Wklej screen z półki dote trzy kołd", .clarifyShelfTransfer),
            ("Wklej z półki dot3", .clarifyShelfTransfer),
            ("Wklej z półki dote3", .clarifyShelfTransfer),
            ("Wklej z półki dote 3 kołd", .clarifyShelfTransfer),
            ("Półka dot3", .clarifyShelfTransfer),
            ("Półka dote3", .clarifyShelfTransfer),
            ("Wklej tekst dote trzy kołd", nil),
            ("Wklej pierwszy dote trzy kołd", nil),
            // Double "Code" token (real + misheard or doubled misheard) never cascades.
            ("Wklej screen 4 do T3 Code kołd", .clarifyShelfTransfer),
            ("Wklej screen 4 do T3 kod kołd", .clarifyShelfTransfer),
            ("Wklej screen 4 do T3 Code beta kołd", .clarifyShelfTransfer),
            ("Wklej screen 4 do te trzy kołd kod", nil),
            ("Wklej screen 4 dote trzy kołd kołd", nil),
            ("Wklej screen 4 do te trzy kołt kod", nil),
            ("Wklej screen 4 dote trzy koud koud", nil),
            ("Wklej screen 4 z półki do T3 Code kołd", .clarifyShelfTransfer),
            ("Wklej screen 4 z półki dote trzy kołd kołd", .clarifyShelfTransfer),
            // Word-bounded tolerant suffix: "opis" must not match "opisane".
            ("Wklej tekst 1 w te trzy kołd opisane", nil),
            ("Wklej tekst 1 w te trzy kołt opisane", nil),
            ("Wklej tekst 1 w te trzy koud opisane", nil),
            ("Wklej screen 4 dote trzy kołd opisane", nil),
            ("Wklej screen 4 dote trzy kołd screeny", nil),
            // Destination before the entry number, in the middle, doubled, with non-paste verb, or extra text after suffix.
            ("Wklej dote trzy kołd screen 4", nil),
            ("Wklej dot3 screen 4", nil),
            ("Wklej dote3 screen 4", nil),
            ("Wklej dote 3 kołd screen 4", nil),
            ("Wklej w te trzy kołd screen 4", nil),
            ("Wklej do te trzy kołt screen 4", nil),
            ("Wklej do te trzy koud screen 4", nil),
            ("Wklej dote trzy kołd screen 4 z półki", .clarifyShelfTransfer),
            ("Wklej screen 4 dote trzy kołd z półki", .clarifyShelfTransfer),
            ("Wklej screen 4 dote trzy kołd dote trzy kołd", nil),
            ("Wklej screen 4 dot3 dot3", nil),
            ("Wklej screen 4 dote3 dote3", nil),
            ("Wklej screen 4 dote trzy kołd z opisem extra", nil),
            ("Wklej screen 4 dote trzy kołd opis", nil),
            ("Wrzuć screen 4 dote trzy kołd", nil),
            ("Wrzuć screen 4 z półki dote trzy kołd", .clarifyShelfTransfer),
        ]
        for (input, expected) in baseCases {
            XCTAssertEqual(GlideVoiceCommand.parse(input, tolerant: true), expected, input)
            XCTAssertEqual(GlideVoiceCommand.parse(input, tolerant: false), expected, input)
        }
    }

    func testPhrasesWithoutTolerantDestinationMatchBaseResults() {
        let cases: [(String, GlideVoiceCommand?, GlideVoiceCommand?)] = [
            // (input, tolerant: true, tolerant: false) — all values directly from base 45f2059
            ("Wklej screen 4", .note(.paste(4, content: .image, scope: .images)), .note(.paste(4, content: .image, scope: .images))),
            ("Wklej screen 4 do T3 Code", .note(.draftT3(newThread: false, position: 4, content: .image, scope: .images, activeT3Only: true)), .note(.draftT3(newThread: false, position: 4, content: .image, scope: .images, activeT3Only: true))),
            ("Wklej screen 4 z półki do T3 Code", .note(.draftT3(newThread: false, position: 4, content: .image, scope: .images, activeT3Only: false)), .note(.draftT3(newThread: false, position: 4, content: .image, scope: .images, activeT3Only: false))),
            ("Wklej screen 4 do te trzy kod", .note(.draftT3(newThread: false, position: 4, content: .image, scope: .images, activeT3Only: true)), .note(.draftT3(newThread: false, position: 4, content: .image, scope: .images, activeT3Only: true))),
            ("Wklej screen 4 do nowego wątku w T3 Code", .note(.draftT3(newThread: true, position: 4, content: .image, scope: .images, activeT3Only: false)), .note(.draftT3(newThread: true, position: 4, content: .image, scope: .images, activeT3Only: false))),
            ("Wklej screen 4 z opisem do T3 Code", .note(.draftT3(newThread: false, position: 4, content: .imageWithCaption, scope: .images, activeT3Only: true)), .note(.draftT3(newThread: false, position: 4, content: .imageWithCaption, scope: .images, activeT3Only: true))),
            ("Wklej screen 4 do T3 z opisem", .note(.draftT3(newThread: false, position: 4, content: .imageWithCaption, scope: .images, activeT3Only: true)), .note(.draftT3(newThread: false, position: 4, content: .imageWithCaption, scope: .images, activeT3Only: true))),
            ("Wklej do T3 Code screen 4", .note(.draftT3(newThread: false, position: 4, content: .image, scope: .images, activeT3Only: true)), .note(.draftT3(newThread: false, position: 4, content: .image, scope: .images, activeT3Only: true))),
            ("Wklej pierwszy tekst", .note(.paste(1, content: .text, scope: .texts)), .note(.paste(1, content: .text, scope: .texts))),
            ("Wklej pierwszy text", .note(.paste(1, content: .text, scope: .texts)), nil),
            ("Wklei pierwszy tekst", .note(.paste(1, content: .text, scope: .texts)), nil),
            ("W klej pierwszy tekst", .note(.paste(1, content: .text, scope: .texts)), nil),
            ("Okej, wklej pierwszy tekst", .note(.paste(1, content: .text, scope: .texts)), nil),
            ("Wklej pierwszy tekst tutaj", .note(.paste(1, content: .text, scope: .texts)), nil),
            ("Wklej pierwszy", .clarifyShelfPaste(scope: nil, position: 1), nil),
            ("Wklej tekst do T3", .clarifyPasteSource, nil),
            ("Wkleję pierwszy tekst", .clarifyShelfPaste(scope: .texts, position: 1), nil),
            ("Wklej screen do T3", .clarifyShelfTransfer, .clarifyShelfTransfer),
            // Since ticket 38 (D3) a numbered entry without a named destination is pasted where the user works.
            ("Wklej screen 4 z półki", .note(.paste(4, content: .image, scope: .images)), .note(.paste(4, content: .image, scope: .images))),
            ("Wklej screen 4 do Safari", nil, nil),
            ("Wklej screen 4 do T3 Code i wyślij", .clarifyShelfTransfer, .clarifyShelfTransfer),
            ("Wklej do T3: screen 4", .draftT3("screen 4"), .draftT3("screen 4")),
            ("Wklej w T3 Code popraw screen 4", .draftT3("popraw screen 4"), .draftT3("popraw screen 4")),
            ("Wpisz w T3 Code: popraw testy", .draftT3("popraw testy"), .draftT3("popraw testy")),
            ("Zapisz na półce: dobry kadr", .note(.save(.text, "dobry kadr")), .note(.save(.text, "dobry kadr"))),
            ("Pokaż półkę", .note(.show), .note(.show)),
            ("Skopiuj ostatni wpis z półki", .note(.copyLatest), .note(.copyLatest)),
            ("Otwórz T3 Code", .openT3, .openT3),
            ("Ustaw effort na wysoki", .effort("high"), .effort("high")),
            ("Przełącz na Astrę", .selectModel("codex/gpt-6.3-astra"), .selectModel("codex/gpt-6.3-astra")),
            ("Ukryj pasek", .hideBar, .hideBar),
            ("Nowy wątek", .newConversation, .newConversation),
        ]
        for (input, expectedTolerant, expectedStrict) in cases {
            XCTAssertEqual(GlideVoiceCommand.parse(input, tolerant: true), expectedTolerant, "tolerant: \(input)")
            XCTAssertEqual(GlideVoiceCommand.parse(input, tolerant: false), expectedStrict, "strict: \(input)")
        }
    }
}
