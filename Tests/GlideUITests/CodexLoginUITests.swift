import AppKit
import SwiftUI
import XCTest
import GlideCore
@testable import Glide

/// Signing in from the Codex row with a fake sign-in: no process, no account, no browser.
@MainActor
final class CodexLoginUITests: XCTestCase {
    /// Keeps every attempt waiting until the test answers it.
    private final class FakeSignIn: @unchecked Sendable {
        private let lock = NSLock()
        private var _replaced: [CodexAccountStatus?] = []
        private var _cancelled = 0
        private var waiting: [CheckedContinuation<CodexLoginOutcome, Error>] = []
        private var browserOpened: (@Sendable () -> Void)?

        var replaced: [CodexAccountStatus?] { lock.withLock { _replaced } }
        var pending: Int { lock.withLock { waiting.count } }
        var cancelled: Int { lock.withLock { _cancelled } }

        func run(_ replacing: CodexAccountStatus?, _ opened: @escaping @Sendable () -> Void) async throws -> CodexLoginOutcome {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    lock.withLock {
                        _replaced.append(replacing)
                        browserOpened = opened
                        waiting.append(continuation)
                    }
                }
            } onCancel: {
                lock.withLock { _cancelled += 1 }
            }
        }

        func openBrowser() {
            let opened = lock.withLock { browserOpened }
            opened?()
        }

        func answer(_ result: Result<CodexLoginOutcome, Error>) {
            guard let next = lock.withLock({ waiting.isEmpty ? nil : waiting.removeFirst() }) else {
                return XCTFail("no sign-in is waiting")
            }
            next.resume(with: result)
        }
    }

    /// The pages a fake browser was asked to open.
    @MainActor private final class OpenedPages {
        var urls: [URL] = []
    }

    override func tearDown() {
        L10n.setSelection(.system)
        super.tearDown()
    }

    private func makeModel(_ signIn: FakeSignIn, known: @escaping () -> CodexAccountStatus?,
                           inUse: @escaping @MainActor @Sendable () -> Bool = { false }) -> CodexAccountStatusModel {
        CodexAccountStatusModel(check: { _ in XCTFail("no check expected"); return .unavailable },
                                signIn: { replacing, _, opened in try await signIn.run(replacing, opened) },
                                isSessionInUse: inUse, knownStatus: known, checksAutomatically: false)
    }

    private func wait(_ what: String, file: StaticString = #filePath, line: UInt = #line, until condition: () -> Bool) async {
        for _ in 0..<400 {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("timed out: \(what)", file: file, line: line)
    }

    func testSigningInShowsEachStepAndReportsSuccessOnce() async {
        let signIn = FakeSignIn()
        let model = makeModel(signIn, known: { .signedOut })
        model.perform(.signIn)
        XCTAssertEqual(model.display, .signingIn(browserOpened: false))
        XCTAssertTrue(model.startedByUser)
        model.perform(.signIn)
        model.perform(.checkAgain)
        await wait("sign-in") { signIn.pending == 1 }
        XCTAssertEqual(signIn.replaced, [nil], "a second click starts nothing")
        signIn.openBrowser()
        await wait("browser") { model.display == .signingIn(browserOpened: true) }
        XCTAssertEqual(model.signInsCompleted, 0, "an open browser isn't a sign-in")
        signIn.answer(.success(.account(.chatGPT)))
        await wait("result") { model.display == .status(.chatGPT) }
        XCTAssertEqual(model.signInsCompleted, 1)
    }

    func testComingBackFromTheBrowserStartsNoCheck() async {
        let signIn = FakeSignIn()
        let model = CodexAccountStatusModel(check: { _ in .signedOut },
                                            signIn: { replacing, _, opened in try await signIn.run(replacing, opened) },
                                            knownStatus: { nil }, checksAutomatically: true)
        model.setInHierarchy(true)
        model.setWindowOpen(true)
        await wait("first check") { model.display == .status(.signedOut) }
        model.perform(.signIn)
        await wait("sign-in") { signIn.pending == 1 }
        signIn.openBrowser()
        await wait("browser") { model.display == .signingIn(browserOpened: true) }
        model.setWindowOpen(true)
        XCTAssertEqual(model.display, .signingIn(browserOpened: true))
        XCTAssertEqual(signIn.cancelled, 0)
        signIn.answer(.success(.account(.chatGPT)))
        await wait("result") { model.display == .status(.chatGPT) }
    }

    func testAnotherAccountNeedsAYesFirst() async {
        for account in [CodexAccountStatus.apiKey, .otherAccount(.googleCloud)] {
            let signIn = FakeSignIn()
            let model = makeModel(signIn, known: { account })
            model.perform(.signIn)
            XCTAssertEqual(model.accountToReplace, account)
            XCTAssertEqual(model.display, .status(account))
            model.keepAccount()
            XCTAssertNil(model.accountToReplace)
            XCTAssertEqual(signIn.replaced, [])

            model.perform(.signIn)
            model.signIn(replacing: account)
            XCTAssertNil(model.accountToReplace)
            await wait("sign-in") { signIn.pending == 1 }
            XCTAssertEqual(signIn.replaced, [account])
            signIn.answer(.success(.failed(.refused)))
            await wait("failure") { model.display == .signInFailed(.refused) }
            model.perform(.signIn)
            XCTAssertEqual(model.accountToReplace, account, "a retry asks again")
        }
    }

    func testCancellingClosingAndLeavingEndTheSignInAndIgnoreItsLateAnswer() async {
        let ways: [(CodexAccountStatusModel) -> Void] = [
            { $0.perform(.cancel) }, { $0.setWindowOpen(false) }, { $0.setInHierarchy(false) },
        ]
        for end in ways {
            let signIn = FakeSignIn()
            let model = makeModel(signIn, known: { .signedOut })
            model.setInHierarchy(true)
            model.setWindowOpen(true)
            model.perform(.signIn)
            await wait("sign-in") { signIn.pending == 1 }
            end(model)
            XCTAssertEqual(model.display, .status(.signedOut))
            XCTAssertFalse(model.startedByUser, "nothing to announce")
            await wait("cancelled") { signIn.cancelled == 1 }
            signIn.openBrowser()
            signIn.answer(.success(.account(.chatGPT)))
            try? await Task.sleep(for: .milliseconds(30))
            XCTAssertEqual(model.display, .status(.signedOut))
            XCTAssertEqual(model.signInsCompleted, 0)
        }
    }

    func testClosingTheWindowDropsTheQuestion() {
        let model = makeModel(FakeSignIn(), known: { .apiKey })
        model.setInHierarchy(true)
        model.setWindowOpen(true)
        model.perform(.signIn)
        model.setWindowOpen(false)
        XCTAssertNil(model.accountToReplace)
    }

    func testARunningTaskBlocksTheSignIn() {
        let signIn = FakeSignIn()
        let model = makeModel(signIn, known: { .signedOut }, inUse: { true })
        model.perform(.signIn)
        XCTAssertEqual(model.display, .signInFailed(.sessionInUse))
        XCTAssertEqual(signIn.replaced, [])
    }

    /// The browser opens on the main actor only for a sign-in that is still running when it gets there.
    func testTheBrowserOpensOnlyForASignInThatWasNotCancelled() async {
        let url = URL(string: "https://auth.openai.com/oauth/authorize")!
        let pages = OpenedPages()
        let open: @MainActor @Sendable (URL) -> Bool = { pages.urls.append($0); return true }

        // Cancelled while this test still holds the main actor, so before the task can start.
        let waiting = Task { @MainActor in await CodexAccountStatusModel.openBrowser(url, open: open) }
        waiting.cancel()
        let openedAfterWaiting = await waiting.value
        XCTAssertFalse(openedAfterWaiting)
        // Cancelled by the sign-in's own task on its way to the main actor.
        let openedOnTheWay = await Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            return await CodexAccountStatusModel.openBrowser(url, open: open)
        }.value
        XCTAssertFalse(openedOnTheWay)
        XCTAssertEqual(pages.urls, [], "a cancelled sign-in opens nothing")

        for answer in [true, false] {
            let opened = await CodexAccountStatusModel.openBrowser(url) { pages.urls.append($0); return answer }
            XCTAssertEqual(opened, answer, "the browser's own answer")
        }
        XCTAssertEqual(pages.urls, [url, url])
    }

    func testAFailureStaysUntilSomethingNewIsLearned() async {
        let signIn = FakeSignIn()
        var known = CodexAccountStatus.signedOut
        let model = makeModel(signIn, known: { known })
        model.perform(.signIn)
        await wait("sign-in") { signIn.pending == 1 }
        signIn.answer(.success(.failed(.browserTimedOut)))
        await wait("failure") { model.display == .signInFailed(.browserTimedOut) }
        NotificationCenter.default.post(name: CodexAccountTracker.didChange, object: nil)
        try? await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(model.display, .signInFailed(.browserTimedOut))
        known = .chatGPT
        NotificationCenter.default.post(name: CodexAccountTracker.didChange, object: nil)
        await wait("status") { model.display == .status(.chatGPT) }
        XCTAssertEqual(model.signInsCompleted, 0, "not this panel's sign-in")
    }

    func testWhatVoiceOverHears() {
        let browser = CodexAccountDisplay.signingIn(browserOpened: true)
        XCTAssertFalse(CodexAccountDisplay.signingIn(browserOpened: false).isWorthAnnouncing(after: .status(.signedOut)))
        XCTAssertTrue(browser.isWorthAnnouncing(after: .signingIn(browserOpened: false)))
        XCTAssertTrue(CodexAccountDisplay.status(.chatGPT).isWorthAnnouncing(after: browser))
        XCTAssertTrue(CodexAccountDisplay.signInFailed(.sessionInUse).isWorthAnnouncing(after: .status(.signedOut)))
        XCTAssertFalse(CodexAccountDisplay.status(.apiKey).isWorthAnnouncing(after: .status(.signedOut)))
    }

    func testEverySignInStateFitsBothPanelsInBothLanguages() async {
        for language in [InterfaceLanguage.english, .polish] {
            L10n.setSelection(language)
            for problem in CodexLoginProblem.allCases {
                let signIn = FakeSignIn()
                let model = makeModel(signIn, known: { .signedOut })
                model.perform(.signIn)
                assertFits(model, "\(language) preparing")
                await wait("sign-in") { signIn.pending == 1 }
                signIn.openBrowser()
                await wait("browser") { model.display == .signingIn(browserOpened: true) }
                assertFits(model, "\(language) browser")
                signIn.answer(.success(.failed(problem)))
                await wait("failure") { model.display == .signInFailed(problem) }
                assertFits(model, "\(language) \(problem)")
                XCTAssertNotNil(NSImage(systemSymbolName: model.display.symbol, accessibilityDescription: nil))
            }
            assertFits(makeModel(FakeSignIn(), known: { .chatGPT }), "\(language) list failed",
                       models: CodexModelList(problem: "The list could not be loaded because the server did not answer in time."))
        }
    }

    private func assertFits(_ model: CodexAccountStatusModel, _ what: String, models: CodexModelList = CodexModelList(),
                            file: StaticString = #filePath, line: UInt = #line) {
        for (compact, width) in [(false, 480.0), (false, 320.0), (true, 400.0), (true, 300.0)] {
            let view = CodexAccountStatusView(compact: compact, helpURL: URL(string: "https://example.com"), onUseOpenAIAPI: {},
                                              models: models, model: model)
            let size = NSHostingController(rootView: view).sizeThatFits(in: CGSize(width: width, height: 10_000))
            XCTAssertLessThanOrEqual(size.width, width + 0.5, "\(what) \(width)", file: file, line: line)
            XCTAssertGreaterThan(size.height, 40, "\(what) \(width)", file: file, line: line)
        }
    }
}
