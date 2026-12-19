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

    override func setUp() async throws {
        L10n.setSelection(.english)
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
}

@MainActor
private final class ActivationGateUI: AgentUI {
    private(set) var phases: [AgentPhase] = []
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
    func agentNeedsAISetup(for instruction: String) { setupPrompts.append(instruction) }
}
