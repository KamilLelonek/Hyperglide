import XCTest
@testable import GlideCore

/// Runs `OpenCodeSession` against `Fixtures/fake-opencode.py` with made-up sign-ins in a temporary folder.
@MainActor
final class OpenCodeSessionTests: XCTestCase {
    private static let fakeCLI = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .appendingPathComponent("Fixtures/fake-opencode.py").path

    private let image = Data([0xFF, 0xD8, 0xFF, 0x01])
    private var support: URL!
    private var session: OpenCodeSession!
    private var results: [TurnResult] = []

    private struct Sent: Decodable {
        let pid: Int32
        let account: String
        let session: String
        let conversation: String
    }

    private var signInFile: URL { support.appendingPathComponent("auth.json") }

    override func setUp() async throws {
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: Self.fakeCLI)
        support = FileManager.default.temporaryDirectory.appendingPathComponent("glide-opencode-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        results = []
        let config = ModelPreset.opencode.makeConfig(model: "some/model", systemPrompt: "S")
        XCTAssertTrue(config.sendsImages, "the image assertions need a model that gets images")
        let cli = Self.fakeCLI
        session = OpenCodeSession(configProvider: { config }, locate: { cli }, supportDirectory: support, signInFile: signInFile)
        session.eventHandler = { [unowned self] in if case let .result(result) = $0 { results.append(result) } }
    }

    override func tearDown() async throws {
        session.shutdown()
        session = nil
        try? FileManager.default.removeItem(at: support)
    }

    private func signIn(_ account: String) throws {
        try Data(account.utf8).write(to: signInFile, options: .atomic)
    }

    private func turn(_ text: String, image: Data? = nil) async throws -> Sent {
        let count = results.count
        try session.send(text: text, imageJPEG: image, priority: nil)
        await waitUntil(timeout: 15, "a result") { results.count > count }
        XCTAssertEqual(results.last?.isError, false, results.last?.text ?? "")
        let log = try String(contentsOf: support.appendingPathComponent("requests.jsonl"), encoding: .utf8)
        let sent = try log.split(separator: "\n").map { try JSONDecoder().decode(Sent.self, from: Data($0.utf8)) }
        XCTAssertEqual(sent.count, results.count)
        return try XCTUnwrap(sent.last)
    }

    func testANewConversationAfterAnotherSignInUsesThatAccountWithoutTheHistory() async throws {
        try signIn("account-A")
        let first = try await turn("SECRET-A", image: image)
        XCTAssertEqual(first.account, "account-A")
        XCTAssertTrue(first.conversation.contains(image.base64EncodedString()))

        try signIn("account-B")
        XCTAssertTrue(session.accountMayHaveChanged)
        try session.restart(config: nil)
        for text in ["hello B", "more B"] {
            let sent = try await turn(text)
            XCTAssertEqual(sent.account, "account-B", "not the account the old server had read")
            XCTAssertNotEqual(sent.pid, first.pid)
            XCTAssertFalse(sent.conversation.contains("SECRET-A"))
            XCTAssertFalse(sent.conversation.contains(image.base64EncodedString()))
            XCTAssertTrue(sent.conversation.contains("hello B"), "B's own conversation goes on")
        }
        XCTAssertFalse(session.accountMayHaveChanged)
    }

    func testSigningInForTheFirstTimeAndSigningOutCountAsChanges() async throws {
        let signedOut = try await turn("one")
        XCTAssertEqual(signedOut.account, "")
        XCTAssertFalse(session.accountMayHaveChanged, "no sign-ins is a known state")

        try signIn("account-A")
        try session.restart(config: nil)
        let signedIn = try await turn("two")
        XCTAssertEqual(signedIn.account, "account-A")

        try FileManager.default.removeItem(at: signInFile)
        try session.restart(config: nil)
        let signedOutAgain = try await turn("three")
        XCTAssertEqual(signedOutAgain.account, "")
    }

    func testSteadySignInsKeepTheHistoryBetweenTurnsAndTheServerBetweenConversations() async throws {
        try signIn("account-A")
        let first = try await turn("first")
        let second = try await turn("second")
        XCTAssertEqual(second.session, first.session)
        XCTAssertTrue(second.conversation.contains("first"))

        try session.restart(config: nil)
        let third = try await turn("third")
        XCTAssertEqual(third.pid, first.pid, "the warm server is kept")
        XCTAssertNotEqual(third.session, first.session)
        XCTAssertFalse(third.conversation.contains("first"))
    }

    /// OpenCode rewrites the file when it renews a token, which looks like another sign-in.
    func testARewrittenSignInFileNeverInterruptsAConversation() async throws {
        try signIn("account-A")
        let first = try await turn("first")
        try signIn("account-A")
        let second = try await turn("second")
        XCTAssertEqual(second.session, first.session)
        XCTAssertTrue(second.conversation.contains("first"))
    }

    // MARK: The mark

    func testTheMarkNeedsNoAccessToTheContent() throws {
        XCTAssertEqual(OpenCodeSignInMark(file: signInFile), .absent)
        try signIn("account-A")
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: signInFile.path)
        let mark = OpenCodeSignInMark(file: signInFile)
        XCTAssertNotEqual(mark, .unknown)
        XCTAssertTrue(mark.isSame(as: OpenCodeSignInMark(file: signInFile)))
        XCTAssertFalse("\(mark)".contains("account-A"))
        try signIn("account-B")
        XCTAssertFalse(mark.isSame(as: OpenCodeSignInMark(file: signInFile)), "same size, another file")
    }

    func testAnUnknownMarkNeverCountsAsTheSameAccount() {
        XCTAssertFalse(OpenCodeSignInMark.unknown.isSame(as: .unknown))
        XCTAssertTrue(OpenCodeSignInMark.absent.isSame(as: .absent))
    }

    func testTheSignInFileFollowsOpenCodesDataFolder() {
        XCTAssertEqual(OpenCodeCLI.signInFile(environment: ["HOME": "/Users/x"]).path, "/Users/x/.local/share/opencode/auth.json")
        XCTAssertEqual(OpenCodeCLI.signInFile(environment: ["HOME": "/Users/x", "XDG_DATA_HOME": "/data"]).path, "/data/opencode/auth.json")
    }
}
