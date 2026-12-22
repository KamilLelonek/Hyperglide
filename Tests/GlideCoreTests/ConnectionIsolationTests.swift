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

    func testTextThatCouldNotBeSentIsNotSentLater() async throws {
        struct Refused: Error {}
        try session.start()
        configError = Refused()
        try await turn("SECRET-A", image: image)
        configError = nil
        use("b.example", key: Self.keyB, revision: 2)
        try await turn("hello B")
        XCTAssertEqual(server.chatRequests.count, 1)
        XCTAssertFalse(server.chatRequests[0].bodyText.contains("SECRET-A"))
        XCTAssertFalse(server.chatRequests[0].bodyText.contains(image.base64EncodedString()))
    }

    func testAQueuedMessageStaysWithTheServerItWasMeantFor() async throws {
        let gate = StubGate()
        server.enqueueChat(.sse(SSE.start() + SSE.textBlockStart(), then: gate, SSE.text("done") + SSE.blockStop() + SSE.end()))
        try session.send(text: "first A", imageJPEG: nil, priority: nil)
        await waitUntil("A's request") { self.server.chatRequests.count == 1 }
        try session.send(text: "SECRET-A2", imageJPEG: image, priority: nil)
        use("b.example", key: Self.keyB, revision: 2)
        gate.open()
        await waitUntil("a result for each message") { self.results.count == 2 }

        XCTAssertEqual(results[0].isError, false)
        XCTAssertEqual(results[1].terminalReason, TurnResult.connectionChangedReason)
        XCTAssertTrue(requests(to: "b.example").isEmpty)
        XCTAssertEqual(requests(to: "a.example").count, 1)
        XCTAssertTrue(session.historySnapshot.isEmpty)

        try await turn("hello B")
        XCTAssertEqual(requests(to: "b.example").count, 1)
        let sentToB = requests(to: "b.example")[0].bodyText
        XCTAssertFalse(sentToB.contains("SECRET-A2") || sentToB.contains("first A") || sentToB.contains(image.base64EncodedString()))
    }

    func testQueuedMessagesOfAnUnchangedConnectionAllGoOut() async throws {
        let gate = StubGate()
        server.enqueueChat(.sse(SSE.start() + SSE.textBlockStart(), then: gate, SSE.text("done") + SSE.blockStop() + SSE.end()))
        for text in ["one", "two", "three"] { try session.send(text: text, imageJPEG: nil, priority: nil) }
        await waitUntil("the first request") { self.server.chatRequests.count == 1 }
        gate.open()
        await waitUntil("all results") { self.results.count == 3 }
        XCTAssertEqual(results.map(\.isError), [false, false, false])
        XCTAssertEqual(server.chatRequests.count, 3)
        XCTAssertTrue(server.chatRequests[2].bodyText.contains("one"))
    }

    /// The request is made off the main actor: what changes before that counts.
    func testAChangeRightAfterSendingStopsTheFirstRequest() async throws {
        try session.send(text: "SECRET-A", imageJPEG: image, priority: nil)
        use("b.example", key: Self.keyB, revision: 2)
        await waitUntil("a result") { self.results.count == 1 }
        XCTAssertEqual(results[0].terminalReason, TurnResult.connectionChangedReason)
        XCTAssertTrue(server.chatRequests.isEmpty)
    }

    func testAKeyThatIsGoneRightAfterSendingLeavesNothingForLater() async throws {
        struct Refused: LocalizedError { var errorDescription: String? { "no key" } }
        try session.send(text: "SECRET-A", imageJPEG: image, priority: nil)
        configError = Refused()
        await waitUntil("a result") { self.results.count == 1 }
        XCTAssertEqual(results[0].isError, true)
        XCTAssertTrue(server.chatRequests.isEmpty)
        XCTAssertTrue(session.historySnapshot.isEmpty)
        configError = nil
        try await turn("next")
        XCTAssertEqual(server.chatRequests.count, 1)
        XCTAssertFalse(server.chatRequests[0].bodyText.contains("SECRET-A"))
    }

    func testARetryIsNotSentOnceTheKeyChanged() async throws {
        session.retryPolicy = HTTPRetryPolicy(jitter: { 1.0 })
        session.retrySleep = { [weak self] _ in await self?.replaceKey() }
        server.enqueueChat(.json(status: 529, #"{"type":"error","error":{"type":"overloaded_error","message":"Overloaded"}}"#))
        try await turn("SECRET-A")
        XCTAssertEqual(results.map(\.terminalReason), [TurnResult.connectionLostReason], "the first attempt had gone out")
        XCTAssertEqual(server.chatRequests.count, 1)
        XCTAssertTrue(session.historySnapshot.isEmpty)
    }

    private func replaceKey() { use("a.example", key: Self.keyB, revision: 2) }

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

    private func makeController(perception: MockPerception? = nil) -> (AgentController, MockUI) {
        let ui = MockUI()
        let controller = AgentController(session: session, perception: perception ?? MockPerception(), executor: MockExecutor(), ui: ui, settings: { [unowned self] in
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

    func testAChangeDuringATaskStopsBeforeTheNextStep() async {
        let gate = StubGate()
        server.enqueueChat(.sse(SSE.start() + SSE.textBlockStart(), then: gate, SSE.text("look\n") + SSE.blockStop() + SSE.end()))
        let perception = MockPerception()
        let (controller, ui) = makeController(perception: perception)
        controller.submit("SECRET-A", source: .typed)
        await waitUntil("the first step") { self.server.chatRequests.count == 1 }
        perception.holdNext = true
        gate.open()
        await waitUntil("the look for the second step") { perception.isHolding }
        use("b.example", key: Self.keyB, revision: 2)
        perception.release()
        await waitUntil("the end of the task") { !controller.phase.isBusy }

        XCTAssertEqual(ui.errors, [ConnectionIdentity.changedMessage])
        XCTAssertEqual(server.chatRequests.count, 1, "neither server gets the second step")
        XCTAssertTrue(ui.notSent.isEmpty, "the instruction itself had gone to A")

        await run("hello B", on: controller)
        let sentToB = requests(to: "b.example")
        XCTAssertEqual(sentToB.count, 1)
        XCTAssertFalse(sentToB[0].bodyText.contains("SECRET-A"))
        XCTAssertEqual(sentToB[0].messages.count, 1)
        XCTAssertEqual(requests(to: "a.example").count, 1, "no way back to the old address")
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

// MARK: - A change during a task

/// The agent loop alone: what it sends, runs, shows and gives back when the connection changes at each point of a task.
@MainActor
final class AgentConnectionChangeTests: XCTestCase {
    private var session: MockSession!
    private var perception: MockPerception!
    private var executor: MockExecutor!
    private var ui: MockUI!
    private var settings: AgentSettings!
    private var controller: AgentController!

    override func setUp() async throws {
        L10n.setSelection(.english)
        session = MockSession()
        perception = MockPerception()
        executor = MockExecutor()
        ui = MockUI()
        settings = AgentSettings(screenshotPolicy: .never, settleDelayMs: 0, sparseElementThreshold: 5, instantCommands: false,
                                 connection: ConnectionIdentity(provider: "custom", destination: URL(string: "https://a.example/v1"),
                                                                credentialRevision: 1))
        controller = AgentController(session: session, perception: perception, executor: executor, ui: ui,
                                     settings: { [unowned self] in settings })
        controller.settleRechecks = [.milliseconds(5)]
        controller.settleCap = .milliseconds(20)
    }

    override func tearDown() async throws {
        controller.stop()
        controller = nil
        L10n.setSelection(.system)
    }

    private func start(_ text: String = "SECRET-A") async {
        let count = session.sent.count
        controller.submit(text, source: .typed)
        await waitUntil("the message") { session.sent.count == count + 1 }
    }

    private func finish() async {
        session.reply("done")
        await waitUntil("the end of the task") { controller.phase == .idle }
    }

    private func assertEnded(unsent: String?, file: StaticString = #filePath, line: UInt = #line) async {
        await waitUntil("the end of the task", file: file, line: line) { !controller.phase.isBusy }
        XCTAssertEqual(ui.errors, [ConnectionIdentity.changedMessage], file: file, line: line)
        XCTAssertEqual(ui.connectionChanges, [unsent], file: file, line: line)
        XCTAssertEqual(ui.notSent, unsent.map { [$0] } ?? [], file: file, line: line)
        XCTAssertFalse(session.isRunning, "the conversation is gone", file: file, line: line)
    }

    private func click(_ id: Int) -> Action { .click(.element(id), button: .left, count: 1, modifiers: []) }

    func testAnotherKeyWhileLookingSendsNothingAndGivesTheWordsBack() async {
        await assertNothingIsSent { self.settings.connection?.credentialRevision = 2 }
    }

    func testAnotherAccountWhileLookingSendsNothingAndGivesTheWordsBack() async {
        await assertNothingIsSent { self.session.accountHasChanged = true }
    }

    private func assertNothingIsSent(after change: () -> Void) async {
        perception.holdNext = true
        controller.submit("my words", source: .typed)
        await waitUntil("the look") { perception.isHolding }
        change()
        perception.release()
        await assertEnded(unsent: "my words")
        XCTAssertTrue(session.sent.isEmpty)
        XCTAssertTrue(controller.mayRepeatWhatIsShown(), "they were never said to anyone")

        await start("my words")
        XCTAssertEqual(session.sent.count, 1, "sent once the user asks again")
        XCTAssertEqual(session.starts, 2, "in a conversation of its own")
    }

    func testAReplyToTheEarlierAccountRunsNothingMore() async {
        await start()
        session.push(.messageStart, .textDelta("click #1\n"))
        session.accountHasChanged = true
        session.push(.textDelta("click #2\n"))
        await assertEnded(unsent: nil)
        XCTAssertEqual(executor.enqueued, [click(1)])
        XCTAssertTrue(executor.performed.isEmpty, "what was still waiting is dropped")

        session.reply("click #3\ndone") // The rest of it, late.
        XCTAssertEqual(executor.enqueued, [click(1)])
        XCTAssertEqual(ui.errors.count, 1)
    }

    func testTheLastLineIsNotCompletedAfterAChange() async {
        await start()
        session.push(.messageStart, .textDelta("click #1"))
        session.accountHasChanged = true
        session.push(.messageStop)
        await assertEnded(unsent: nil)
        XCTAssertTrue(executor.enqueued.isEmpty)
    }

    func testACompleteReplyIsCheckedToo() async {
        await start()
        session.push(.messageStart, .textDelta("click #1\ndone"), .messageStop)
        session.accountHasChanged = true
        session.push(.result(.ok))
        await assertEnded(unsent: nil)
        XCTAssertTrue(executor.performed.isEmpty)
    }

    func testCommandsStillWaitingAreNotRunAfterAChange() async {
        await start()
        executor.didPerform = { [unowned self] _ in session.accountHasChanged = true }
        session.reply("click #1\nclick #2\nsay \"SECRET-A\"\n")
        await assertEnded(unsent: nil)
        XCTAssertEqual(executor.performed, [click(1)])
        XCTAssertTrue(ui.said.isEmpty)
    }

    func testAnApprovalGivenAfterAChangeAllowsNothing() async {
        await start()
        ui.onConfirm = { [unowned self] in settings.connection?.credentialRevision = 2 }
        session.reply("confirm \"Send it?\"\nclick #1\n")
        await assertEnded(unsent: nil)
        XCTAssertEqual(ui.questions, ["Send it?"])
        XCTAssertTrue(executor.performed.isEmpty)
    }

    func testAnAccountNobodyCanTellGetsOneMessage() async {
        session.accountIsUnknown = true
        await start()
        session.reply("look\n")
        await assertEnded(unsent: nil)
        XCTAssertEqual(session.sent.count, 1, "nothing is added to it")
        await start("next")
        await finish()
        await start("another")
        XCTAssertEqual(session.restarts, 1, "and no task continues the last one")
        XCTAssertEqual(ui.connectionChanges.count, 2)
    }

    func testASteerThatCannotGoOutComesBack() async {
        await start()
        session.push(.messageStart, .textDelta("click #1\n"))
        controller.submit("second", source: .typed)
        session.accountHasChanged = true
        session.push(.result(.interrupted))
        await assertEnded(unsent: "second")
        XCTAssertEqual(session.sent.count, 1)
    }

    private func refuse(_ reason: String) {
        session.push(.result(TurnResult(isError: true, subtype: "error", text: ConnectionIdentity.changedMessage, terminalReason: reason)))
    }

    func testWordsTheSessionRefusedComeBack() async {
        await start("my words")
        refuse(TurnResult.connectionChangedReason)
        await assertEnded(unsent: "my words")
    }

    func testWordsTheSessionHadSentDoNotComeBack() async {
        await start()
        refuse(TurnResult.connectionLostReason)
        await assertEnded(unsent: nil)
    }

    // MARK: Try again

    private func fail() async {
        session.push(.result(TurnResult(isError: true, subtype: "error", text: "down", terminalReason: TurnResult.modelAPIErrorReason)))
        await waitUntil("the error") { controller.phase == .error("down") }
    }

    func testAnInstructionIsOnlyRepeatedOnTheConnectionItWentTo() async {
        await start()
        await fail()
        XCTAssertTrue(controller.mayRepeatWhatIsShown())
        settings.connection?.credentialRevision = 2 // Nobody called `settingsChanged()` yet.
        XCTAssertFalse(controller.mayRepeatWhatIsShown())
        XCTAssertEqual(ui.connectionChanges, [nil], "it isn't on show any more")
        XCTAssertTrue(ui.notSent.isEmpty)
        XCTAssertEqual(session.sent.count, 1)
    }

    func testAnInstructionThatNeverWentOutComesBackInsteadOfBeingRepeated() async {
        await start()
        await finish()
        session.shutdown()
        session.startError = ClaudeSessionError.launchFailed("down")
        controller.submit("my words", source: .typed)
        XCTAssertFalse(controller.phase.isBusy)
        XCTAssertEqual(ui.connectionChanges, [nil], "the first conversation went with its process")
        settings.connection = ConnectionIdentity(provider: "openai")
        XCTAssertFalse(controller.mayRepeatWhatIsShown())
        XCTAssertEqual(ui.connectionChanges, [nil, "my words"])
        XCTAssertEqual(ui.notSent, ["my words"])
    }

    /// The very first task: nothing was ever sent, so there is no conversation that could have changed hands.
    func testTheFirstInstructionThatNeverWentOutIsNotRepeatedOnAnotherConnection() async {
        perception.holdNext = true
        controller.submit("my words", source: .typed)
        await waitUntil("the look") { perception.isHolding }
        session.startError = ClaudeSessionError.launchFailed("down") // Sending fails; the session itself stays.
        perception.release()
        await waitUntil("the error") { !controller.phase.isBusy }
        XCTAssertTrue(session.isRunning)
        XCTAssertTrue(controller.mayRepeatWhatIsShown(), "nothing changed")
        settings.connection?.credentialRevision = 2
        XCTAssertFalse(controller.mayRepeatWhatIsShown())
        XCTAssertEqual(ui.notSent, ["my words"])
        XCTAssertTrue(session.sent.isEmpty)
    }

    func testWordsForAProcessThatNeverStartedAreNotRepeatedByThemselves() async {
        session.startError = ClaudeSessionError.launchFailed("down")
        controller.submit("my words", source: .typed)
        session.startError = nil
        controller.prewarm() // Signed in as whoever it is by now.
        XCTAssertFalse(controller.mayRepeatWhatIsShown())
        XCTAssertEqual(ui.notSent, ["my words"])
        XCTAssertTrue(session.sent.isEmpty)
    }

    // MARK: A model that isn't ready yet

    func testTryAgainOnTheSameConnectionStillWaitsForTheModel() async {
        await start()
        await fail()
        controller.mayStartAI = { _ in false } // A model picked a moment ago, its account still being checked.
        XCTAssertTrue(controller.mayRepeatWhatIsShown(), "the same connection")
        controller.submit("SECRET-A", source: .typed) // What Try again does next.
        XCTAssertEqual(controller.phase, .idle)
        XCTAssertEqual(session.sent.count, 1, "not past the check")
        XCTAssertEqual(ui.tasks, ["SECRET-A"], "nothing new is announced")
        XCTAssertTrue(ui.connectionChanges.isEmpty, "the conversation stays for once it is ready")
    }

    func testARefusedRequestTakesWhatAnotherConnectionSaidOffTheScreen() async {
        await start()
        await fail()
        settings.connection?.credentialRevision = 2 // Nobody called `settingsChanged()` yet.
        controller.mayStartAI = { _ in false }
        controller.submit("newer words", source: .typed)
        XCTAssertEqual(controller.phase, .idle)
        XCTAssertEqual(ui.connectionChanges, [nil], "what the first key's conversation said is gone at once")
        XCTAssertTrue(ui.notSent.isEmpty, "nothing of it comes back over the newer words")
        XCTAssertTrue(controller.mayRepeatWhatIsShown())
        XCTAssertEqual(ui.connectionChanges, [nil])

        controller.mayStartAI = { _ in true }
        await start("newer words")
        XCTAssertEqual(session.restarts, 1, "a conversation of its own")
        XCTAssertFalse(session.sentTexts[1].contains("SECRET-A"), session.sentTexts[1])
        XCTAssertEqual(ui.connectionChanges, [nil])
    }

    /// A task whose words never went out: sending fails, the session itself stays.
    private func failBeforeSending() async {
        perception.holdNext = true
        controller.submit("my words", source: .typed)
        await waitUntil("the look") { perception.isHolding }
        session.startError = ClaudeSessionError.launchFailed("down")
        perception.release()
        await waitUntil("the error") { !controller.phase.isBusy }
        session.startError = nil
    }

    func testWordsThatNeverWentOutAreNotTriedOnAnotherKeyWhileItsModelIsNotReady() async {
        await failBeforeSending()
        settings.connection?.credentialRevision = 2
        controller.mayStartAI = { _ in false }
        XCTAssertFalse(controller.mayRepeatWhatIsShown(), "they were meant for the first key")
        XCTAssertEqual(ui.notSent, ["my words"], "back in the field for the user, not sent")
        XCTAssertEqual(ui.connectionChanges, ["my words"])
        XCTAssertTrue(session.sent.isEmpty)
    }

    // MARK: Words for an account that is gone

    func testWordsForAnAccountToldApartDontComeBackForAnother() async {
        settings.connection?.accountRevision = 1
        await failBeforeSending()
        settings.connection?.accountRevision = 2 // Another account signed in; Settings and a prewarm follow.
        controller.settingsChanged()
        controller.prewarm()
        XCTAssertFalse(controller.mayRepeatWhatIsShown())
        XCTAssertEqual(ui.connectionChanges, [nil], "Try again and its context are gone")
        XCTAssertTrue(ui.notSent.isEmpty, "not into the field for the other account")

        _ = controller.mayRepeatWhatIsShown() // A late Try again.
        XCTAssertTrue(ui.notSent.isEmpty)
        XCTAssertEqual(ui.connectionChanges, [nil])
        XCTAssertTrue(session.sent.isEmpty)
    }

    func testWordsForTheFirstAccountReadMayStillBeTriedAgain() async {
        await failBeforeSending()
        settings.connection?.accountRevision = 1 // The account it was for, read for the first time.
        XCTAssertTrue(controller.mayRepeatWhatIsShown())
        XCTAssertTrue(ui.connectionChanges.isEmpty)
    }

    func testWordsForASessionWhoseAccountChangedDontComeBack() async {
        await failBeforeSending()
        session.accountHasChanged = true // Another sign-in of the CLI, seen by its session.
        settings.effort = "high"
        controller.settingsChanged()
        XCTAssertFalse(session.accountHasChanged, "the new process knows nothing of it")
        controller.prewarm()
        XCTAssertFalse(controller.mayRepeatWhatIsShown())
        XCTAssertTrue(ui.notSent.isEmpty)
        XCTAssertEqual(ui.connectionChanges, [nil])
        XCTAssertTrue(session.sent.isEmpty)
    }

    func testWordsGivenBackOnceDontComeBackOnALaterTryAgain() async {
        perception.holdNext = true
        controller.submit("my words", source: .typed)
        await waitUntil("the look") { perception.isHolding }
        settings.connection?.credentialRevision = 2
        perception.release()
        await assertEnded(unsent: "my words")

        settings.connection?.credentialRevision = 3
        XCTAssertFalse(controller.mayRepeatWhatIsShown())
        XCTAssertEqual(ui.notSent, ["my words"], "the field has them already")
        XCTAssertEqual(ui.connectionChanges, ["my words", nil])
        XCTAssertTrue(session.sent.isEmpty)
    }

    // MARK: The process dies

    /// As `ClaudeSession` reports it.
    private func processDies() {
        session.isRunning = false
        session.terminationHandler?("PRIVATE-STDERR")
    }

    func testNothingSaidToADeadProcessIsRepeatedEvenAfterPrewarming() async {
        await start()
        await fail()
        processDies()
        controller.prewarm()
        XCTAssertTrue(session.isRunning)
        XCTAssertFalse(controller.mayRepeatWhatIsShown())
        XCTAssertEqual(ui.connectionChanges, [nil])
        XCTAssertTrue(ui.notSent.isEmpty)
        XCTAssertEqual(session.sent.count, 1)
    }

    func testTheNextTaskAfterADeadProcessStartsWithNothingOnShow() async {
        await start()
        await finish()
        processDies()
        XCTAssertTrue(ui.errors.isEmpty && ui.connectionChanges.isEmpty, "nobody is disturbed while idle")
        controller.prewarm()
        await start("next")
        XCTAssertEqual(ui.connectionChanges, [nil])
        XCTAssertEqual(ui.tasks, ["SECRET-A", "next"])
    }

    func testAProcessThatDiesDuringATaskTakesTheConversationAlong() async {
        await start()
        session.push(.messageStart, .textDelta("click #1\n"))
        processDies()
        XCTAssertEqual(ui.errors, ["Claude Code stopped unexpectedly."])
        XCTAssertEqual(ui.connectionChanges, [nil])
        XCTAssertTrue(ui.notSent.isEmpty, "it had been sent")
        XCTAssertTrue(executor.performed.isEmpty)
        await start("next")
        XCTAssertEqual(session.sent.count, 2)
    }

    func testWordsWaitingForAProcessThatDiesComeBack() async {
        perception.holdNext = true
        controller.submit("my words", source: .typed)
        await waitUntil("the look") { perception.isHolding }
        processDies()
        perception.release()
        XCTAssertEqual(ui.notSent, ["my words"])
        XCTAssertEqual(ui.connectionChanges, ["my words"])
        controller.prewarm()
        XCTAssertFalse(controller.mayRepeatWhatIsShown(), "nothing proves that it is the same account")
        XCTAssertTrue(session.sent.isEmpty)
    }

    func testPrewarmingNeverReplacesTheProcessOfARunningTask() async {
        await start()
        session.isRunning = false // Not reported yet.
        controller.prewarm()
        XCTAssertFalse(session.isRunning)
        XCTAssertEqual(session.starts, 1)
    }

    func testAnInstantCommandThatFailsAfterTheProcessDiedIsNotHandedToTheNextOne() async {
        await start()
        await finish()
        settings.instantCommands = true
        executor.failNext = "no app named Safarri"
        controller.submit("open Safarri", source: .typed)
        processDies() // While it runs.
        await assertEnded(unsent: "open Safarri")
        XCTAssertEqual(session.sent.count, 1)
    }

    func testAnotherServicePickedDuringATaskIsForTheNextOne() async {
        await start()
        settings.connection = ConnectionIdentity(provider: "openai", credentialRevision: 7)
        session.reply("look\n")
        await waitUntil("the second step") { session.sent.count == 2 }
        await finish()
        XCTAssertTrue(ui.errors.isEmpty && ui.connectionChanges.isEmpty)

        await start("next")
        XCTAssertEqual(session.restarts, 1)
        XCTAssertEqual(ui.connectionChanges, [nil], "what is on show was said to the other service")
        XCTAssertEqual(ui.tasks, ["SECRET-A", "next"])
    }

    func testAnAccountChangeDuringAnIdleRestartStillClearsWhatIsShown() async {
        await start()
        await finish()
        session.accountHasChanged = true
        settings.effort = "high"
        controller.settingsChanged()
        XCTAssertFalse(session.accountHasChanged, "the new conversation knows nothing of it")
        await start("next")
        XCTAssertEqual(ui.connectionChanges, [nil])
    }

    // MARK: What is left of the last task

    func testResultsKeptForKeepGoingAreNotToldToAnotherConnection() async {
        settings.maxStepsPerTask = 0
        await start()
        executor.failNext = "SECRET-A is covered"
        session.reply("click #1\n")
        await waitUntil("the step limit") { controller.phase == .idle }
        settings.connection?.credentialRevision = 2
        await start("keep going")
        XCTAssertFalse(session.sentTexts[1].contains("SECRET-A"), session.sentTexts[1])
    }

    func testAFailedInstantCommandTellsAnotherConnectionOnlyItsOwnFailure() async {
        settings.maxStepsPerTask = 0
        await start()
        executor.failNext = "SECRET-A is covered"
        session.reply("click #1\n")
        await waitUntil("the step limit") { controller.phase == .idle }
        settings.connection?.credentialRevision = 2
        settings.instantCommands = true
        executor.failNext = "no app named Safarri"
        await start("open Safarri")
        XCTAssertTrue(session.sentTexts[1].contains("no app named Safarri"))
        XCTAssertFalse(session.sentTexts[1].contains("SECRET-A"), session.sentTexts[1])
        XCTAssertEqual(session.restarts, 1)
    }

    func testAnInstantCommandThatFailsAfterAChangeIsNotHandedToTheNewConnection() async {
        settings.instantCommands = true
        executor.failNext = "no app named Safarri"
        controller.submit("open Safarri", source: .typed)
        settings.connection = ConnectionIdentity(provider: "openai") // While it runs.
        await assertEnded(unsent: "open Safarri")
        XCTAssertTrue(session.sent.isEmpty)
    }

    func testWordsAfterAnInstantCommandStartATaskOfTheirOwn() async {
        await start()
        await finish()
        settings.connection = ConnectionIdentity(provider: "openai")
        settings.instantCommands = true
        controller.submit("open Safari", source: .typed) // Still running:
        await start("what is on the screen")
        XCTAssertEqual(session.restarts, 1, "not a message to the conversation with the first service")
        XCTAssertTrue(session.sentTexts[1].hasSuffix("<user>what is on the screen</user>"))
    }

    func testResumingAfterAnInstantCommandSendsNothing() async {
        await start()
        await finish()
        settings.instantCommands = true
        controller.submit("open Safari", source: .typed)
        controller.userTookOver()
        controller.userResumed()
        XCTAssertEqual(controller.phase, .idle)
        await settle()
        XCTAssertEqual(session.sent.count, 1)
    }

    // MARK: Waiting for the CLI

    private func submitWaitingForTheCLI() -> AsyncGate {
        let gate = AsyncGate()
        session.startError = ClaudeSessionError.cliNotFound
        controller.locateCLI = { [unowned self] _ in
            await gate.wait()
            session.startError = nil
            return true
        }
        controller.submit("my words", source: .typed)
        XCTAssertEqual(controller.phase, .starting)
        return gate
    }

    func testATaskWaitingForTheCLIIsNotHandedToAnotherService() async {
        settings.connection = ConnectionIdentity(provider: "claude")
        let gate = submitWaitingForTheCLI()
        settings.connection = ConnectionIdentity(provider: "openai")
        gate.open()
        await assertEnded(unsent: "my words")
        XCTAssertTrue(session.sent.isEmpty)
        await start("my words")
        XCTAssertEqual(session.sent.count, 1)
    }

    func testAStopWhileWaitingForTheCLICounts() async {
        let gate = submitWaitingForTheCLI()
        controller.stop()
        gate.open()
        await waitUntil("the end of the search") { session.startError == nil }
        await settle()
        XCTAssertTrue(session.sent.isEmpty)
        XCTAssertEqual(controller.phase, .idle)
    }
}

// MARK: - Codex accounts

/// A new fake server per request, all signed in with the account set at the time.
private final class CodexAccountLauncher: CodexLauncher, @unchecked Sendable {
    private let lock = NSLock()
    private var email: String
    private var launched: [(email: String, server: FakeCodexServer)] = []
    private var _identifiable = true
    private var _turnScript = FakeCodexServer.replying("done\n")
    private var _onRead: (@Sendable () -> Void)?

    init(_ email: String) { self.email = email }

    func signIn(_ email: String) { lock.withLock { self.email = email } }

    /// false: `account/read` says nothing that tells the account apart (`email` only names it for `turns`).
    var identifiable: Bool {
        get { lock.withLock { _identifiable } }
        set { lock.withLock { _identifiable = newValue } }
    }

    /// What every server launched from now on plays after `turn/start`.
    var turnScript: [FakeCodexServer.Step] {
        get { lock.withLock { _turnScript } }
        set { lock.withLock { _turnScript = newValue } }
    }

    /// Called when a server launched from now on is asked for the account, before it answers.
    var onRead: (@Sendable () -> Void)? {
        get { lock.withLock { _onRead } }
        set { lock.withLock { _onRead = newValue } }
    }

    func launch() throws -> CodexChannel {
        lock.withLock {
            let server = FakeCodexServer(turnScript: _turnScript)
            var account: [String: Any] = ["type": "chatgpt", "planType": "plus"]
            if _identifiable { account["email"] = email }
            server.results["account/read"] = ["account": account]
            if let _onRead { server.onMethod["account/read"] = _onRead }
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

    func testSigningOutAndBackInStartsOver() async throws {
        try await turn("SECRET-1")
        CodexAccountTracker.shared.record(.notSignedIn, sessionConfirmed: false)
        XCTAssertTrue(session.accountHasChanged)
        try await turn("next")
        XCTAssertEqual(results.last?.terminalReason, TurnResult.connectionChangedReason)
        XCTAssertEqual(launcher.turns(first).count, 1)

        try session.start()
        try await turn("new task")
        XCTAssertEqual(results.last?.isError, false, "the same account, signed in again, works at once")
        XCTAssertFalse(launcher.turns(first).last?.contains("SECRET-1") ?? true)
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

    // MARK: Try again after a turn that failed

    private nonisolated static func identity(_ email: String) -> CodexAccountIdentity? {
        CodexAccountIdentity(accountRead: ["account": ["type": "chatgpt", "email": email]])
    }

    /// As if no account had been read in this run of the app: the session's own tracker, which reads every
    /// `account/read` of the fake servers as the account of `email` (nil: one that can't be told apart). Requests
    /// report to the shared tracker, whatever it holds.
    private func makeController(_ ui: MockUI, readingInto accounts: CodexAccountTracker, as email: String?) -> AgentController {
        session.codexAccounts = accounts
        launcher.identifiable = email != nil
        launcher.onRead = { _ = accounts.confirmed(email.flatMap(Self.identity), refreshed: false) }
        return AgentController(session: session, perception: MockPerception(), executor: MockExecutor(), ui: ui, settings: {
            AgentSettings(model: "codex/gpt-6.3-astra", screenshotPolicy: .always, settleDelayMs: 0, instantCommands: false,
                          connection: ConnectionIdentity(provider: "codex", accountRevision: accounts.snapshot.accountRevision))
        })
    }

    private func failFirstTask(_ controller: AgentController, _ ui: MockUI) async {
        controller.submit("SECRET-A", source: .typed)
        await waitUntil("the failed task") { !ui.errors.isEmpty && !controller.phase.isBusy }
    }

    /// The first account read (0 → 1) can't be identified. SECRET-A went out with `turn/start`, and the process died
    /// before any answer. Another account is signed in, and nothing reads it.
    func testATurnWithoutAnAnswerFromAnAccountNobodyCanTellIsNotTriedAgain() async {
        launcher.turnScript = [.exit]
        await assertTryAgainIsRefusedAfterAnAccountNobodyCanTell(partial: false)
    }

    /// The same with part of an answer before the process died.
    func testAPartOfAnAnswerFromAnAccountNobodyCanTellIsNotTriedAgain() async {
        launcher.turnScript = [
            .notify("turn/started", ["threadId": "T1", "turn": ["id": "U1"]]),
            .notify("item/started", ["threadId": "T1", "item": ["type": "agentMessage", "id": "m1", "text": ""]]),
            .notify("item/agentMessage/delta", ["threadId": "T1", "itemId": "m1", "delta": "Looking at "]),
            .exit,
        ]
        await assertTryAgainIsRefusedAfterAnAccountNobodyCanTell(partial: true)
    }

    private func assertTryAgainIsRefusedAfterAnAccountNobodyCanTell(partial: Bool, file: StaticString = #filePath, line: UInt = #line) async {
        let ui = MockUI()
        let accounts = CodexAccountTracker()
        let controller = makeController(ui, readingInto: accounts, as: nil)
        await failFirstTask(controller, ui)
        XCTAssertEqual(session.historySnapshot.last, partial ? .assistant("Looking at ") : nil, file: file, line: line)
        XCTAssertEqual(launcher.turns(first).count, 1, "it went out", file: file, line: line)
        XCTAssertEqual(accounts.snapshot.accountRevision, 1, "the first account read", file: file, line: line)
        XCTAssertEqual(accounts.snapshot.continuity, .uncertain, file: file, line: line)
        XCTAssertFalse(session.accountHasChanged, "no sign of a change", file: file, line: line)
        XCTAssertTrue(session.accountMayHaveChanged, "but nothing tells whose it was", file: file, line: line)

        launcher.signIn(second)
        launcher.turnScript = FakeCodexServer.replying("done\n")
        XCTAssertFalse(controller.mayRepeatWhatIsShown(), "Try again doesn't take it", file: file, line: line)
        XCTAssertEqual(ui.connectionChanges, [nil], file: file, line: line)
        XCTAssertTrue(ui.notSent.isEmpty, "it had gone out: nothing comes back", file: file, line: line)
        await settle(60)
        XCTAssertTrue(launcher.turns(second).isEmpty, "nothing was repeated", file: file, line: line)

        controller.submit("fresh task", source: .typed)
        await waitUntil("the new task", file: file, line: line) {
            self.launcher.turns(self.second).count == 1 && controller.phase == .idle
        }
        guard let sent = launcher.turns(second).first else { return XCTFail("No fresh turn", file: file, line: line) }
        XCTAssertTrue(sent.contains("fresh task"), file: file, line: line)
        XCTAssertFalse(sent.contains("SECRET-A"), file: file, line: line)
        XCTAssertEqual(ui.errors.count, 1, "the new task wasn't stopped: \(ui.errors)", file: file, line: line)
    }

    /// Nothing was read, so nothing went out: the same words may be tried again, as a first message.
    func testATurnThatFailedBeforeTheAccountWasReadMayBeTriedAgain() async {
        let ui = MockUI()
        let accounts = CodexAccountTracker()
        let controller = makeController(ui, readingInto: accounts, as: nil)
        CodexTransport.setLauncherForTesting(MissingCodexLauncher())
        await failFirstTask(controller, ui)
        XCTAssertEqual(accounts.snapshot.accountRevision, 0)
        XCTAssertFalse(session.accountMayHaveChanged)

        CodexTransport.setLauncherForTesting(launcher)
        XCTAssertTrue(controller.mayRepeatWhatIsShown())
        XCTAssertTrue(ui.connectionChanges.isEmpty)
        controller.submit("SECRET-A", source: .typed)
        await waitUntil("the retry") { self.launcher.turns(self.first).count == 1 && controller.phase == .idle }
        XCTAssertTrue(launcher.turns(first).first?.contains("SECRET-A") == true)
    }

    /// The first account read was told apart, and another one is read before Try again.
    func testAnotherAccountReadAfterATurnWithoutAnAnswerStopsTryAgain() async {
        let ui = MockUI()
        let accounts = CodexAccountTracker()
        let controller = makeController(ui, readingInto: accounts, as: first)
        launcher.turnScript = [.exit]
        await failFirstTask(controller, ui)
        XCTAssertEqual(accounts.snapshot.continuity, .first)
        XCTAssertFalse(session.accountMayHaveChanged, "the only account there has been")

        accounts.confirmed(Self.identity(second), refreshed: false) // A check in Settings, say.
        XCTAssertTrue(session.accountMayHaveChanged)
        XCTAssertFalse(controller.mayRepeatWhatIsShown())
        XCTAssertEqual(ui.connectionChanges, [nil])
        await settle(60)
        XCTAssertTrue(launcher.turns(second).isEmpty)
    }

    /// An account told apart when the turn went out: Try again is the user's, and the account is read again before it.
    func testATurnWithoutAnAnswerFromAKnownAccountMayBeTriedAgain() async {
        let ui = MockUI()
        let controller = makeController(ui)
        launcher.turnScript = [.exit]
        await failFirstTask(controller, ui)
        XCTAssertEqual(launcher.turns(first).count, 1)
        XCTAssertFalse(session.accountMayHaveChanged)

        launcher.turnScript = FakeCodexServer.replying("done\n")
        XCTAssertTrue(controller.mayRepeatWhatIsShown())
        XCTAssertTrue(ui.connectionChanges.isEmpty)
        controller.submit("SECRET-A", source: .typed)
        await waitUntil("the retry") { self.launcher.turns(self.first).count == 2 && controller.phase == .idle }
        XCTAssertEqual(ui.errors.count, 1)
        XCTAssertTrue(launcher.turns(second).isEmpty)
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

    func testAReplyCountsOnlyWhileNoOtherAccountWasRead() {
        let account = CodexConversationAccount(launchedWith: known(3))
        XCTAssertFalse(account.hasChanged(known(3)))
        XCTAssertTrue(account.hasChanged(known(4, .changed)))
        let early = CodexConversationAccount()
        XCTAssertFalse(early.hasChanged(known(1, .first)), "the only account there has been")
        XCTAssertTrue(early.hasChanged(known(2, .changed)))
    }

    func testAnAccountThatCantBeIdentifiedGetsOneRequestAndNoHistory() {
        let account = CodexConversationAccount(launchedWith: known(2, .uncertain))
        XCTAssertEqual(account.continuation(known(2, .uncertain)), .expect(nil))
        XCTAssertTrue(account.isUnidentified)
        XCTAssertFalse(account.hasChanged(known(3, .uncertain)), "its own request read it once more")
        XCTAssertEqual(account.continuation(known(3, .uncertain)), .changed)
        XCTAssertEqual(account.continuation(known(2, .uncertain)), .changed)

        let first = CodexConversationAccount()
        _ = first.continuation(CodexAccountTracker.Snapshot())
        first.noteAnswer(known(1, .uncertain))
        XCTAssertEqual(first.continuation(known(1, .uncertain)), .changed)
    }

    func testWhatWentToAnAccountNobodyCanTellMayHaveGoneToAnotherOne() {
        let answered = CodexConversationAccount(launchedWith: known(2, .uncertain))
        XCTAssertFalse(answered.mayHaveChanged(known(2, .uncertain)), "nothing was sent yet")
        _ = answered.continuation(known(2, .uncertain))
        XCTAssertFalse(answered.hasChanged(known(3, .uncertain)), "its reply still counts")
        XCTAssertTrue(answered.mayHaveChanged(known(3, .uncertain)))

        let unanswered = CodexConversationAccount.afterUnansweredTurn(known(1, .uncertain))
        XCTAssertTrue(unanswered.mayHaveChanged(known(1, .uncertain)))
        XCTAssertEqual(unanswered.continuation(known(1, .uncertain)), .changed)

        let told = CodexConversationAccount.afterUnansweredTurn(known(1, .first))
        XCTAssertFalse(told.mayHaveChanged(known(1, .first)), "the next request insists on it")
        XCTAssertEqual(told.continuation(known(1, .first)), .expect(1))
        XCTAssertTrue(told.mayHaveChanged(known(2, .changed)))
        XCTAssertFalse(CodexConversationAccount.afterUnansweredTurn(.init()).mayHaveChanged(.init()), "nothing was read")
    }
}
