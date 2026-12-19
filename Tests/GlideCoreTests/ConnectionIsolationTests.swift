import XCTest
@testable import GlideCore

final class KeyBindingTests: XCTestCase {
    private func binding(_ url: String, _ provider: String = "custom") -> KeyBinding? {
        URL(string: url).flatMap { KeyBinding(provider: provider, url: $0) }
    }

    func testSpellingsOfOneServerAreEqual() {
        let plain = binding("https://api.example.com/anthropic")
        XCTAssertNotNil(plain)
        XCTAssertEqual(binding("HTTPS://API.Example.com.:443/v1?x=1"), plain)
        XCTAssertEqual(plain?.address, "https://api.example.com")
        XCTAssertEqual(binding("http://192.168.1.4:8000/v1")?.address, "http://192.168.1.4:8000")
    }

    func testAnotherServerSchemePortOrProviderIsNotEqual() {
        let plain = binding("https://api.example.com")
        XCTAssertNotEqual(binding("http://api.example.com"), plain)
        XCTAssertNotEqual(binding("https://api.example.com:8443"), plain)
        XCTAssertNotEqual(binding("https://api.example.com.evil.test"), plain)
        XCTAssertNotEqual(binding("https://api.example.com", "openai"), plain)
        XCTAssertNil(binding("ftp://api.example.com"))
        XCTAssertNil(binding("file:///tmp/x"))
    }

    func testStorageRoundTripHoldsNoCredentials() throws {
        let saved = try XCTUnwrap(binding("https://user:hunter2@gw.example.com/v1?key=secret"))
        let data = try XCTUnwrap(saved.encoded)
        XCTAssertEqual(KeyBinding(encoded: data), saved)
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertFalse(text.contains("hunter2") || text.contains("secret"), text)
        XCTAssertNil(KeyBinding(encoded: Data("not json".utf8)))
    }
}

final class ConnectionIdentityTests: XCTestCase {
    func testOnlyAnUnchangedConnectionContinues() {
        let a = ConnectionIdentity(provider: "custom", destination: URL(string: "https://a.example/v1"), credentialRevision: 1)
        var other = a
        XCTAssertTrue(ConnectionIdentity.continues(a, other))
        other.credentialRevision = 2
        XCTAssertFalse(ConnectionIdentity.continues(a, other))
        XCTAssertFalse(ConnectionIdentity.continues(a, ConnectionIdentity(provider: "custom", destination: URL(string: "https://b.example/v1"),
                                                                          credentialRevision: 1)))
        XCTAssertFalse(ConnectionIdentity.continues(a, nil), "unknown: start over")
        XCTAssertTrue(ConnectionIdentity.continues(nil, nil))
    }

    func testTheFirstAccountReadIsTheOneTheConversationStartedWith() {
        func codex(_ revision: UInt64) -> ConnectionIdentity { ConnectionIdentity(provider: "codex", accountRevision: revision) }
        XCTAssertTrue(ConnectionIdentity.continues(codex(0), codex(1)))
        XCTAssertFalse(ConnectionIdentity.continues(codex(0), codex(2)))
        XCTAssertFalse(ConnectionIdentity.continues(codex(1), codex(2)))
        XCTAssertFalse(ConnectionIdentity.continues(codex(1), codex(0)))
    }

    func testTheDestinationCarriesNoCredentials() {
        let identity = ConnectionIdentity(provider: "custom", destination: URL(string: "https://u:hunter2@gw.example/v1?key=secret"))
        XCTAssertFalse("\(identity)".contains("hunter2") || "\(identity)".contains("secret"), "\(identity)")
    }
}

/// Two servers behind one preset and one model name: nothing said or seen on A may reach B.
@MainActor
final class ConnectionIsolationTests: XCTestCase {
    private static let keyA = "sk-test-KEY-AAAAAAAAAAAA"
    private static let keyB = "sk-test-KEY-BBBBBBBBBBBB"
    private let image = Data([0xFF, 0xD8, 0xFF, 0x01])

    private var server: StubServer!
    private var urlSession: URLSession!
    private var session: HTTPModelSession!
    private var config: HTTPModelConfig!
    private var configError: Error?
    private var connection = ConnectionIdentity(provider: "custom")
    private var results: [TurnResult] = []

    override func setUp() async throws {
        L10n.setSelection(.english)
        server = StubServer()
        urlSession = server.makeURLSession()
        configError = nil
        results = []
        use("a.example", key: Self.keyA, revision: 1)
        session = HTTPModelSession(configProvider: { [unowned self] in
            if let configError { throw configError }
            return config
        }, urlSession: urlSession, effortStore: .inMemoryOnly)
        session.retryPolicy = .none
        session.eventHandler = { [unowned self] in if case let .result(result) = $0 { results.append(result) } }
    }

    override func tearDown() async throws {
        session.shutdown()
        server.unregister()
        L10n.setSelection(.system)
    }

    private func use(_ host: String, key: String, revision: UInt64) {
        let url = URL(string: "https://\(host)/anthropic")!
        config = ModelPreset.custom.makeConfig(model: "same-model", apiKey: key, systemPrompt: "S", baseURL: url)
        connection = ConnectionIdentity(provider: "custom", destination: url, credentialRevision: revision)
    }

    private func turn(_ text: String, image: Data? = nil) async throws {
        let count = results.count
        try session.send(text: text, imageJPEG: image, priority: nil)
        await waitUntil("result") { self.results.count > count }
    }

    private func requests(to host: String) -> [RecordedRequest] { server.chatRequests.filter { $0.url.host == host } }

    // MARK: The session alone

    func testAnotherServerGetsNoTextAndNoImageOfTheFirst() async throws {
        try await turn("SECRET-A", image: image)
        use("b.example", key: Self.keyB, revision: 2)
        try await turn("hello B")
        try await turn("more B")

        XCTAssertEqual(requests(to: "a.example").count, 1, "no way back to the old address")
        let sentToB = requests(to: "b.example")
        XCTAssertEqual(sentToB.count, 2)
        for request in sentToB {
            XCTAssertFalse(request.bodyText.contains("SECRET-A"))
            XCTAssertFalse(request.bodyText.contains(image.base64EncodedString()))
            XCTAssertFalse(request.headers.values.contains { $0.contains(Self.keyA) })
        }
        XCTAssertTrue(sentToB.last?.bodyText.contains("hello B") ?? false, "B's own conversation goes on")
    }

    func testAReplacedKeyStartsWithoutTheHistory() async throws {
        try await turn("SECRET-A")
        use("a.example", key: Self.keyB, revision: 2)
        try await turn("next")
        XCTAssertEqual(server.chatRequests.count, 2)
        XCTAssertFalse(server.chatRequests[1].bodyText.contains("SECRET-A"))
    }

    func testAnUnchangedConnectionKeepsTheHistory() async throws {
        try await turn("first")
        try await turn("second")
        XCTAssertTrue(server.chatRequests[1].bodyText.contains("first"))
    }

    func testAKeyThatCantBeUsedStopsTheTurnBeforeItIsSent() async throws {
        struct Refused: LocalizedError { var errorDescription: String? { "key belongs elsewhere" } }
        try session.start()
        configError = Refused()
        try await turn("SECRET-A")
        XCTAssertTrue(results[0].isError)
        XCTAssertEqual(results[0].text, "key belongs elsewhere")
        XCTAssertTrue(server.chatRequests.isEmpty)
        XCTAssertThrowsError(try session.restart(config: nil))
    }

    func testAModelListOnAnotherServerIsAskedWithoutTheKey() async throws {
        server.setGET("/models", .json(status: 200, #"{"data":[{"id":"m"}]}"#))
        _ = try await HTTPModelSession.listModels(config, modelsURL: URL(string: "https://lists.example/models"), urlSession: urlSession)
        _ = try await HTTPModelSession.listModels(config, modelsURL: URL(string: "https://a.example/models"), urlSession: urlSession)
        func carriesKey(_ host: String) -> Bool? {
            server.requests.first { $0.url.host == host && $0.method == "GET" }?.headers.values.contains { $0.contains(Self.keyA) }
        }
        XCTAssertEqual(carriesKey("lists.example"), false)
        XCTAssertEqual(carriesKey("a.example"), true)
    }

    // MARK: Through the agent

    private func makeController() -> (AgentController, MockUI) {
        let ui = MockUI()
        let controller = AgentController(session: session, perception: MockPerception(), executor: MockExecutor(), ui: ui, settings: { [unowned self] in
            AgentSettings(model: "custom/same-model", screenshotPolicy: .always, settleDelayMs: 0, sparseElementThreshold: 5,
                          instantCommands: false, connection: connection)
        })
        return (controller, ui)
    }

    private func run(_ text: String, on controller: AgentController) async {
        let count = server.chatRequests.count
        controller.submit(text, source: .typed)
        await waitUntil("task finished") { self.server.chatRequests.count > count && !controller.phase.isBusy }
    }

    /// `settingsChanged()` is debounced by 600 ms and never called here.
    func testTheFirstTaskAfterAChangeOfServerStartsCleanRightAway() async {
        for prewarms in [true, false] {
            session.shutdown()
            use("a.example", key: Self.keyA, revision: 1)
            let (controller, ui) = makeController()
            if prewarms { controller.prewarm() }
            await run("SECRET-A", on: controller)
            use("b.example", key: Self.keyB, revision: 2)
            let before = server.chatRequests.count
            await run("hello B", on: controller)
            let sent = server.chatRequests.dropFirst(before)
            XCTAssertEqual(sent.map(\.url.host), ["b.example"])
            XCTAssertFalse(sent.contains { $0.bodyText.contains("SECRET-A") })
            XCTAssertEqual(sent.last?.messages.count, 1, "a new conversation")
            XCTAssertTrue(ui.errors.isEmpty, "\(ui.errors)")
            controller.stop()
        }
    }

    func testARetryAfterAFailureDoesntBringTheOldServerBack() async {
        let (controller, _) = makeController()
        await run("SECRET-A", on: controller)
        use("b.example", key: Self.keyB, revision: 2)
        server.enqueueChat(.json(status: 500, #"{"error":{"message":"down"}}"#))
        await run("hello B", on: controller)
        guard case .error = controller.phase else { return XCTFail("\(controller.phase)") }
        await run("hello B", on: controller)
        XCTAssertEqual(requests(to: "a.example").count, 1)
        XCTAssertEqual(requests(to: "b.example").count, 2)
        XCTAssertFalse(requests(to: "b.example").contains { $0.bodyText.contains("SECRET-A") })
    }

    func testASteadyConnectionKeepsTheConversationBetweenTasks() async {
        let (controller, _) = makeController()
        await run("first task", on: controller)
        await run("second task", on: controller)
        XCTAssertTrue(server.chatRequests.last?.bodyText.contains("first task") ?? false)
    }

    func testTheConnectionIsInUseOnlyWhileATaskRuns() async {
        let gate = StubGate()
        server.enqueueChat(.sse(SSE.start() + SSE.textBlockStart(), then: gate, SSE.text("done") + SSE.blockStop() + SSE.end()))
        let (controller, _) = makeController()
        XCTAssertNil(controller.connectionInUse)
        controller.submit("go", source: .typed)
        await waitUntil("request") { self.server.chatRequests.count == 1 }
        XCTAssertEqual(controller.connectionInUse, connection)
        gate.open()
        await waitUntil("idle") { controller.phase == .idle }
        XCTAssertNil(controller.connectionInUse)
    }
}

// MARK: - Codex accounts

/// A new fake server per request, all signed in with the account set at the time.
private final class CodexAccountLauncher: CodexLauncher, @unchecked Sendable {
    private let lock = NSLock()
    private var email: String
    private var launched: [(email: String, server: FakeCodexServer)] = []

    init(_ email: String) { self.email = email }

    func signIn(_ email: String) { lock.withLock { self.email = email } }

    func launch() throws -> CodexChannel {
        lock.withLock {
            let server = FakeCodexServer(turnScript: FakeCodexServer.replying("done\n"))
            server.results["account/read"] = ["account": ["type": "chatgpt", "email": email, "planType": "plus"]]
            launched.append((email, server))
            return server
        }
    }

    /// The text of every turn sent under `email`.
    func turns(_ email: String) -> [String] {
        lock.withLock { launched }.filter { $0.email == email }.compactMap {
            ($0.server.params(of: "turn/start")?["input"] as? [[String: Any]])?.first?["text"] as? String
        }
    }
}

@MainActor
final class CodexConversationAccountTests: XCTestCase {
    private let first = "first@example.com"
    private let second = "second@example.com"
    private var launcher: CodexAccountLauncher!
    private var session: HTTPModelSession!
    private var results: [TurnResult] = []

    override func setUp() async throws {
        L10n.setSelection(.english)
        results = []
        launcher = CodexAccountLauncher(first)
        CodexTransport.setLauncherForTesting(launcher)
        // The tracker is shared by the whole process: make the first account the known one.
        _ = try await CodexTransport.listModels()
        _ = try await CodexTransport.listModels()
        let config = ModelPreset.codex.makeConfig(systemPrompt: "S")
        session = HTTPModelSession(configProvider: { config }, effortStore: .inMemoryOnly)
        session.eventHandler = { [unowned self] in if case let .result(result) = $0 { results.append(result) } }
    }

    override func tearDown() async throws {
        session.shutdown()
        // Leave the account every other fake server is signed in with.
        CodexTransport.setLauncherForTesting(FakeCodexLauncher(server: FakeCodexServer()))
        _ = try await CodexTransport.listModels()
        CodexTransport.setLauncherForTesting(nil)
        L10n.setSelection(.system)
    }

    private func turn(_ text: String) async throws {
        let count = results.count
        try session.send(text: text, imageJPEG: nil, priority: nil)
        await waitUntil("result") { self.results.count > count }
    }

    func testTheSameAccountKeepsTheConversation() async throws {
        try await turn("SECRET-1")
        try await turn("next")
        XCTAssertEqual(results.map(\.isError), [false, false])
        XCTAssertTrue(launcher.turns(first).last?.contains("SECRET-1") ?? false)
    }

    func testAnotherAccountNeverGetsTheConversation() async throws {
        try await turn("SECRET-1")
        launcher.signIn(second)
        try await turn("next")
        XCTAssertEqual(results.last?.terminalReason, TurnResult.connectionChangedReason)
        XCTAssertTrue(launcher.turns(second).isEmpty, "nothing was sent")
        XCTAssertTrue(session.historySnapshot.isEmpty)

        try await turn("again")
        XCTAssertEqual(results.last?.terminalReason, TurnResult.connectionChangedReason, "not until a new task starts")
        XCTAssertTrue(launcher.turns(second).isEmpty)

        try session.start()
        try await turn("new task")
        XCTAssertEqual(results.last?.isError, false)
        XCTAssertEqual(launcher.turns(second).count, 1)
        XCTAssertFalse(launcher.turns(second)[0].contains("SECRET-1"))
    }

    func testAFirstMessageIsNotHandedToAnAccountFoundWhileSending() async throws {
        launcher.signIn(second)
        try await turn("SECRET-1")
        XCTAssertEqual(results.last?.terminalReason, TurnResult.connectionChangedReason)
        XCTAssertTrue(launcher.turns(second).isEmpty)
    }

    /// The change is noticed between launching the conversation and its first message (a check in Settings).
    func testAnAccountReadBetweenLaunchAndSendStopsTheMessage() async throws {
        try session.start()
        launcher.signIn(second)
        _ = try await CodexTransport.listModels()
        try await turn("SECRET-1")
        XCTAssertEqual(results.last?.terminalReason, TurnResult.connectionChangedReason)
        XCTAssertTrue(launcher.turns(second).isEmpty)
    }

    /// No account was ever read (revision 0) and the first turn never got an answer.
    func testTextOfATurnWithoutAKnownAccountIsNeverSentLater() async throws {
        session.codexAccounts = CodexAccountTracker()
        CodexTransport.setLauncherForTesting(MissingCodexLauncher())
        try await turn("SECRET-1")
        XCTAssertEqual(results.last?.isError, true)
        XCTAssertTrue(session.historySnapshot.isEmpty)
        launcher.signIn(second)
        CodexTransport.setLauncherForTesting(launcher)
        try session.start()
        try await turn("new task")
        XCTAssertEqual(launcher.turns(second).count, 1)
        XCTAssertFalse(launcher.turns(second)[0].contains("SECRET-1"))
    }

    private func makeController(_ ui: MockUI) -> AgentController {
        AgentController(session: session, perception: MockPerception(), executor: MockExecutor(), ui: ui, settings: {
            AgentSettings(model: "codex/gpt-6.3-astra", screenshotPolicy: .always, settleDelayMs: 0, instantCommands: false,
                          connection: ConnectionIdentity(provider: "codex",
                                                         accountRevision: CodexAccountTracker.shared.snapshot.accountRevision))
        })
    }

    func testAnAccountChangeFoundWhileSendingWaitsForTheUser() async {
        let ui = MockUI()
        let controller = makeController(ui)
        controller.submit("SECRET-1", source: .typed)
        await waitUntil("first task") { self.launcher.turns(self.first).count == 1 && controller.phase == .idle }
        launcher.signIn(second)
        controller.submit("second task", source: .typed)
        await waitUntil("error") { !ui.errors.isEmpty }
        await settle(60)
        XCTAssertTrue(launcher.turns(second).isEmpty, "neither the instruction nor a new screenshot by itself")
        XCTAssertEqual(ui.notSent, ["second task"], "the user gets the text back")
        guard case .error = controller.phase else { return XCTFail("\(controller.phase)") }

        controller.submit("second task", source: .typed)
        await waitUntil("sent by the user") { self.launcher.turns(self.second).count == 1 && controller.phase == .idle }
        let sent = launcher.turns(second)[0]
        XCTAssertTrue(sent.contains("second task"))
        XCTAssertFalse(sent.contains("SECRET-1"))
        XCTAssertEqual(ui.errors.count, 1)
    }

    func testAChangeKnownBeforeTheTaskJustStartsANewConversation() async throws {
        let ui = MockUI()
        let controller = makeController(ui)
        controller.submit("SECRET-1", source: .typed)
        await waitUntil("first task") { self.launcher.turns(self.first).count == 1 && controller.phase == .idle }
        launcher.signIn(second)
        _ = try await CodexTransport.listModels()
        controller.submit("second task", source: .typed)
        await waitUntil("second task") { self.launcher.turns(self.second).count == 1 && controller.phase == .idle }
        XCTAssertTrue(ui.errors.isEmpty, "\(ui.errors)")
        XCTAssertTrue(ui.notSent.isEmpty)
        XCTAssertFalse(launcher.turns(second)[0].contains("SECRET-1"))
    }
}

final class CodexConversationOwnerTests: XCTestCase {
    private func known(_ revision: UInt64, _ continuity: CodexAccountContinuity = .same) -> CodexAccountTracker.Snapshot {
        CodexAccountTracker.Snapshot(status: .chatGPT, accountRevision: revision, continuity: continuity)
    }

    func testAKnownAccountIsInsistedOn() {
        let account = CodexConversationAccount(launchedWith: known(3))
        XCTAssertEqual(account.continuation(known(3)), .expect(3))
        XCTAssertEqual(account.continuation(known(4, .changed)), .changed)
    }

    func testStartingWithoutAKnownAccount() {
        let early = CodexConversationAccount()
        XCTAssertEqual(early.continuation(CodexAccountTracker.Snapshot()), .expect(nil))
        XCTAssertTrue(early.isUndetermined)
        early.noteAnswer(known(1, .first))
        XCTAssertEqual(early.continuation(known(1, .first)), .expect(1))
        XCTAssertEqual(early.continuation(known(2, .changed)), .changed)

        // Another account was read by the time the answer was noticed: it could be either.
        let late = CodexConversationAccount()
        _ = late.continuation(CodexAccountTracker.Snapshot())
        late.noteAnswer(known(2, .changed))
        XCTAssertEqual(late.continuation(known(2, .changed)), .changed)
        XCTAssertEqual(CodexConversationAccount().continuation(known(2, .changed)), .changed)
    }

    func testAnAccountThatCantBeIdentifiedGetsOneRequestAndNoHistory() {
        let account = CodexConversationAccount(launchedWith: known(2, .uncertain))
        XCTAssertEqual(account.continuation(known(2, .uncertain)), .expect(nil))
        XCTAssertTrue(account.isUnidentified)
        XCTAssertEqual(account.continuation(known(3, .uncertain)), .changed)
        XCTAssertEqual(account.continuation(known(2, .uncertain)), .changed)

        let first = CodexConversationAccount()
        _ = first.continuation(CodexAccountTracker.Snapshot())
        first.noteAnswer(known(1, .uncertain))
        XCTAssertEqual(first.continuation(known(1, .uncertain)), .changed)
    }
}
