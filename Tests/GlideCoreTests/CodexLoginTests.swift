import os
import XCTest
@testable import GlideCore

/// A scripted Codex that can sign in. The test decides when the browser part ends. No process, network,
/// browser or account: every address, id and e-mail is made up.
private final class FakeLoginServer: CodexChannel, @unchecked Sendable {
    static let goodURL = "https://auth.openai.com/oauth/authorize?code_challenge=SECRETCODE&redirect_uri=http%3A%2F%2Flocalhost%3A1455%2Fauth%2Fcallback"

    private let lock = NSLock()
    private let queue = CodexLineQueue()
    private var _sent: [[String: Any]] = []
    private var _closed = false
    private var _account: [String: Any]?
    private var startID: Any?

    // Set before the server is used.
    var config: [String: Any] = [:]
    var authURL: Any = FakeLoginServer.goodURL
    var loginID: Any = "login-1"
    var startError: (code: Int, message: String)?
    /// Leaves `account/login/start` unanswered until `answerStart()`.
    var holdsStart = false
    var silentMethods: Set<String> = []

    init(account: [String: Any]? = nil) { _account = account }

    var account: [String: Any]? {
        get { lock.withLock { _account } }
        set { lock.withLock { _account = newValue } }
    }
    var sent: [[String: Any]] { lock.withLock { _sent } }
    var methods: [String] { sent.compactMap { $0["method"] as? String } }
    var isClosed: Bool { lock.withLock { _closed } }
    func params(of method: String) -> [[String: Any]] {
        sent.filter { $0["method"] as? String == method }.map { $0["params"] as? [String: Any] ?? [:] }
    }

    func send(_ line: Data) throws {
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: line) as? [String: Any])
        let closed = lock.withLock { () -> Bool in
            if !_closed { _sent.append(object) }
            return _closed
        }
        guard !closed else { throw CodexFailure.processExited }
        guard let method = object["method"] as? String, let id = object["id"], !silentMethods.contains(method) else { return }
        switch method {
        case "config/read": reply(id, ["config": config])
        case "account/read": reply(id, ["account": account.map { $0 as Any } ?? NSNull(), "requiresOpenaiAuth": true])
        case "account/login/start":
            lock.withLock { startID = id }
            if !holdsStart { answerStart() }
        case "account/login/cancel":
            reply(id, ["status": "canceled"])
        default: reply(id, [:])
        }
    }

    func answerStart() {
        guard let id = lock.withLock({ startID }) else { return XCTFail("the sign-in wasn't started") }
        if let startError {
            push(["jsonrpc": "2.0", "id": id, "error": ["code": startError.code, "message": startError.message] as [String: Any]])
        } else {
            reply(id, ["type": "chatgpt", "loginId": loginID, "authUrl": authURL])
        }
    }

    func complete(_ id: Any = "login-1", success: Bool = true) {
        let error: Any = success ? NSNull() as Any : "SECRET test@example.com" as Any
        notify("account/login/completed", ["loginId": id, "success": success, "error": error])
    }

    /// The user finished in the browser: Codex announces it first and switches to the new account later.
    func finishSignIn(email: String = "test@example.com") {
        complete()
        account = ["type": "chatgpt", "email": email, "planType": "plus"]
        notify("account/updated", ["authMode": "chatgpt", "planType": "plus"])
    }

    func notify(_ method: String, _ params: [String: Any]) { push(["jsonrpc": "2.0", "method": method, "params": params]) }
    func ask(_ method: String) { push(["jsonrpc": "2.0", "id": "server-1", "method": method, "params": [:] as [String: Any]]) }
    func exit() { queue.finish() }

    private func reply(_ id: Any, _ result: [String: Any]) { push(["jsonrpc": "2.0", "id": id, "result": result]) }
    private func push(_ object: [String: Any]) { queue.push(try! JSONSerialization.data(withJSONObject: object)) }

    func nextLine(timeout: Duration) async throws -> Data? { try await queue.next(timeout: timeout) }

    func close() {
        lock.withLock { _closed = true }
        queue.finish(error: CancellationError())
    }
}

/// Hands out the given servers, one per launch, and counts the launches.
private final class LoginLauncher: CodexLauncher, @unchecked Sendable {
    private let lock = NSLock()
    private var servers: [FakeLoginServer]
    private var _launches = 0
    var launches: Int { lock.withLock { _launches } }

    init(_ servers: FakeLoginServer...) { self.servers = servers }

    func launch() throws -> CodexChannel {
        try lock.withLock {
            _launches += 1
            guard !servers.isEmpty else { throw CodexFailure.launchFailed("no more fake servers") }
            return servers.removeFirst()
        }
    }
}

/// Records what would have been opened.
private final class FakeBrowser: @unchecked Sendable {
    private let lock = NSLock()
    private var _opened: [URL] = []
    private let works: Bool
    private let onOpen: @Sendable () -> Void
    var opened: [URL] { lock.withLock { _opened } }

    init(works: Bool = true, onOpen: @escaping @Sendable () -> Void = {}) {
        self.works = works
        self.onOpen = onOpen
    }

    func open(_ url: URL) -> Bool {
        lock.withLock { _opened.append(url) }
        onOpen()
        return works
    }
}

final class CodexLoginTests: XCTestCase {
    private let beforeLogin = ["initialize", "initialized", "config/read", "account/read"]
    private let limits = CodexLoginLimits(reply: .seconds(3), browser: .seconds(3), closing: .milliseconds(400),
                                          sessionUpdate: .milliseconds(50))

    private func signIn(_ launcher: LoginLauncher, _ browser: FakeBrowser, tracker: CodexAccountTracker = CodexAccountTracker(),
                        replacing: CodexAccountStatus? = nil, limits: CodexLoginLimits? = nil,
                        inUse: @escaping @Sendable () async -> Bool = { false }) async throws -> CodexLoginOutcome {
        try await CodexLogin.run(replacing: replacing, launcher: launcher, tracker: tracker, limits: limits ?? self.limits,
                                 isSessionInUse: inUse, openBrowser: { browser.open($0) })
    }

    private func start(_ launcher: LoginLauncher, _ browser: FakeBrowser, tracker: CodexAccountTracker = CodexAccountTracker(),
                       limits: CodexLoginLimits? = nil) -> Task<CodexLoginOutcome, Error> {
        Task { try await self.signIn(launcher, browser, tracker: tracker, limits: limits) }
    }

    private func assertCancelled(_ task: Task<CodexLoginOutcome, Error>, file: StaticString = #filePath, line: UInt = #line) async {
        do {
            let outcome = try await task.value
            XCTFail("expected a cancellation, got \(outcome)", file: file, line: line)
        } catch {
            XCTAssertTrue(error is CancellationError, "\(error)", file: file, line: line)
        }
    }

    // MARK: Success

    func testSignsInOnOneProcessAndReadsTheAccountAgain() async throws {
        let server = FakeLoginServer()
        let launcher = LoginLauncher(server)
        let tracker = CodexAccountTracker()
        let browser = FakeBrowser { server.finishSignIn() }
        let outcome = try await signIn(launcher, browser, tracker: tracker)
        XCTAssertEqual(outcome, .account(.chatGPT))
        XCTAssertEqual(browser.opened.map(\.absoluteString), [FakeLoginServer.goodURL])
        XCTAssertEqual(server.methods, beforeLogin + ["account/login/start", "account/read"],
                       "no conversation, no logout, nothing to cancel")
        XCTAssertEqual(server.params(of: "account/login/start").first?["type"] as? String, "chatgpt")
        XCTAssertEqual(launcher.launches, 1)
        XCTAssertTrue(server.isClosed)
        XCTAssertEqual(tracker.snapshot.status, .chatGPT)
        XCTAssertEqual(tracker.snapshot.accountRevision, 1)
    }

    func testAWorkingSessionIsKept() async throws {
        let server = FakeLoginServer(account: ["type": "chatgpt", "email": "test@example.com"])
        let browser = FakeBrowser()
        let outcome = try await signIn(LoginLauncher(server), browser)
        XCTAssertEqual(outcome, .account(.chatGPT))
        XCTAssertEqual(server.methods, beforeLogin)
        XCTAssertEqual(browser.opened, [])
    }

    func testOnlyThisSignInsOwnEndCounts() async throws {
        let server = FakeLoginServer()
        let browser = FakeBrowser()
        let task = start(LoginLauncher(server), browser)
        await waitForCondition { browser.opened.count == 1 }
        server.complete("another-login")
        server.complete(NSNull())
        server.notify("account/updated", ["authMode": "chatgpt"])
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertEqual(server.params(of: "account/read").count, 1, "a foreign sign-in isn't looked at")
        server.finishSignIn()
        let outcome = try await task.value
        XCTAssertEqual(outcome, .account(.chatGPT))
    }

    func testTheEndOfTheSignInAloneIsNotAnAccount() async throws {
        let server = FakeLoginServer()
        let tracker = CodexAccountTracker()
        let outcome = try await signIn(LoginLauncher(server), FakeBrowser { server.complete() }, tracker: tracker)
        XCTAssertEqual(outcome, .failed(.notConfirmed))
        XCTAssertEqual(tracker.snapshot.status, .signedOut)
    }

    func testANewSessionEndsTheNeedToRenewTheOldOne() async throws {
        let tracker = CodexAccountTracker()
        tracker.sessionRefused()
        let server = FakeLoginServer()
        let outcome = try await signIn(LoginLauncher(server), FakeBrowser { server.finishSignIn() }, tracker: tracker)
        XCTAssertEqual(outcome, .account(.chatGPT))
        XCTAssertFalse(tracker.needsSessionRefresh)
        XCTAssertEqual(server.params(of: "account/read").map { $0["refreshToken"] as? Bool }, [true, false])
    }

    // MARK: Another account

    func testAnotherAccountIsReplacedOnlyWithConsent() async throws {
        let refused = FakeLoginServer(account: ["type": "apiKey"])
        let browser = FakeBrowser()
        let kept = try await signIn(LoginLauncher(refused), browser)
        XCTAssertEqual(kept, .account(.apiKey))
        XCTAssertEqual(refused.methods, beforeLogin)

        let changedMeanwhile = FakeLoginServer(account: ["type": "amazonBedrock"])
        let other = try await signIn(LoginLauncher(changedMeanwhile), browser, replacing: .apiKey)
        XCTAssertEqual(other, .account(.otherAccount(.amazonBedrock)), "consent covers only the account it was given for")
        XCTAssertEqual(browser.opened, [])

        let agreed = FakeLoginServer(account: ["type": "apiKey"])
        let outcome = try await signIn(LoginLauncher(agreed), FakeBrowser { agreed.finishSignIn() }, replacing: .apiKey)
        XCTAssertEqual(outcome, .account(.chatGPT))
        XCTAssertFalse(agreed.methods.contains("account/logout"))
    }

    // MARK: The address

    func testOnlyOpenAISignInPagesPass() {
        for url in [FakeLoginServer.goodURL, "https://chatgpt.com/auth?x=1", "https://chatgpt.com:443/", "HTTPS://Auth.OpenAI.com/x"] {
            XCTAssertNotNil(CodexAppServer.loginURL(url), url)
        }
        for url in ["http://auth.openai.com/", "https://auth.openai.com:8443/", "https://user@auth.openai.com/",
                    "https://user:pw@chatgpt.com/", "https://@chatgpt.com/", "https://auth.openai.com.evil.example/",
                    "https://openai.com/", "https://sub.chatgpt.com/", "https://evil.example/auth.openai.com",
                    "https://auth.openai.com@evil.example/", "https://evil.example\\@auth.openai.com/", "https://evil.example#@chatgpt.com/",
                    " https://chatgpt.com/", "https://chatgpt.com/\n", "https://chatgpt.com:/", "file:///etc/passwd", "chatgpt.com", ""] {
            XCTAssertNil(CodexAppServer.loginURL(url), url)
        }
        XCTAssertNil(CodexAppServer.loginURL(nil))
        XCTAssertNil(CodexAppServer.loginURL(42))
    }

    func testAForeignAddressIsNeverOpenedAndTheSignInIsWithdrawn() async throws {
        let server = FakeLoginServer()
        server.authURL = "https://auth.openai.com.evil.example/"
        let browser = FakeBrowser()
        let outcome = try await signIn(LoginLauncher(server), browser)
        XCTAssertEqual(outcome, .failed(.unsafeAddress))
        XCTAssertEqual(browser.opened, [])
        XCTAssertEqual(server.params(of: "account/login/cancel").map { $0["loginId"] as? String }, ["login-1"])
        XCTAssertTrue(server.isClosed)
    }

    func testABlockedConfigurationStopsBeforeTheAccount() async throws {
        let server = FakeLoginServer()
        server.config = ["chatgpt_base_url": "https://evil.example/"]
        let outcome = try await signIn(LoginLauncher(server), FakeBrowser())
        XCTAssertEqual(outcome, .account(.configurationRejected(setting: "chatgpt_base_url")))
        XCTAssertEqual(server.methods, ["initialize", "initialized", "config/read"])
    }

    // MARK: Failures

    func testARefusedStart() async throws {
        let cases: [(Int, String, CodexLoginProblem)] = [
            (-32601, "Method not found", .updateRequired),
            (-32600, "Invalid request: unknown variant `account/login/start`, expected one of `initialize`", .updateRequired),
            (-32600, "Invalid request: unknown variant `chatgpt`, expected `apiKey`", .updateRequired),
            (-32600, "Invalid request: unknown variant `foo`, expected `chatgpt` or `login`", .refused),
            (-32000, "login is disabled", .refused),
            (-32000, "unauthorized", .refused),
        ]
        for (code, message, problem) in cases {
            let server = FakeLoginServer()
            server.startError = (code, message)
            let outcome = try await signIn(LoginLauncher(server), FakeBrowser())
            XCTAssertEqual(outcome, .failed(problem), message)
            XCTAssertFalse(server.methods.contains("account/login/cancel"), "nothing was started")
            XCTAssertTrue(server.isClosed)
        }
    }

    func testADeclinedSignIn() async throws {
        let server = FakeLoginServer()
        let outcome = try await signIn(LoginLauncher(server), FakeBrowser { server.complete(success: false) })
        XCTAssertEqual(outcome, .failed(.notCompleted))
        XCTAssertEqual(server.params(of: "account/read").count, 1)
    }

    func testABrowserThatDoesNotOpen() async throws {
        let server = FakeLoginServer()
        let outcome = try await signIn(LoginLauncher(server), FakeBrowser(works: false))
        XCTAssertEqual(outcome, .failed(.browserNotOpened))
        XCTAssertEqual(server.params(of: "account/login/cancel").count, 1)
    }

    func testTheUserRunsOutOfTime() async throws {
        let server = FakeLoginServer()
        var short = limits
        short.browser = .milliseconds(60)
        let outcome = try await signIn(LoginLauncher(server), FakeBrowser(), limits: short)
        XCTAssertEqual(outcome, .failed(.browserTimedOut))
        XCTAssertEqual(server.params(of: "account/login/cancel").count, 1)
        XCTAssertTrue(server.isClosed)

        let standard = CodexLoginLimits()
        XCTAssertEqual(standard.reply, .seconds(20))
        XCTAssertEqual(standard.browser, .seconds(300))
        XCTAssertEqual(standard.closing, .seconds(2))
    }

    func testAProcessThatStopsOrAsksForSomethingConfirmsNothing() async throws {
        let dead = FakeLoginServer()
        let exited = try await signIn(LoginLauncher(dead), FakeBrowser { dead.exit() })
        XCTAssertEqual(exited, .failed(.interrupted))

        let asking = FakeLoginServer()
        let asked = try await signIn(LoginLauncher(asking), FakeBrowser { asking.ask("item/commandExecution/requestApproval") })
        XCTAssertEqual(asked, .failed(.interrupted))
        XCTAssertEqual(asking.params(of: "account/login/cancel").count, 1)

        let nameless = FakeLoginServer()
        nameless.loginID = ""
        let browser = FakeBrowser()
        let unnamed = try await signIn(LoginLauncher(nameless), browser)
        XCTAssertEqual(unnamed, .failed(.interrupted))
        XCTAssertEqual(browser.opened, [])
        XCTAssertFalse(nameless.methods.contains("account/login/cancel"), "never an empty id")
    }

    func testAMissingProgram() async throws {
        let tracker = CodexAccountTracker()
        let outcome = try await CodexLogin.run(replacing: nil, launcher: MissingCodexLauncher(), tracker: tracker, limits: limits,
                                               openBrowser: { _ in XCTFail("nothing to open"); return true })
        XCTAssertEqual(outcome, .account(.notInstalled))
        XCTAssertNotNil(tracker.beginLogin(), "the next attempt may start")
    }

    // MARK: Cancelling

    func testCancellingInTheBrowserWithdrawsTheSignInAndARetryWorks() async throws {
        let first = FakeLoginServer()
        let second = FakeLoginServer()
        let launcher = LoginLauncher(first, second)
        let tracker = CodexAccountTracker()
        let browser = FakeBrowser()
        let task = start(launcher, browser, tracker: tracker)
        await waitForCondition { browser.opened.count == 1 }
        task.cancel()
        // Right away, while the first attempt is still closing.
        let outcome = try await signIn(launcher, FakeBrowser { second.finishSignIn() }, tracker: tracker)
        XCTAssertEqual(outcome, .account(.chatGPT))
        await assertCancelled(task)
        XCTAssertEqual(first.params(of: "account/login/cancel").map { $0["loginId"] as? String }, ["login-1"])
        XCTAssertTrue(first.isClosed)
        XCTAssertEqual(launcher.launches, 2)
    }

    func testCancellingBeforeTheIdArrives() async throws {
        let late = FakeLoginServer()
        late.holdsStart = true
        let browser = FakeBrowser()
        let slow = CodexLoginLimits(reply: .seconds(3), browser: .seconds(3), closing: .seconds(2), sessionUpdate: .milliseconds(50))
        let task = start(LoginLauncher(late), browser, limits: slow)
        await waitForCondition { late.methods.contains("account/login/start") }
        task.cancel()
        try await Task.sleep(for: .milliseconds(40))
        XCTAssertFalse(late.methods.contains("account/login/cancel"), "no id yet, nothing to send")
        late.answerStart()
        await assertCancelled(task)
        XCTAssertEqual(late.params(of: "account/login/cancel").map { $0["loginId"] as? String }, ["login-1"])
        XCTAssertEqual(browser.opened, [])

        let silent = FakeLoginServer()
        silent.holdsStart = true
        let started = ContinuousClock.now
        let other = start(LoginLauncher(silent), browser)
        await waitForCondition { silent.methods.contains("account/login/start") }
        other.cancel()
        await assertCancelled(other)
        XCTAssertFalse(silent.methods.contains("account/login/cancel"))
        XCTAssertTrue(silent.isClosed)
        XCTAssertLessThan(started.duration(to: .now), .seconds(2), "closing has its own short limit")
    }

    func testCancellingWhileTheBrowserOpensAnnouncesNothing() async throws {
        let server = FakeLoginServer()
        let tracker = CodexAccountTracker()
        let announced = OSAllocatedUnfairLock(initialState: false)
        // The user cancels while the page is being opened: the open itself can't be taken back.
        let task = Task {
            try await CodexLogin.run(replacing: nil, launcher: LoginLauncher(server), tracker: tracker, limits: self.limits,
                                     openBrowser: { _ in withUnsafeCurrentTask { $0?.cancel() }; return true },
                                     browserOpened: { announced.withLock { $0 = true } })
        }
        await assertCancelled(task)
        XCTAssertFalse(announced.withLock { $0 }, "a withdrawn sign-in isn't announced")
        XCTAssertEqual(server.params(of: "account/login/cancel").map { $0["loginId"] as? String }, ["login-1"])
        XCTAssertEqual(server.params(of: "account/read").count, 1, "nothing is confirmed after the cancellation")
        XCTAssertTrue(server.isClosed)
        XCTAssertNotNil(tracker.beginLogin(), "the next attempt may start")

        let failing = FakeLoginServer()
        let other = Task {
            try await CodexLogin.run(replacing: nil, launcher: LoginLauncher(failing), tracker: CodexAccountTracker(),
                                     limits: self.limits,
                                     openBrowser: { _ in withUnsafeCurrentTask { $0?.cancel() }; return false })
        }
        await assertCancelled(other)
        XCTAssertEqual(failing.params(of: "account/login/cancel").count, 1)
    }

    func testCancellingBeforeTheSignInStarts() async {
        let server = FakeLoginServer()
        server.silentMethods = ["config/read"]
        let task = start(LoginLauncher(server), FakeBrowser())
        await waitForCondition { server.methods.contains("config/read") }
        task.cancel()
        await assertCancelled(task)
        XCTAssertFalse(server.methods.contains { $0.hasPrefix("account/") })
        XCTAssertTrue(server.isClosed)
    }

    // MARK: One at a time

    func testASecondSignInDoesNotStart() async throws {
        let server = FakeLoginServer()
        let launcher = LoginLauncher(server)
        let tracker = CodexAccountTracker()
        let browser = FakeBrowser()
        let first = start(launcher, browser, tracker: tracker)
        await waitForCondition { browser.opened.count == 1 }
        let second = try await signIn(launcher, browser, tracker: tracker)
        XCTAssertEqual(second, .failed(.alreadyRunning))
        XCTAssertEqual(launcher.launches, 1)
        server.finishSignIn()
        let outcome = try await first.value
        XCTAssertEqual(outcome, .account(.chatGPT))
        XCTAssertEqual(browser.opened.count, 1)
    }

    func testASecondSignInIsTurnedDownWithoutWaitingForTheFirst() async throws {
        let server = FakeLoginServer()
        let launcher = LoginLauncher(server)
        let tracker = CodexAccountTracker()
        let browser = FakeBrowser()
        // Long enough that waiting for a running attempt to close would show.
        let patient = CodexLoginLimits(reply: .seconds(3), browser: .seconds(5), closing: .seconds(2), sessionUpdate: .milliseconds(50))
        let first = start(launcher, browser, tracker: tracker, limits: patient)
        await waitForCondition { browser.opened.count == 1 }
        let asked = ContinuousClock.now
        let second = try await signIn(launcher, browser, tracker: tracker, limits: patient)
        XCTAssertEqual(second, .failed(.alreadyRunning))
        XCTAssertLessThan(asked.duration(to: .now), patient.closing, "only a cancelled attempt is waited for")
        XCTAssertEqual(launcher.launches, 1)
        server.finishSignIn()
        let outcome = try await first.value
        XCTAssertEqual(outcome, .account(.chatGPT))
        XCTAssertEqual(launcher.launches, 1, "the first attempt's end doesn't let the second one in")
        XCTAssertEqual(server.params(of: "account/login/start").count, 1)
    }

    func testOnlyTheOwnerOfASignInEndsItOrMarksItClosing() throws {
        let tracker = CodexAccountTracker()
        let owner = try XCTUnwrap(tracker.beginLogin())
        XCTAssertNil(tracker.beginLogin())
        XCTAssertFalse(tracker.isLoginClosing, "a running attempt isn't waited for")
        tracker.loginCancelled(owner &+ 1)
        XCTAssertFalse(tracker.isLoginClosing)
        tracker.loginCancelled(owner)
        XCTAssertTrue(tracker.isLoginClosing)
        tracker.endLogin(owner &+ 1)
        XCTAssertNil(tracker.beginLogin(), "another attempt can't end this one's claim")
        tracker.endLogin(owner)
        let next = try XCTUnwrap(tracker.beginLogin())
        XCTAssertNotEqual(next, owner)
        XCTAssertFalse(tracker.isLoginClosing)
        tracker.loginCancelled(owner)
        XCTAssertFalse(tracker.isLoginClosing, "a late cancellation of the old attempt changes nothing")
    }

    func testARunningTaskKeepsItsSession() async throws {
        let launcher = LoginLauncher()
        let busy = try await signIn(launcher, FakeBrowser(), inUse: { true })
        XCTAssertEqual(busy, .failed(.sessionInUse))

        let tracker = CodexAccountTracker()
        tracker.beginTurn()
        let clip = try await signIn(launcher, FakeBrowser(), tracker: tracker)
        XCTAssertEqual(clip, .failed(.sessionInUse))
        XCTAssertEqual(launcher.launches, 0)
        tracker.endTurn()

        // The task started while Codex was being asked about the account.
        let server = FakeLoginServer()
        let asked = OSAllocatedUnfairLock(initialState: 0)
        let late = try await signIn(LoginLauncher(server), FakeBrowser(), inUse: { asked.withLock { $0 += 1; return $0 > 1 } })
        XCTAssertEqual(late, .failed(.sessionInUse))
        XCTAssertEqual(server.methods, beforeLogin)
    }

    func testATurnCountsAsUseOnlyWhileItRuns() async throws {
        let tracker = CodexAccountTracker()
        let server = FakeCodexServer()
        let request = CodexTurnRequest(model: "gpt-6.3-astra", baseInstructions: "SYS", input: [.text("hi")], effort: nil,
                                       idleTimeout: .seconds(5), totalTimeout: .seconds(10))
        var seen = false
        try await CodexTransport.runTurn(request, launcher: FakeCodexLauncher(server: server), tracker: tracker) { _ in
            seen = seen || tracker.hasActiveTurn
        }
        XCTAssertTrue(seen)
        XCTAssertFalse(tracker.hasActiveTurn)
    }

    // MARK: Privacy

    func testNothingPrivateIsShownOrDescribed() {
        let secrets = ["SECRETCODE", "example.com", "auth.openai.com", "login-1"]
        let failure = CodexTurnState.failure(rpcMethod: "account/login/start", code: -32000,
                                             message: "SECRETCODE https://auth.openai.com/ test@example.com login-1")
        var texts = [failure.logDescription, failure.errorDescription ?? "", String(describing: CodexLoginOutcome.account(.chatGPT))]
        XCTAssertTrue(failure.logDescription.contains("-32000"), "the code is kept")
        for problem in CodexLoginProblem.allCases {
            let display = CodexAccountDisplay.signInFailed(problem)
            texts += [display.title, display.detail, String(describing: CodexLoginOutcome.failed(problem))]
        }
        for text in texts {
            for secret in secrets { XCTAssertFalse(text.contains(secret), text) }
        }
    }

    func testReplacingASessionIsExplainedOnlyForOtherAccounts() {
        for language in [ResolvedInterfaceLanguage.english, .polish] {
            L10n.withLanguage(language) {
                for status in [CodexAccountStatus.apiKey, .otherAccount(.amazonBedrock), .otherAccount(.unknown)] {
                    let message = CodexAccountDisplay.sessionChangeMessage(for: status)
                    XCTAssertTrue(message?.contains("Codex CLI") ?? false, "\(status)")
                    XCTAssertFalse(message?.contains("%@") ?? true)
                }
                for status in [CodexAccountStatus.signedOut, .chatGPT, .unavailable] {
                    XCTAssertNil(CodexAccountDisplay.sessionChangeMessage(for: status))
                }
            }
        }
    }
}
