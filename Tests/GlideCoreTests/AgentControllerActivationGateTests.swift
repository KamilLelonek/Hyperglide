import CoreGraphics
import XCTest
@testable import GlideCore

@MainActor
final class AgentControllerActivationGateTests: XCTestCase {

    private var session: MockSession!
    private var perception: MockPerception!
    private var executor: MockExecutor!
    private var ui: ActivationGateUI!
    private var settings = AgentSettings(screenshotPolicy: .auto, settleDelayMs: 0, sparseElementThreshold: 5,
                                         instantCommands: true, aiActivated: false)
    private var controller: AgentController!
    /// What `mayStartAI` answers once `gateOnReadiness()` set it, and how often it was asked.
    private var ready = true
    private var readinessChecks = 0

    override func setUp() async throws {
        L10n.setSelection(.english)
        ready = true
        readinessChecks = 0
        session = MockSession()
        perception = MockPerception()
        executor = MockExecutor()
        ui = ActivationGateUI()
        settings = AgentSettings(screenshotPolicy: .auto, settleDelayMs: 0, sparseElementThreshold: 5,
                                 instantCommands: true, aiActivated: false)
        controller = AgentController(session: session, perception: perception, executor: executor, ui: ui,
                                     settings: { [unowned self] in self.settings })
    }

    override func tearDown() async throws {
        controller = nil
        L10n.setSelection(.system)
    }

    func testPrewarmDoesNothingAndNeverLocatesCLIWhenAIInactive() async {
        var cliLookups = 0
        controller.locateCLI = { _ in
            cliLookups += 1
            return true
        }

        controller.prewarm()
        await settle()

        XCTAssertFalse(session.isRunning)
        XCTAssertEqual(session.starts, 0)
        XCTAssertEqual(cliLookups, 0)
        XCTAssertEqual(controller.phase, .idle)
    }

    func testInstantCommandsStillExecuteWhenAIInactive() async {
        controller.submit("scroll down", source: .typed)
        await waitUntil { self.executor.performed == [.scroll(nil, dx: 0, dy: 5)] && self.controller.phase == .idle }

        XCTAssertEqual(session.starts, 0)
        XCTAssertTrue(session.sent.isEmpty)
        XCTAssertTrue(perception.calls.isEmpty)
        XCTAssertTrue(ui.setupPrompts.isEmpty)
        XCTAssertEqual(ui.tasks, ["scroll down"])
    }

    func testNonInstantPromptBlocksBeforeSessionAndRequestsAISetup() async {
        var cliLookups = 0
        controller.locateCLI = { _ in
            cliLookups += 1
            return true
        }

        controller.submit("  summarize this document  ", source: .voice)
        await settle()

        XCTAssertEqual(ui.setupPrompts, ["summarize this document"])
        XCTAssertTrue(ui.tasks.isEmpty)
        XCTAssertEqual(controller.phase, .idle)
        XCTAssertFalse(session.isRunning)
        XCTAssertEqual(session.starts, 0)
        XCTAssertTrue(session.sent.isEmpty)
        XCTAssertTrue(perception.calls.isEmpty)
        XCTAssertEqual(cliLookups, 0)
    }

    func testFailedInstantCommandFallbackBlocksBeforeSessionAndResetsPhase() async {
        executor.failNext = "App not found"

        controller.submit("open MissingApp", source: .typed)
        await waitUntil { self.ui.setupPrompts == ["open MissingApp"] }
        await settle()

        XCTAssertEqual(controller.phase, .idle)
        XCTAssertEqual(session.starts, 0)
        XCTAssertTrue(session.sent.isEmpty)
        XCTAssertTrue(perception.calls.isEmpty)
        XCTAssertEqual(ui.activities.last ?? nil, nil)
    }

    func testActivatingAIAllowsPrewarmAndTaskSubmission() async {
        controller.submit("write a reply", source: .typed)
        XCTAssertEqual(ui.setupPrompts, ["write a reply"])
        XCTAssertEqual(session.starts, 0)

        settings.aiActivated = true
        controller.prewarm()
        XCTAssertTrue(session.isRunning)
        XCTAssertEqual(session.starts, 1)

        controller.submit("write a reply", source: .typed)
        await waitUntil { self.session.sent.count == 1 }
        XCTAssertEqual(ui.tasks, ["write a reply"])
        session.reply("done")
        await waitUntil { self.controller.phase == .idle }
    }

    func testAFailedInstantCommandIsRefusedBeforeItEnds() async {
        executor.failNext = "App not found"

        controller.submit("open MissingApp", source: .typed)
        await waitUntil { self.ui.setupPrompts == ["open MissingApp"] }

        XCTAssertEqual(ui.busyAtSetup, [true], "told while it was under way, so its end can't read as done")
        XCTAssertEqual(controller.phase, .idle)
    }

    // MARK: A model that may not start yet

    private func gateOnReadiness() {
        settings.aiActivated = true
        controller.mayStartAI = { [unowned self] _ in
            readinessChecks += 1
            return ready
        }
    }

    func testAModelThatIsNotReadyGetsNothingAndTheWordsComeBack() async {
        gateOnReadiness()
        ready = false
        var cliLookups = 0
        controller.locateCLI = { _ in
            cliLookups += 1
            return true
        }

        controller.prewarm()
        controller.submit("  summarize this document  ", source: .voice)
        await settle()

        XCTAssertEqual(ui.setupPrompts, ["summarize this document"])
        XCTAssertEqual(ui.busyAtSetup, [false])
        XCTAssertTrue(ui.tasks.isEmpty, "nothing is announced as started")
        XCTAssertEqual(controller.phase, .idle)
        XCTAssertEqual(session.starts, 0, "not even a prewarm")
        XCTAssertTrue(session.sent.isEmpty)
        XCTAssertTrue(perception.calls.isEmpty)
        XCTAssertEqual(cliLookups, 0)

        ready = true
        controller.submit("summarize this document", source: .typed)
        await waitUntil { self.session.sent.count == 1 }
        XCTAssertEqual(ui.tasks, ["summarize this document"], "sent once the user sends it again")
        session.reply("done")
        await waitUntil { self.controller.phase == .idle }
    }

    func testInstantCommandsDontWaitForTheModel() async {
        gateOnReadiness()
        ready = false

        controller.submit("scroll down", source: .typed)
        await waitUntil { self.executor.performed == [.scroll(nil, dx: 0, dy: 5)] && self.controller.phase == .idle }

        XCTAssertEqual(readinessChecks, 0, "local work never asks")
        XCTAssertTrue(ui.setupPrompts.isEmpty)
        XCTAssertEqual(session.starts, 0)
        XCTAssertTrue(session.sent.isEmpty)
    }

    func testReadinessIsAskedAgainAfterTheLook() async {
        gateOnReadiness()
        settings.connection = ConnectionIdentity(provider: "claude")
        perception.holdNext = true
        controller.submit("write a reply", source: .typed)
        await waitUntil { self.perception.isHolding }
        XCTAssertEqual(controller.connectionInUse, settings.connection)

        ready = false
        perception.release()
        await waitUntil { !self.controller.phase.isBusy }

        XCTAssertTrue(session.sent.isEmpty)
        XCTAssertEqual(ui.setupPrompts, ["write a reply"])
        XCTAssertEqual(ui.busyAtSetup, [true])
        XCTAssertTrue(ui.errors.isEmpty)
        XCTAssertEqual(controller.phase, .idle)
        XCTAssertNil(controller.connectionInUse, "the connection may change again")
        await settle()
        XCTAssertTrue(session.sent.isEmpty, "nothing goes out later either")

        ready = true
        controller.submit("write a reply", source: .typed)
        await waitUntil { self.session.sent.count == 1 }
        XCTAssertEqual(session.starts, 1, "nothing had been said in that conversation")
        session.reply("done")
        await waitUntil { self.controller.phase == .idle }
    }

    func testReadinessIsAskedAgainAfterTheSearchForTheCLI() async {
        gateOnReadiness()
        let gate = AsyncGate()
        session.startError = ClaudeSessionError.cliNotFound
        controller.locateCLI = { [unowned self] _ in
            await gate.wait()
            session.startError = nil
            return true
        }
        controller.submit("my words", source: .typed)
        XCTAssertEqual(controller.phase, .starting)

        ready = false
        gate.open()
        await waitUntil { !self.controller.phase.isBusy }

        XCTAssertEqual(ui.setupPrompts, ["my words"])
        XCTAssertFalse(session.isRunning, "nothing is launched for it")
        XCTAssertTrue(session.sent.isEmpty)
        XCTAssertTrue(perception.calls.isEmpty)
    }

    func testResumingAfterATakeoverAsksAgain() async {
        gateOnReadiness()
        perception.holdNext = true
        controller.submit("my words", source: .typed)
        await waitUntil { self.perception.isHolding }
        controller.userTookOver()
        XCTAssertEqual(controller.phase, .paused)
        perception.release() // The look from before the takeover counts for nothing.
        await settle()
        XCTAssertTrue(ui.setupPrompts.isEmpty, "a pause decides nothing")

        ready = false
        controller.userResumed()
        await waitUntil { !self.controller.phase.isBusy }

        XCTAssertEqual(ui.setupPrompts, ["my words"])
        XCTAssertTrue(session.sent.isEmpty)
        XCTAssertEqual(controller.phase, .idle)
    }

    func testARunningTaskIsNotAskedAgain() async {
        gateOnReadiness()
        controller.submit("first", source: .typed)
        await waitUntil { self.session.sent.count == 1 }
        let checks = readinessChecks

        ready = false
        controller.submit("and then this", source: .typed)
        session.push(.result(.interrupted))
        await waitUntil { self.session.sent.count == 2 }

        XCTAssertEqual(readinessChecks, checks, "it goes on with the connection it keeps")
        XCTAssertTrue(ui.setupPrompts.isEmpty)
        session.reply("done")
        await waitUntil { self.controller.phase == .idle }
    }

    func testANewConversationLaunchesNothingWithoutAModelThatMayStart() {
        controller.newConversation() // AI not activated.
        XCTAssertFalse(session.isRunning)
        XCTAssertEqual(session.restarts, 0)

        gateOnReadiness()
        ready = false
        controller.newConversation()
        XCTAssertFalse(session.isRunning)
        XCTAssertEqual(session.restarts, 0)

        ready = true
        controller.newConversation()
        XCTAssertTrue(session.isRunning)
        XCTAssertEqual(session.restarts, 1)
    }

    func testSettingsChangedLaunchesNothingWhileTheModelMayNotStart() async {
        gateOnReadiness()
        controller.prewarm()
        XCTAssertEqual(session.starts, 1)

        ready = false
        settings.model = "opus" // Picked a moment ago; its account is still being checked.
        controller.settingsChanged()
        XCTAssertEqual(session.restarts, 0)

        ready = true
        controller.submit("write a reply", source: .typed)
        await waitUntil { self.session.sent.count == 1 }
        XCTAssertEqual(session.restarts, 1, "the task runs the model picked")
        session.reply("done")
        await waitUntil { self.controller.phase == .idle }
    }

    func testALateReplyRunsNothingAfterARefusal() async {
        gateOnReadiness()
        controller.submit("first", source: .typed)
        await waitUntil { self.session.sent.count == 1 }
        controller.stop()

        ready = false
        controller.submit("second", source: .typed)
        XCTAssertEqual(ui.setupPrompts, ["second"])
        session.reply("click #1\ndone") // The stopped turn's reply, late.
        await settle()
        XCTAssertTrue(executor.enqueued.isEmpty)
        XCTAssertEqual(session.sent.count, 1)

        ready = true
        controller.submit("third", source: .typed)
        await waitUntil { self.session.sent.count == 2 }
        session.reply("done")
        await waitUntil { self.controller.phase == .idle }
        XCTAssertTrue(executor.enqueued.isEmpty)
    }
}

@MainActor
private final class ActivationGateUI: AgentUI {
    private(set) var phases: [AgentPhase] = []
    /// For every `agentNeedsAISetup`: whether the last phase reported was still a busy one.
    private(set) var busyAtSetup: [Bool] = []
    private(set) var activities: [String?] = []
    private(set) var said: [String] = []
    private(set) var errors: [String] = []
    private(set) var tasks: [String] = []
    private(set) var setupPrompts: [String] = []

    func agentPhaseChanged(_ phase: AgentPhase) { phases.append(phase) }
    func agentActivity(_ text: String?) { activities.append(text) }
    func agentSaid(_ text: String) { said.append(text) }
    func agentError(_ text: String) { errors.append(text) }
    func agentConfirm(_ question: String) async -> Bool { false }
    func agentMetrics(_ metrics: TurnMetrics) {}
    func agentTaskStarted(_ instruction: String) { tasks.append(instruction) }
    func agentNeedsAISetup(for instruction: String) {
        setupPrompts.append(instruction)
        busyAtSetup.append(phases.last?.isBusy ?? false)
    }
}
