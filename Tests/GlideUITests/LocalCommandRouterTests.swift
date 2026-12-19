import GlideCore
import XCTest
@testable import Glide

/// LocalCommandRouter with every side effect mocked: no window, app or recording is touched.
@MainActor
final class LocalCommandRouterTests: XCTestCase {
    private var suite = ""
    private var defaults: UserDefaults!
    private var settings: AppSettings!
    private var events: [String] = []
    private var feedbacks: [(text: String, isError: Bool)] = []
    private var prompts: [String] = []
    private var pendingAnswer: CheckedContinuation<Bool, Never>?
    private var t3Drafts: [String?] = []
    private var t3Result: Result<String, Error> = .success("Otwarto T3 Code (Beta).")
    private var ssResults: [ScreenStudioCommand: Result<String, Error>] = [:]
    private var router: LocalCommandRouter!

    override func setUp() async throws {
        suite = "app.glide.tests.localcommand.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)!
        settings = AppSettings(defaults: defaults, preferredLanguages: ["pl-PL"])
        settings.activateAI(model: "sonnet")
        events = []
        feedbacks = []
        prompts = []
        t3Drafts = []
        ssResults = [:]
        router = makeRouter()
    }

    override func tearDown() async throws {
        pendingAnswer?.resume(returning: false)
        pendingAnswer = nil
        L10n.setSelection(.system)
        defaults.removePersistentDomain(forName: suite)
        router = nil
        settings = nil
    }

    private func makeRouter(
        openT3: (@MainActor (String?) async throws -> String)? = nil,
        shouldHideBarOnRecordingStart: (@MainActor () -> Bool)? = nil
    ) -> LocalCommandRouter {
        let actions = LocalCommandActions(
            openT3: openT3 ?? { [unowned self] draft in
                self.t3Drafts.append(draft)
                self.events.append("t3")
                return try self.t3Result.get()
            },
            screenStudio: { [unowned self] command in
                self.events.append("ss:\(command)")
                return try (self.ssResults[command] ?? .success("ok \(command)")).get()
            },
            note: { [unowned self] command in
                self.events.append("note")
                if command == .save(.selection, "") { throw NoteError.noSelection }
                return "zapisano"
            }
        )
        let perf = PerfTrace(file: FileManager.default.temporaryDirectory.appendingPathComponent("\(suite)-perf.jsonl"),
                             isEnabled: { false })
        return LocalCommandRouter(
            settings: settings,
            confirm: { [unowned self] prompt in
                self.prompts.append(prompt)
                self.events.append("confirm")
                return await withCheckedContinuation { self.pendingAnswer = $0 }
            },
            hideBar: { [unowned self] in self.events.append("hideBar") },
            openSettings: { [unowned self] in self.events.append("settings") },
            clearDrawings: { [unowned self] in self.events.append("clearDrawings") },
            newConversation: { [unowned self] in self.events.append("newConversation") },
            setRecording: { [unowned self] on in self.events.append("recording(\(on))") },
            setConversation: { [unowned self] on in self.events.append("conversation(\(on))") },
            feedback: { [unowned self] text, isError in self.feedbacks.append((text, isError)) },
            actions: actions,
            perf: perf,
            shouldHideBarOnRecordingStart: shouldHideBarOnRecordingStart
        )
    }

    private func answer(_ approved: Bool) {
        pendingAnswer?.resume(returning: approved)
        pendingAnswer = nil
    }

    /// Lets the router's task reach the confirmation prompt.
    private func waitForPrompt(file: StaticString = #filePath, line: UInt = #line) async {
        for _ in 0..<200 where pendingAnswer == nil { await Task.yield() }
        XCTAssertNotNil(pendingAnswer, "no confirmation asked", file: file, line: line)
    }

    private func finish() async { await router.currentTask?.value }

    private var lastFeedback: (text: String, isError: Bool)? { feedbacks.last }

    // MARK: Routing

    func testConversationIsStartedAndEndedByVoice() {
        for phrase in ["Włącz rozmowę.", "Rozpocznij rozmowę", "włącz rozmowę z Glide"] {
            XCTAssertTrue(router.handle(phrase, agentBusy: false), phrase)
            XCTAssertEqual(events.popLast(), "conversation(true)", phrase)
        }
        XCTAssertTrue(feedbacks.isEmpty, "the bar shows that it listens")
        for phrase in ["Zakończ rozmowę.", "Wyłącz rozmowę", "zakończ rozmowę z Glide"] {
            XCTAssertTrue(router.handle(phrase, agentBusy: true), "\(phrase), also while the agent works")
            XCTAssertEqual(events.popLast(), "conversation(false)", phrase)
            XCTAssertEqual(feedbacks.popLast()?.text, "Rozmowa zakończona.")
        }
        for phrase in ["nie włączaj rozmowy", "nie, zakończ rozmowę", "zakończ rozmowę z klientem",
                       "włącz rozmowę na Zoomie", "zakończ nagrywanie rozmowy"] {
            XCTAssertNil(LocalCommand.recognize(phrase), phrase)
        }
        XCTAssertTrue(events.isEmpty)
    }

    func testPolishTranscriptsFromLocalCohereRegressionSet() {
        let cases: [(String, LocalCommand)] = [
            ("Zapisz to.", .glide(.note(.save(.screen, "")))),
            ("Zapisz to z notatku. Podoba mi się animacja na dole.",
             .glide(.note(.save(.screen, "Podoba mi się animacja na dole.")))),
            ("Zapisz notatkę. Wrócić do tego pomysłu jutro.", .glide(.note(.save(.text, "Wrócić do tego pomysłu jutro.")))),
            ("Pokaż notatki.", .glide(.note(.show))),
            ("Zapisz zaznaczenie.", .glide(.note(.save(.selection, "")))),
            ("Zapisz schowek.", .glide(.note(.save(.clipboard, "")))),
            ("Przyłącz na astre.", .glide(.selectModel(AppSettings.astraClipModelID))),
            ("Wpisz w te trzy kod, przygotuj testy.", .glide(.draftT3("przygotuj testy."))),
            ("Wróć do Sonneta.", .glide(.selectModel("sonnet"))),
            ("Dodaj marter.", .screenStudio(.marker)),
            ("Rozpocznij nagrywanie.", .screenStudio(.start)),
            ("Ustaw effort na wysoki.", .glide(.effort("high")))
        ]
        for (transcript, expected) in cases { XCTAssertEqual(LocalCommand.recognize(transcript), expected, transcript) }
        XCTAssertNil(LocalCommand.recognize("Nie dodaj marter."))
        XCTAssertNil(LocalCommand.recognize("Nie przyłącz na astre."))
        XCTAssertEqual(LocalCommand.recognize("Wpisz w T3 Code: .gitignore"), .glide(.draftT3(".gitignore")))
    }

    func testFreeTextGoesToAgent() {
        XCTAssertFalse(router.handle("otwórz Safari i znajdź pogodę na jutro", agentBusy: false))
        XCTAssertFalse(router.handle("otwórz Safari", agentBusy: true))
        XCTAssertTrue(feedbacks.isEmpty)
        XCTAssertTrue(events.isEmpty)
    }

    func testOpeningGlideSettingsIsLocalAndDoesNotCatchSystemSettings() {
        for phrase in ["Otwórz ustawienia Glide.", "Ustawienia Glajd", "pokaż ustawienia Glide"] {
            XCTAssertTrue(router.handle(phrase, agentBusy: false))
        }
        XCTAssertEqual(events, ["settings", "settings", "settings"])
        XCTAssertFalse(router.handle("Otwórz ustawienia systemowe", agentBusy: false))
        XCTAssertFalse(router.handle("Nie otwieraj ustawień Glide", agentBusy: false))
        XCTAssertTrue(router.handle("Ustawienia Glide", agentBusy: true))
        XCTAssertEqual(events.count, 3)
    }

    func testNotesAreLocalEvenWhenCaptureFailsAndCannotTakeFocusFromAgent() async {
        XCTAssertTrue(router.handle("Zapisz notatkę: nie pomiń testów", agentBusy: true))
        await finish()
        XCTAssertEqual(lastFeedback?.text, "zapisano")
        XCTAssertTrue(router.handle("Zapisz zaznaczenie", agentBusy: false))
        await finish()
        XCTAssertEqual(lastFeedback?.isError, true)
        XCTAssertTrue(router.handle("Pokaż notatki", agentBusy: true))
        XCTAssertEqual(events, ["note", "note"])
        XCTAssertTrue(router.handle("Pokaż notatki", agentBusy: false))
        await finish()
        XCTAssertEqual(events, ["note", "note", "note"])
    }

    func testHelpReturnsShortCheatSheet() {
        for phrase in ["Pokaż komendy", "pomoc głosowa.", "pomoc glosowa"] {
            feedbacks = []
            XCTAssertTrue(router.handle(phrase, agentBusy: true), phrase)
            XCTAssertEqual(lastFeedback?.isError, false)
            XCTAssertTrue(lastFeedback?.text.hasPrefix("Komendy głosowe:") == true, phrase)
        }
        XCTAssertTrue(LocalCommandRouter.Messages.help.contains("ustaw effort na wysoki"))
        XCTAssertTrue(LocalCommandRouter.Messages.help.contains("rozpocznij / wstrzymaj / wznów / zakończ nagrywanie"))
        XCTAssertTrue(LocalCommandRouter.Messages.help.contains("nowy wątek"))
        XCTAssertLessThan(LocalCommandRouter.Messages.help.count, 400)
        XCTAssertTrue(events.isEmpty)
    }

    func testNewConversationVoicePhrasesAndBusyRefusal() {
        for phrase in ["nowy wątek", "nowa rozmowa", "wyczyść historię", "zacznij od nowa"] {
            XCTAssertTrue(router.handle(phrase, agentBusy: false), phrase)
            XCTAssertEqual(events.popLast(), "newConversation", phrase)
        }
        XCTAssertTrue(feedbacks.isEmpty, "newConversation handler shows the bar's own brief notice")

        for control in [
            "wyczyść historię przeglądarki",
            "zacznij od nowa ten dokument",
            "otwórz nowy wątek na Slacku",
            "nowa rozmowa z klientem",
            "nie zaczynaj od nowa",
            "nie czyść historii",
        ] {
            XCTAssertFalse(router.handle(control, agentBusy: false), control)
        }
        XCTAssertTrue(events.isEmpty)

        XCTAssertTrue(router.handle("nowy wątek", agentBusy: true))
        XCTAssertTrue(events.isEmpty, "must not interrupt running agent")
        XCTAssertEqual(lastFeedback?.isError, true)
    }

    func testHideBarAndClearDrawingsRunLocally() {
        XCTAssertTrue(router.handle("Ukryj pasek", agentBusy: false))
        XCTAssertTrue(router.handle("wyczyść adnotacje", agentBusy: true))
        XCTAssertEqual(events, ["hideBar", "clearDrawings"])
        XCTAssertEqual(feedbacks.map(\.text), ["Pasek schowany.", "Adnotacje wyczyszczone."])
        XCTAssertFalse(router.isBusy)
    }

    // MARK: Model and effort

    func testModelChangeToAstraKeepsClipConsentOffAndPointsToSettings() {
        settings.astraClipConsent = false
        XCTAssertTrue(router.handle("Zmień model na Astrę", agentBusy: false))
        XCTAssertEqual(settings.model, AppSettings.astraClipModelID)
        XCTAssertFalse(settings.astraClipConsent, "the router must never grant clip consent")
        XCTAssertEqual(lastFeedback?.isError, false)
        XCTAssertEqual(lastFeedback?.text,
                       "Model: \(ModelChoice.displayName(for: AppSettings.astraClipModelID)). Klipy Astry są wyłączone — włączysz je w Ustawienia → Klipy Astry.")
    }

    func testModelChangeToAstraWithConsentHasNoHint() {
        settings.astraClipConsent = true
        XCTAssertTrue(router.handle("przełącz na astra", agentBusy: false))
        XCTAssertEqual(settings.model, AppSettings.astraClipModelID)
        XCTAssertTrue(settings.astraClipConsent)
        XCTAssertFalse(lastFeedback?.text.contains("Astra Clips") ?? true)
    }

    func testModelChangeToClaudeAndSameModel() {
        XCTAssertTrue(router.handle("zmień model na opus", agentBusy: false))
        XCTAssertEqual(settings.model, "opus")
        XCTAssertEqual(lastFeedback?.text, "Model: \(ModelChoice.displayName(for: "opus")).")
        XCTAssertTrue(router.handle("zmień model na opus", agentBusy: false))
        XCTAssertEqual(lastFeedback?.text, "Model \(ModelChoice.displayName(for: "opus")) już jest wybrany.")
        XCTAssertEqual(lastFeedback?.isError, false)
    }

    func testModelAndEffortRefusedWhileAgentWorks() {
        XCTAssertTrue(router.handle("zmień model na opus", agentBusy: true))
        XCTAssertEqual(settings.model, "sonnet")
        XCTAssertEqual(lastFeedback?.isError, true)
        XCTAssertTrue(router.handle("ustaw effort na wysoki", agentBusy: true))
        XCTAssertEqual(settings.effort, "low")
        XCTAssertEqual(lastFeedback?.text, "Agent teraz pracuje — model i effort zmienisz po zakończeniu zadania.")
    }

    func testEffortSetForSelectedModel() {
        XCTAssertTrue(router.handle("ustaw effort na wysoki", agentBusy: false))
        XCTAssertEqual(settings.selectedEffort, "high")
        XCTAssertEqual(lastFeedback?.text, "Effort: High dla \(ModelChoice.displayName(for: "sonnet")).")
        XCTAssertEqual(lastFeedback?.isError, false)
    }

    func testAliasPersistsEditsDeletesAndRespectsBusyPolicy() {
        var shortcut = CommandAlias(phrase: "Myśl mocniej", targetID: "effort")
        settings.saveAlias(shortcut)
        XCTAssertEqual(AppSettings(defaults: defaults, preferredLanguages: ["pl-PL"]).commandAliases, [shortcut])
        XCTAssertTrue(settings.commandPreview(for: "myśl mocniej").contains("High"))
        XCTAssertEqual(settings.selectedEffort, "low")
        XCTAssertTrue(router.handle(settings.expandedCommand("MYSL mocniej!"), agentBusy: true))
        XCTAssertEqual(settings.selectedEffort, "low")
        XCTAssertTrue(router.handle(settings.expandedCommand("Myśl mocniej."), agentBusy: false))
        XCTAssertEqual(settings.selectedEffort, "high")
        shortcut.phrase = "Pracuj szybciej"
        shortcut.targetID = "effort-medium"
        settings.saveAlias(shortcut)
        XCTAssertEqual(settings.commandAliases, [shortcut])
        XCTAssertEqual(settings.expandedCommand("Myśl mocniej"), "Myśl mocniej")
        XCTAssertTrue(router.handle(settings.expandedCommand("Pracuj szybciej"), agentBusy: false))
        XCTAssertEqual(settings.selectedEffort, "medium")
        settings.commandAliases.removeAll()
        XCTAssertTrue(AppSettings(defaults: defaults).commandAliases.isEmpty)
    }

    func testAliasToRecordingStillRequiresConfirmationAndPreviewDoesNothing() async {
        settings.saveAlias(CommandAlias(phrase: "Zaczynamy ujęcie", targetID: "start"))
        XCTAssertTrue(settings.commandPreview(for: "Zaczynamy ujęcie").contains("potwierdzenia"))
        XCTAssertTrue(events.isEmpty && prompts.isEmpty)
        XCTAssertTrue(router.handle(settings.expandedCommand("zaczynamy ujecie"), agentBusy: false))
        await waitForPrompt()
        answer(false)
        await finish()
        XCTAssertFalse(events.contains(where: { $0.contains("start") }))
    }

    func testAliasesRejectConflictsAndUnrelatedSentences() {
        let valid = CommandAlias(phrase: "Daj gazu", targetID: "effort")
        settings.saveAlias(valid)
        for invalid in ["", " ... ", "Tak", "Nie rób tego", "daj gazu!", "Zmień model na Astrę", "otwórz ustawienia glide"] {
            let alias = CommandAlias(phrase: invalid, targetID: "start")
            XCTAssertNotNil(alias.problem(among: settings.commandAliases), invalid)
            settings.saveAlias(alias)
        }
        XCTAssertEqual(settings.commandAliases, [valid])
        for unrelated in ["Nie daj gazu", "powiedz daj gazu", "Daj gazu i wyślij to", "„Daj gazu”", "Zapisz notatkę. Daj gazu"] {
            XCTAssertEqual(settings.expandedCommand(unrelated), unrelated)
        }
    }

    func testAliasesPreservePayloadAndExpandAssistantInstructionsOnlyOnce() {
        settings.saveAlias(CommandAlias(phrase: "Mój pomysł", targetID: "note"))
        XCTAssertEqual(LocalCommand.recognize(settings.expandedCommand("Moj pomysl. Nie usuwać końcówki!")),
                       .glide(.note(.save(.text, "Nie usuwać końcówki!"))))
        XCTAssertNotNil(CommandAlias(phrase: "Mój pomysł na jutro").problem(among: settings.commandAliases))
        settings.saveAlias(CommandAlias(phrase: "Projekt roboczy", targetID: "draftT3"))
        XCTAssertEqual(LocalCommand.recognize(settings.expandedCommand("Projekt roboczy: Nie wysyłaj zmian.")),
                       .glide(.draftT3("Nie wysyłaj zmian.")))
        settings.saveAlias(CommandAlias(phrase: "Krótkie podsumowanie", targetID: CommandAlias.agent,
                                        instruction: "Opisz ekran w dwóch zdaniach"))
        XCTAssertEqual(settings.expandedCommand("Krotkie podsumowanie"), "Opisz ekran w dwóch zdaniach")
        XCTAssertNotNil(CommandAlias(phrase: "Ukryta akcja", targetID: CommandAlias.agent,
                                      instruction: "Rozpocznij nagrywanie").problem(among: []))
        XCTAssertTrue(events.isEmpty)
    }

    func testEffortLevelTheModelLacksIsRefusedLocally() {
        XCTAssertTrue(router.handle("ustaw effort na max", agentBusy: false))
        XCTAssertEqual(settings.selectedEffort, "low")
        XCTAssertEqual(lastFeedback?.isError, true)
        XCTAssertEqual(lastFeedback?.text,
                       "Model \(ModelChoice.displayName(for: "sonnet")) nie ma poziomu Max. Dostępne: Low, Medium, High.")
    }

    func testEffortForModelWithoutLevels() {
        settings.activateAI(model: "minimax/MiniMax-M3")
        XCTAssertTrue(settings.effortOptions.isEmpty)
        XCTAssertTrue(router.handle("ustaw effort na wysoki", agentBusy: false))
        XCTAssertEqual(lastFeedback?.isError, true)
        XCTAssertTrue(lastFeedback?.text.hasSuffix("nie ma ustawienia effort.") == true)
    }

    // MARK: T3 Code

    func testOpenT3() async {
        XCTAssertTrue(router.handle("otwórz T3 Code", agentBusy: false))
        XCTAssertTrue(router.isBusy)
        await finish()
        XCTAssertEqual(t3Drafts, [nil])
        XCTAssertEqual(lastFeedback?.text, "Otwarto T3 Code (Beta).")
        XCTAssertFalse(router.isBusy)
    }

    func testT3DraftIsPreparedNotSent() async {
        let environment = DraftOnlyT3Environment()
        router = makeRouter(openT3: { draft in try await T3VoiceAction.open(draft: draft, environment: environment) })
        XCTAssertTrue(router.handle("Wpisz w T3 Code: popraw testy routera, proszę", agentBusy: false))
        await finish()
        XCTAssertEqual(environment.pasted, ["popraw testy routera, proszę"])
        XCTAssertEqual(lastFeedback?.text, "Przygotowano szkic w polu promptu T3 Code (bez wysyłania).")
        XCTAssertEqual(lastFeedback?.isError, false)
    }

    func testT3RefusedWhileAgentWorks() {
        XCTAssertTrue(router.handle("otwórz T3 Code", agentBusy: true))
        XCTAssertTrue(router.handle("wpisz w T3 Code: coś", agentBusy: true))
        XCTAssertTrue(t3Drafts.isEmpty)
        XCTAssertEqual(feedbacks.map(\.isError), [true, true])
    }

    func testT3FailureStaysLocal() async {
        t3Result = .failure(T3VoiceActionError.launchFailed("brak"))
        XCTAssertTrue(router.handle("otwórz T3 Code", agentBusy: false))
        await finish()
        XCTAssertEqual(lastFeedback?.text, "Nie udało się otworzyć T3 Code (Beta): brak")
        XCTAssertEqual(lastFeedback?.isError, true)
        XCTAssertFalse(router.isBusy)
    }

    // MARK: Screen Studio start

    func testStartAsksThenHidesBarAndMarksRecordingBeforeStarting() async {
        ssResults[.start] = .success("Nagrywanie Screen Studio rozpoczęte (ekran pod kursorem).")
        XCTAssertTrue(router.handle("Rozpocznij nagrywanie", agentBusy: false))
        await waitForPrompt()
        XCTAssertEqual(prompts, [LocalCommandRouter.Messages.startConfirmation])
        XCTAssertTrue(prompts[0].contains("ekran pod kursorem"))
        XCTAssertTrue(prompts[0].contains("mikrofonem, kamerą i dźwiękiem"))
        XCTAssertEqual(events, ["confirm"], "nothing happens before the answer")
        answer(true)
        await finish()
        XCTAssertEqual(events, ["confirm", "hideBar", "recording(true)", "ss:start"])
        XCTAssertEqual(lastFeedback?.text, "Nagrywanie Screen Studio rozpoczęte (ekran pod kursorem).")
        XCTAssertFalse(router.isBusy)
    }

    func testStartKeepsBarVisibleWhenCaptureConsentEnabledAndManualHideStillRuns() async {
        let mode = GlideStudioMode(defaults: defaults)
        router = makeRouter(shouldHideBarOnRecordingStart: { !mode.showCommandBarInCapture })
        ssResults[.start] = .success("Nagrywanie Screen Studio rozpoczęte (ekran pod kursorem).")

        mode.showCommandBarInCapture = true
        XCTAssertTrue(router.handle("Rozpocznij nagrywanie", agentBusy: false))
        await waitForPrompt()
        answer(true)
        await finish()
        XCTAssertEqual(events, ["confirm", "recording(true)", "ss:start"])
        XCTAssertFalse(events.contains("hideBar"))

        XCTAssertTrue(router.handle("Ukryj pasek", agentBusy: false))
        XCTAssertEqual(events.last, "hideBar")
        XCTAssertEqual(lastFeedback?.text, "Pasek schowany.")

        events.removeAll()
        mode.showCommandBarInCapture = false
        XCTAssertTrue(router.handle("Rozpocznij nagrywanie", agentBusy: false))
        await waitForPrompt()
        answer(true)
        await finish()
        XCTAssertEqual(events, ["confirm", "hideBar", "recording(true)", "ss:start"])
    }

    func testStartDeclinedDoesNothing() async {
        XCTAssertTrue(router.handle("rozpocznij nagrywanie", agentBusy: false))
        await waitForPrompt()
        answer(false)
        await finish()
        XCTAssertEqual(events, ["confirm"])
        XCTAssertEqual(lastFeedback?.text, "Nie rozpoczynam nagrywania.")
        XCTAssertFalse(router.isBusy)
    }

    func testStartFailureRollsBackRecordingAndNeverRetries() async {
        ssResults[.start] = .failure(ScreenStudioError.noResponse(action: "rozpocznij nagrywanie", seconds: 45))
        XCTAssertTrue(router.handle("rozpocznij nagrywanie", agentBusy: false))
        await waitForPrompt()
        answer(true)
        await finish()
        XCTAssertEqual(events, ["confirm", "hideBar", "recording(true)", "ss:start", "recording(false)"])
        XCTAssertEqual(lastFeedback?.isError, true)
        XCTAssertEqual(lastFeedback?.text,
                       ScreenStudioError.noResponse(action: "rozpocznij nagrywanie", seconds: 45).errorDescription)
    }

    func testCancelWhileConfirmingStopsAndIgnoresLateYes() async {
        XCTAssertTrue(router.handle("rozpocznij nagrywanie", agentBusy: false))
        await waitForPrompt()
        router.cancel()
        XCTAssertFalse(router.isBusy)
        XCTAssertEqual(lastFeedback?.text, "Anulowane — nie rozpoczynam nagrywania.")
        answer(true) // a late "yes" must not start anything
        await finish()
        XCTAssertEqual(events, ["confirm"])
        XCTAssertEqual(feedbacks.count, 1)
    }

    func testCancelWhenIdleSaysNothing() {
        router.cancel()
        XCTAssertTrue(feedbacks.isEmpty)
    }

    func testStartRefusedWhileAgentWorksWithoutAsking() async {
        XCTAssertTrue(router.handle("rozpocznij nagrywanie", agentBusy: true))
        await finish()
        XCTAssertTrue(prompts.isEmpty, "no confirmation may pop up during an agent task")
        XCTAssertTrue(events.isEmpty)
        XCTAssertEqual(lastFeedback?.isError, true)
    }

    // MARK: Overlap

    func testBusyHoldsBackOtherCommandsAndFreeText() async {
        XCTAssertTrue(router.handle("rozpocznij nagrywanie", agentBusy: false))
        await waitForPrompt()
        XCTAssertTrue(router.isBusy)
        XCTAssertTrue(router.handle("dodaj marker", agentBusy: false))
        XCTAssertTrue(router.handle("tak", agentBusy: false), "free text must not slip to the agent mid-command")
        XCTAssertTrue(router.handle("zmień model na opus", agentBusy: false))
        XCTAssertEqual(settings.model, "sonnet")
        XCTAssertEqual(Array(feedbacks.map(\.text)),
                       Array(repeating: LocalCommandRouter.Messages.busyConfirming, count: 3))
        XCTAssertEqual(events, ["confirm"])
        answer(false)
        await finish()
        XCTAssertFalse(router.handle("otwórz Safari", agentBusy: false), "free text goes to the agent again")
    }

    func testRunningCommandIsNotCancelledHalfway() async {
        XCTAssertTrue(router.handle("dodaj marker", agentBusy: false))
        XCTAssertTrue(router.isBusy)
        router.cancel()
        XCTAssertEqual(lastFeedback?.text, LocalCommandRouter.Messages.cannotCancel)
        XCTAssertTrue(router.handle("status nagrywania", agentBusy: false))
        XCTAssertEqual(lastFeedback?.text, LocalCommandRouter.Messages.busy)
        await finish()
        XCTAssertEqual(events, ["ss:marker", "recording(true)"])
        XCTAssertEqual(lastFeedback?.text, "ok marker")
    }

    // MARK: Screen Studio during and after recording

    func testPauseMarkerResumeKeepRecordingAndFinishEndsIt() async {
        for phrase in ["wstrzymaj nagrywanie", "dodaj marker", "wznów nagrywanie", "zakończ nagrywanie"] {
            XCTAssertTrue(router.handle(phrase, agentBusy: false), phrase)
            await finish()
        }
        XCTAssertEqual(events, ["ss:pause", "recording(true)", "ss:marker", "recording(true)",
                                "ss:resume", "recording(true)", "ss:finish", "recording(false)"])
        XCTAssertFalse(events.contains("hideBar"))
    }

    func testFailedFinishKeepsRecordingFlag() async {
        ssResults[.finish] = .failure(ScreenStudioError.interrupted(action: "zakończ nagrywanie"))
        XCTAssertTrue(router.handle("zakończ nagrywanie", agentBusy: false))
        await finish()
        XCTAssertEqual(events, ["ss:finish"])
        XCTAssertEqual(lastFeedback?.isError, true)
        XCTAssertFalse(router.isBusy)
    }

    func testDuringAgentOnlyNonWindowRecordingCommandsRun() async {
        for phrase in ["wstrzymaj nagrywanie", "status nagrywania"] {
            XCTAssertTrue(router.handle(phrase, agentBusy: true), phrase)
            await finish()
        }
        XCTAssertTrue(router.handle("zakończ nagrywanie", agentBusy: true))
        XCTAssertTrue(router.handle("pokaż panel Screen Studio", agentBusy: true))
        XCTAssertEqual(events, ["ss:pause", "recording(true)", "ss:status"])
        XCTAssertEqual(feedbacks.suffix(2).map(\.isError), [true, true])
    }

    func testRecognizerKeepsDictationOut() {
        XCTAssertNil(LocalCommand.recognize("nie rozpoczynaj nagrywania"))
        XCTAssertNil(LocalCommand.recognize("napisz maila o tym, jak dodaj marker działa"))
        XCTAssertEqual(LocalCommand.recognize("pomoc głosowa"), .help)
        XCTAssertEqual(LocalCommand.recognize("status nagrywania"), .screenStudio(.status))
        XCTAssertEqual(LocalCommand.recognize("wpisz w T3 Code: zakończ nagrywanie"), .glide(.draftT3("zakończ nagrywanie")))
    }
}

/// T3 Code stand-in: confirms an empty prompt field and records what was pasted. It has no way to press
/// Enter or send, so a pasted draft can only stay a draft.
@MainActor
private final class DraftOnlyT3Environment: T3VoiceEnvironment {
    private(set) var pasted: [String] = []

    func openOrActivateT3() async throws -> (pid: pid_t, isFrontmost: Bool) { (pid: 4242, isFrontmost: true) }
    func waitUntilFrontmost(pid: pid_t, timeout: TimeInterval) async -> Bool { true }
    func inspectFocusedField(pid: pid_t) async -> T3FocusedFieldMetadata? {
        T3FocusedFieldMetadata(role: "AXTextArea", placeholder: "Ask anything", isEnabled: true,
                               isValueSettable: true, characterCount: 0)
    }
    func pasteIntoConfirmedEmptyPrompt(_ draft: String, pid: pid_t) async -> Bool {
        pasted.append(draft)
        return true
    }
    func copyToClipboard(_ text: String) -> Bool { false }
}
