import XCTest
@testable import GlideCore

/// Ticket 11 regressions through `AgentController`: model confirm waiver rejection with form context,
/// instant command `openedApp` tracking, and non-retrying consent stops (no fallback to model, no leak).
@MainActor
final class AgentControllerConsentTests: XCTestCase {
    private var session: MockSession!
    private var perception: MockPerception!
    private var executor: MockExecutor!
    private var ui: MockUI!
    private var settings = AgentSettings(screenshotPolicy: .never, settleDelayMs: 0, sparseElementThreshold: 5,
                                         instantCommands: true)
    private var controller: AgentController!

    override func setUp() async throws {
        L10n.setSelection(.english)
        session = MockSession()
        perception = MockPerception()
        executor = MockExecutor()
        ui = MockUI()
        settings = AgentSettings(screenshotPolicy: .never, settleDelayMs: 0, sparseElementThreshold: 5,
                                 instantCommands: true)
        controller = AgentController(session: session, perception: perception, executor: executor, ui: ui,
                                     settings: { [unowned self] in self.settings })
    }

    override func tearDown() async throws {
        controller = nil
        L10n.setSelection(.system)
    }

    private final class RichFormPerception: Perceiving {
        func observe(includeScreenshot: Bool) async -> ScreenObservation {
            ScreenObservation(
                appName: "Mail",
                bundleID: "com.apple.mail",
                pid: 4242,
                windowTitle: "New Message",
                canvas: Canvas(displayFrame: CGRect(x: 0, y: 0, width: 1280, height: 800),
                               size: CGSize(width: 1280, height: 800)),
                elements: [
                    UIElementInfo(id: 1, role: "AXTextField", label: "To", value: "mallory@example.com",
                                  frame: CGRect(x: 20, y: 20, width: 300, height: 24)),
                    UIElementInfo(id: 2, role: "AXTextArea", label: "Body", value: "Transfer now",
                                  frame: CGRect(x: 20, y: 60, width: 300, height: 120)),
                    UIElementInfo(id: 9, role: "AXButton", label: "Send",
                                  frame: CGRect(x: 260, y: 200, width: 60, height: 28)),
                ]
            )
        }
    }

    func testModelConfirmDoesNotWaiveGateWhenFormHasRecipientAndBody() async {
        controller = AgentController(session: session, perception: RichFormPerception(), executor: executor, ui: ui,
                                     settings: { [unowned self] in self.settings })
        ui.confirmAnswer = false
        controller.submit("send email", source: .typed)
        await waitUntil { self.session.sent.count == 1 }
        session.reply("confirm \"Send email to Alice?\"\nclick #9\n")
        await waitUntil { self.controller.phase == .idle }
        XCTAssertTrue(executor.enqueued.contains(.confirm("Click “Send” in Mail?")),
                      "model confirm must not waive RiskGate when recipient/body are present")
        XCTAssertFalse(executor.performed.contains(.click(.element(9), button: .left, count: 1, modifiers: [])))
    }

    func testConsentStopEndsTaskWithoutContinuationOrRetry() async {
        controller.submit("send email", source: .typed)
        await waitUntil { self.session.sent.count == 1 }
        let safeStop = ConsentGuard.stopMessage(for: .changed)
        controller.executorDidFail(.click(.element(9), button: .left, count: 1, modifiers: []), error: safeStop)
        XCTAssertEqual(controller.phase, .idle)
        XCTAssertEqual(ui.said.last, safeStop)
        XCTAssertEqual(session.sent.count, 1, "must not send a continuation/retry after consent stop")
        XCTAssertGreaterThanOrEqual(executor.cancelCount, 1)
    }

    /// New words during an instant command start a task of their own, without the old one's focus notes.
    func testARequestThatReplacesAnInstantCommandStartsClean() {
        controller.submit("open Safari", source: .voice)
        XCTAssertEqual(executor.enqueued, [.open("Safari")])
        XCTAssertEqual(executor.taskEndedCount, 0)
        controller.submit("write an email to Sam", source: .voice)
        XCTAssertEqual(executor.taskEndedCount, 1)
    }

    func testPasswordRefusalEndsTaskAndHandsOverToTheUser() async {
        controller.submit("log in", source: .typed)
        await waitUntil { self.session.sent.count == 1 }
        let safeStop = ConsentGuard.stopMessage(for: .password)
        controller.executorDidFail(.type("synthetic"), error: safeStop)
        XCTAssertEqual(controller.phase, .idle)
        XCTAssertEqual(ui.said.last, safeStop)
        XCTAssertEqual(session.sent.count, 1, "the model gets no second try at the password")
    }

    func testConsentStopMessageRecognizedInPolish() async {
        L10n.setSelection(.polish)
        controller.submit("wyślij maila", source: .typed)
        await waitUntil { self.session.sent.count == 1 }
        let safeStop = ConsentGuard.stopMessage(for: .unverifiable)
        controller.executorDidFail(.click(.element(9), button: .left, count: 1, modifiers: []), error: safeStop)
        XCTAssertEqual(controller.phase, .idle)
        XCTAssertEqual(ui.said.last, safeStop)
        XCTAssertEqual(session.sent.count, 1)
    }
}
