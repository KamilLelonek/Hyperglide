import CoreGraphics
import XCTest
@testable import Glide
@testable import GlideCore

/// Another OpenCode sign-in between tasks, through the real agent loop, router and session, against the scripted
/// server `Fixtures/fake-opencode.py` with made-up sign-ins in a temporary folder.
@MainActor
final class OpenCodeAccountChangeTests: XCTestCase {
    private static let fakeCLI = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("GlideCoreTests/Fixtures/fake-opencode.py").path

    /// Always the same window, so a later screen in one conversation may go out as a change list.
    private final class Screen: Perceiving {
        var holds = false
        private(set) var looks = 0

        func observe(includeScreenshot: Bool) async -> ScreenObservation {
            looks += 1
            while holds { try? await Task.sleep(for: .milliseconds(2)) }
            let elements = (1...20).map {
                UIElementInfo(id: $0, role: "AXButton", label: "Button \($0)",
                              frame: CGRect(x: 20, y: CGFloat(30 * $0), width: 40, height: 20))
            }
            return ScreenObservation(appName: "TestApp", windowTitle: "Window", canvas: .unknown, elements: elements,
                                     screenshotJPEG: nil, accessibilityAvailable: true, screenRecordingAvailable: false)
        }
    }

    private final class Executor: ActionExecuting {
        weak var delegate: ActionExecutorDelegate?
        var isPaused = false
        func enqueue(_ action: Action) {}
        func drain() async {}
        func cancelAll() {}
        func takeFeedback() -> [String] { [] }
    }

    private final class UI: AgentUI {
        private(set) var errors: [String] = []
        func agentPhaseChanged(_ phase: AgentPhase) {}
        func agentActivity(_ text: String?) {}
        func agentSaid(_ text: String) {}
        func agentError(_ text: String) { errors.append(text) }
        func agentConfirm(_ question: String) async -> Bool { false }
        func agentMetrics(_ metrics: TurnMetrics) {}
        func agentTaskStarted(_ instruction: String) {}
    }

    private struct Sent: Decodable {
        let account: String
        let session: String
        let conversation: String
    }

    private var support: URL!
    private var router: ModelSessionRouter!
    private var screen: Screen!
    private var executor: Executor!
    private var ui: UI!
    private var controller: AgentController!

    private var signInFile: URL { support.appendingPathComponent("auth.json") }

    override func setUp() async throws {
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: Self.fakeCLI)
        let support = FileManager.default.temporaryDirectory.appendingPathComponent("glide-opencode-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        self.support = support
        let config = ModelPreset.opencode.makeConfig(model: "some/model", systemPrompt: "S")
        let cli = Self.fakeCLI
        let signInFile = self.signInFile
        router = ModelSessionRouter(
            wantsAPI: { true },
            makeClaude: { fatalError("Claude Code is not selected") },
            makeHTTP: { fatalError("no HTTP provider is selected") },
            wantsOpenCode: { true },
            makeOpenCode: {
                OpenCodeSession(configProvider: { config }, locate: { cli }, supportDirectory: support, signInFile: signInFile)
            })
        screen = Screen()
        executor = Executor()
        ui = UI()
        controller = AgentController(session: router, perception: screen, executor: executor, ui: ui, settings: {
            AgentSettings(model: "opencode/some/model", screenshotPolicy: .never, settleDelayMs: 0,
                          sparseElementThreshold: 5, instantCommands: false,
                          connection: ConnectionIdentity(provider: "opencode"))
        })
        try signIn("account-A")
    }

    override func tearDown() async throws {
        screen.holds = false
        controller.stop()
        router.shutdown()
        controller = nil
        router = nil
        try? FileManager.default.removeItem(at: support)
    }

    private func signIn(_ account: String) throws {
        try Data(account.utf8).write(to: signInFile, options: .atomic)
    }

    private func sent() throws -> [Sent] {
        guard let log = try? String(contentsOf: support.appendingPathComponent("requests.jsonl"), encoding: .utf8) else { return [] }
        return try log.split(separator: "\n").map { try JSONDecoder().decode(Sent.self, from: Data($0.utf8)) }
    }

    private func until(_ what: String, file: StaticString = #filePath, line: UInt = #line, _ condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(15)
        while !condition() {
            guard Date() < deadline else { return XCTFail("Timed out: \(what)", file: file, line: line) }
            try? await Task.sleep(for: .milliseconds(2))
        }
    }

    /// Runs one task to its end and returns the one request it made.
    private func runTask(_ instruction: String) async throws -> Sent {
        let before = try sent().count
        controller.submit(instruction, source: .typed)
        await until("the task to end") { !controller.phase.isBusy }
        XCTAssertEqual(ui.errors, [])
        let all = try sent()
        XCTAssertEqual(all.count, before + 1)
        return try XCTUnwrap(all.last)
    }

    func testAnotherSignInBetweenTasksCutsOffTheHistory() async throws {
        let first = try await runTask("SECRET-A")
        XCTAssertEqual(first.account, "account-A")
        try signIn("account-B")

        let second = try await runTask("hello B")
        XCTAssertEqual(second.account, "account-B")
        XCTAssertNotEqual(second.session, first.session)
        XCTAssertTrue(second.conversation.contains("hello B"))
        XCTAssertFalse(second.conversation.contains("SECRET-A"))
        XCTAssertTrue(second.conversation.contains("Button 7"), "a new conversation starts with the whole screen")

        let third = try await runTask("more B")
        XCTAssertEqual(third.session, second.session, "B's own conversation goes on")
        XCTAssertTrue(third.conversation.contains("hello B"))
        XCTAssertFalse(third.conversation.contains("SECRET-A"))
    }

    func testUnchangedSignInsKeepTheHistoryBetweenTasks() async throws {
        let first = try await runTask("first task")
        controller.prewarm()
        router.warmUp()
        let second = try await runTask("second task")
        XCTAssertEqual(second.session, first.session)
        XCTAssertTrue(second.conversation.contains("first task"))
    }

    /// Holding the push-to-talk key prewarms, also while a task runs: that must not drop the task's conversation,
    /// whatever happened to the sign-ins. So a change during a task only counts from the next task on.
    func testPrewarmingDuringATaskNeverDropsItsConversation() async throws {
        let first = try await runTask("first task")
        screen.holds = true
        let looks = screen.looks
        controller.submit("second task", source: .typed)
        await until("the second task's look") { screen.looks > looks }
        try signIn("account-B")
        XCTAssertTrue(router.accountMayHaveChanged)
        controller.prewarm()
        router.warmUp()
        XCTAssertTrue(controller.phase.isBusy)
        screen.holds = false
        await until("the second task to end") { !controller.phase.isBusy }
        XCTAssertEqual(ui.errors, [])
        let second = try XCTUnwrap(try sent().last)
        XCTAssertEqual(second.session, first.session)
        XCTAssertTrue(second.conversation.contains("second task"))

        let third = try await runTask("third task")
        XCTAssertEqual(third.account, "account-B")
        XCTAssertFalse(third.conversation.contains("first task") || third.conversation.contains("second task"))
    }
}
