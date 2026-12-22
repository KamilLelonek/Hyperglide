import XCTest
@testable import GlideCore

/// Single-model safety in the agent loop: instant commands with recipient checks, `confirm` / `RiskGate` approval flow,
/// `EffectKind.unknown` refusal, clean `stop()`, and launch-setting comparisons without any work-mode state.
/// Time passes only through signals and the mocks' own queues, never through fixed pauses.
@MainActor
final class AgentSafetyTests: XCTestCase {

    private var session: MockSession!
    private var perception: MockPerception!
    private var executor: MockExecutor!
    private var ui: SafetyTestUI!
    private var settings = AgentSettings(screenshotPolicy: .auto, settleDelayMs: 0, sparseElementThreshold: 5,
                                         instantCommands: false)
    private var controller: AgentController!

    override func setUp() async throws {
        L10n.setSelection(.english)
        session = MockSession()
        perception = MockPerception()
        executor = MockExecutor()
        ui = SafetyTestUI()
        settings = AgentSettings(screenshotPolicy: .auto, settleDelayMs: 0, sparseElementThreshold: 5, instantCommands: false)
        controller = AgentController(session: session, perception: perception, executor: executor, ui: ui,
                                     settings: { [unowned self] in self.settings })
        controller.settleRechecks = [.milliseconds(5)]
        controller.settleQuiet = .milliseconds(5)
        controller.settleCap = .milliseconds(20)
        controller.settleCapAfterOpen = .milliseconds(20)
    }

    override func tearDown() async throws {
        controller = nil
        L10n.setSelection(.system)
    }

    private func click(_ id: Int) -> Action { .click(.element(id), button: .left, count: 1, modifiers: []) }

    private func start(_ text: String = "help me", sent count: Int = 1) async {
        controller.submit(text, source: .typed)
        await waitUntil("message \(count)") { session.sent.count == count }
    }

    /// Lets main-actor work queued so far run, without waiting for any clock: what didn't happen by then won't.
    private func runQueuedWork() async {
        for _ in 0..<50 { await Task.yield() }
    }

    func testInstantPasteLosingItsRecipientStopsWithoutModelFallback() async {
        settings.instantCommands = true
        controller.frontmostBundleID = { "com.apple.Safari" }
        executor.failNext = ConsentGuard.stopMessage(for: .changed)
        controller.submit("Wklej", source: .voice)
        await waitUntil { controller.phase == .idle && !executor.instantActions.isEmpty }
        XCTAssertEqual(executor.instantActions, [.key([KeyCombo(modifiers: [.command], key: "v")])])
        XCTAssertTrue(executor.performed.isEmpty)
        XCTAssertTrue(session.sent.isEmpty)
        XCTAssertTrue(executor.takeFeedback().isEmpty)
    }

    func testInstantCommandRunsDirectlyWithoutModelLaunch() async {
        settings.instantCommands = true
        controller.submit("open Safari", source: .voice)
        await waitUntil { controller.phase == .idle && executor.performed == [.open("Safari")] }
        XCTAssertTrue(session.sent.isEmpty, "simple instant command needs no model call")
        XCTAssertEqual(session.starts + session.restarts, 0)
        XCTAssertEqual(ui.tasks, ["open Safari"])
    }

    func testDeclinedConfirmationStopsTaskAndRunsNothingAfterIt() async {
        ui.confirmAnswer = false
        await start("send it")
        session.reply("confirm \"Send the email?\"\nclick #3\nsay \"Sent.\"\ndone")
        await waitUntil("asked") { ui.questions.count == 1 }
        await waitUntil { controller.phase == .idle }
        XCTAssertFalse(executor.performed.contains(click(3)))
        XCTAssertEqual(ui.said, [L10n.tr("agent.confirm.stopped")])
        await runQueuedWork()
        XCTAssertEqual(session.sent.count, 1)
    }

    func testApprovedConfirmationAllowsActionToRun() async {
        ui.confirmAnswer = true
        await start("send it")
        session.reply("confirm \"Send the email?\"\nclick #3\ndone")
        await waitUntil("asked") { ui.questions.count == 1 }
        await waitUntil { controller.phase == .idle && executor.performed.contains(click(3)) }
        XCTAssertEqual(session.sent.count, 1)
    }

    func testStopCancelsPendingConfirmationAndDropsLateReply() async {
        let gate = AsyncGate()
        ui.confirmGate = gate
        ui.confirmAnswer = true
        await start()
        session.push(.messageStart, .textDelta("confirm \"Send?\"\nclick #3\n"))
        await waitUntil { !executor.enqueued.isEmpty }
        let drain = Task { await self.executor.drain() }
        await waitUntil { controller.phase == .confirming && ui.questions == ["Send?"] }
        controller.stop()
        XCTAssertEqual(controller.phase, .idle)
        XCTAssertEqual(session.interrupts, 1)
        gate.open()
        await drain.value
        session.reply("click #4\ndone")
        await runQueuedWork()
        XCTAssertFalse(executor.performed.contains(click(3)))
        XCTAssertFalse(executor.enqueued.contains(click(4)), "the stopped turn's reply is ignored")
        XCTAssertEqual(session.sent.count, 1)
    }

    func testFormatReminderQuotesProblemsForSingleModelPrompt() async {
        await start()
        session.reply("click nowhere\n")
        await waitUntil("format reminder") { session.sent.count == 2 }
        guard session.sentTexts.count >= 2 else { return XCTFail("Missing reminder") }
        let reminder = session.sentTexts[1]
        XCTAssertTrue(reminder.contains("click nowhere"), reminder)
        XCTAssertTrue(reminder.contains("`click #3`"), reminder)
    }

    func testSameLaunchSettingsComparesModelEffortInstructionsPathAndConnection() {
        let base = AgentSettings(model: "haiku", effort: "low", customInstructions: "Be brief", claudePath: "/bin/claude")
        XCTAssertTrue(AgentController.sameLaunchSettings(base, base))

        var differentModel = base
        differentModel.model = "sonnet"
        XCTAssertFalse(AgentController.sameLaunchSettings(base, differentModel))

        var differentInstructions = base
        differentInstructions.customInstructions = "Answer in Polish"
        XCTAssertFalse(AgentController.sameLaunchSettings(base, differentInstructions))

        var differentNonLaunch = base
        differentNonLaunch.maxStepsPerTask = 12
        differentNonLaunch.screenshotPolicy = .never
        XCTAssertTrue(AgentController.sameLaunchSettings(base, differentNonLaunch))
    }

    func testUnknownEffectIsBlockedBySingleDecision() {
        XCTAssertEqual(EffectKind.unknown.decision, .block)
        XCTAssertTrue(EffectKind.unknown.decision.isBlocked)
        XCTAssertEqual(EffectKind.effect.decision, .allowAfterChecks)
        XCTAssertFalse(EffectKind.effect.decision.isBlocked)
        XCTAssertEqual(EffectKind.control.decision, .allow)
        XCTAssertEqual(EffectKind.guidance.decision, .allow)
    }

    func testAgainRepeatsInstantScrollAndStopsCleanly() async {
        settings.instantCommands = true
        controller.submit("scroll down", source: .voice)
        await waitUntil("scrolled") { controller.phase == .idle && executor.performed.count == 1 }
        controller.submit("again", source: .voice)
        await waitUntil("scrolled again") { controller.phase == .idle && executor.performed.count == 2 }
        XCTAssertEqual(executor.performed, [.scroll(nil, dx: 0, dy: 5), .scroll(nil, dx: 0, dy: 5)])
    }
}

/// Minimal `AgentUI` stand-in for single-model safety tests.
@MainActor
private final class SafetyTestUI: AgentUI {
    private(set) var said: [String] = []
    private(set) var tasks: [String] = []
    private(set) var questions: [String] = []
    var confirmAnswer = true
    var confirmGate: AsyncGate?

    func agentPhaseChanged(_ phase: AgentPhase) {}
    func agentActivity(_ text: String?) {}
    func agentSaid(_ text: String) { said.append(text) }
    func agentError(_ text: String) {}
    func agentConfirm(_ question: String) async -> Bool {
        questions.append(question)
        await confirmGate?.wait()
        return confirmAnswer
    }
    func agentMetrics(_ metrics: TurnMetrics) {}
    func agentTaskStarted(_ instruction: String) { tasks.append(instruction) }
}
