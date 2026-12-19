import XCTest
@testable import GlideCore

final class ClaudeCLITests: XCTestCase {

    private var tempDir: URL!

    override func setUpWithError() throws {
        L10n.setSelection(.english)
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("glide-cli-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
        L10n.setSelection(.system)
    }

    private func makeFile(_ relative: String, executable: Bool) throws -> String {
        let url = tempDir.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\necho hi\n".utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: executable ? 0o755 : 0o644], ofItemAtPath: url.path)
        return url.path
    }

    // MARK: Locating

    func testOverrideWinsWhenExecutable() throws {
        let path = try makeFile("bin/claude", executable: true)
        XCTAssertEqual(ClaudeCLI.locate(override: path), path)
        XCTAssertEqual(ClaudeCLI.locate(override: "  \(path)\n"), path)
    }

    func testResolveOffTheMainThread() async throws {
        let path = try makeFile("bin/claude", executable: true)
        let resolved = await ClaudeCLI.resolve(override: path)
        XCTAssertEqual(resolved, path)
        let onMain = await MainActor.run { ClaudeCLI.locate(override: path) }
        XCTAssertEqual(onMain, path)
    }

    func testUnusableOverrideFallsBackToAutoDetection() throws {
        let notExecutable = try makeFile("bin/claude", executable: false)
        let auto = ClaudeCLI.locate(override: "")
        XCTAssertEqual(ClaudeCLI.locate(override: notExecutable), auto)
        XCTAssertEqual(ClaudeCLI.locate(override: tempDir.path), auto, "a directory is not an executable")
        XCTAssertEqual(ClaudeCLI.locate(override: "~/definitely/not/here/claude"), auto)
    }

    func testCandidateOrderAndNVMNewestFirst() throws {
        let home = tempDir.path
        for version in ["v9.11.2", "v20.11.1", "v18.19.0", "v20.2.0"] {
            _ = try makeFile(".nvm/versions/node/\(version)/bin/claude", executable: true)
        }
        let candidates = ClaudeCLI.candidatePaths(home: home)
        XCTAssertEqual(Array(candidates.prefix(6)), [
            "\(home)/.local/bin/claude", "\(home)/.claude/local/claude", "/opt/homebrew/bin/claude",
            "/usr/local/bin/claude", "\(home)/.npm-global/bin/claude", "\(home)/.bun/bin/claude",
        ])
        XCTAssertEqual(Array(candidates.dropFirst(6)), [
            "\(home)/.nvm/versions/node/v20.11.1/bin/claude", "\(home)/.nvm/versions/node/v20.2.0/bin/claude",
            "\(home)/.nvm/versions/node/v18.19.0/bin/claude", "\(home)/.nvm/versions/node/v9.11.2/bin/claude",
        ])
        XCTAssertEqual(ClaudeCLI.versionComponents("v20.11.1"), [20, 11, 1])
        XCTAssertEqual(ClaudeCLI.versionComponents("21.0.0-nightly"), [21, 0, 0])
    }

    func testMakeLaunchConfig() throws {
        let path = try makeFile("bin/claude", executable: true)
        let settings = AgentSettings(model: "sonnet", effort: "medium", customInstructions: "Be brief", claudePath: path)
        let config = try XCTUnwrap(ClaudeCLI.makeLaunchConfig(settings: settings, workingDirectory: { "/tmp/ws" }))
        XCTAssertEqual(config.executablePath, path)
        XCTAssertEqual(config.model, "sonnet")
        XCTAssertEqual(config.effort, "medium")
        XCTAssertEqual(config.workingDirectory, "/tmp/ws")
        XCTAssertEqual(config.systemPrompt, SystemPrompt.build(customInstructions: "Be brief"))

        let blank = AgentSettings(model: " ", effort: "", claudePath: path)
        let fallback = try XCTUnwrap(ClaudeCLI.makeLaunchConfig(settings: blank, workingDirectory: { "/tmp/ws" }))
        XCTAssertEqual(fallback.model, "haiku")
        XCTAssertEqual(fallback.effort, "low")
    }

    // MARK: Status interpretation

    private func output(_ stdout: String, status: Int32 = 0, stderr: String = "", timedOut: Bool = false) -> ClaudeProcessOutput {
        ClaudeProcessOutput(status: status, stdout: stdout, stderr: stderr, timedOut: timedOut)
    }

    func testParseVersion() {
        XCTAssertEqual(ClaudeCLI.parseVersion("2.1.337 (Claude Code)\n"), "2.1.337")
        XCTAssertEqual(ClaudeCLI.parseVersion("\nclaude version v2\n"), "claude version v2")
        XCTAssertNil(ClaudeCLI.parseVersion("  \n"))
    }

    func testNotLoggedInJSON() {
        let auth = output(#"{"loggedIn": false, "authMethod": "none", "apiProvider": "firstParty"}"#, status: 1)
        let status = ClaudeCLI.interpretStatus(path: "/c", version: output("2.1.337 (Claude Code)"), auth: auth, hasAPIKey: false)
        XCTAssertEqual(status.cliPath, "/c")
        XCTAssertEqual(status.version, "2.1.337")
        XCTAssertFalse(status.loggedIn)
        XCTAssertEqual(status.authMethod, "none")
        XCTAssertEqual(status.detail, "Claude Code isn't signed in. Run claude in Terminal once and sign in there.")
        XCTAssertTrue(status.isInstalled)
    }

    func testSavedLoginCountsAsSignedInWhenAuthStatusCantSeeIt() {
        let auth = output(#"{"loggedIn": false, "authMethod": "none", "apiProvider": "firstParty"}"#, status: 1)
        let status = ClaudeCLI.interpretStatus(path: "/c", version: output("2.1.337"), auth: auth,
                                               hasAPIKey: false, hasSavedLogin: true)
        XCTAssertTrue(status.loggedIn)
        XCTAssertEqual(status.authMethod, "claude.ai")
        XCTAssertEqual(status.detail, "Using your Claude Code sign-in")
    }

    func testAPIKeyCountsAsSignedIn() {
        let auth = output(#"{"loggedIn": false, "authMethod": "none", "apiProvider": "firstParty"}"#)
        let status = ClaudeCLI.interpretStatus(path: "/c", version: output("2.1.337"), auth: auth, hasAPIKey: true)
        XCTAssertTrue(status.loggedIn)
        XCTAssertEqual(status.authMethod, "api_key")
        XCTAssertEqual(status.detail, "Using an Anthropic API key")
    }

    func testLoggedInWithNoiseAroundJSON() {
        let auth = output("Warning: update available\n{\"loggedIn\": true, \"authMethod\": \"claude.ai\", \"email\": \"x\"}\n")
        let status = ClaudeCLI.interpretStatus(path: "/c", version: output("2.1.337"), auth: auth, hasAPIKey: false)
        XCTAssertTrue(status.loggedIn)
        XCTAssertEqual(status.authMethod, "claude.ai")
        XCTAssertEqual(status.detail, "Signed in with claude.ai")
    }

    func testThirdPartyProvider() {
        let auth = output(#"{"loggedIn": true, "authMethod": "aws", "apiProvider": "bedrock"}"#)
        let status = ClaudeCLI.interpretStatus(path: "/c", version: nil, auth: auth, hasAPIKey: false)
        XCTAssertEqual(status.detail, "Using Amazon Bedrock")
    }

    func testPlainTextAndGarbage() {
        XCTAssertEqual(ClaudeCLI.parseAuthStatus(stdout: "Not logged in. Run claude auth login.", stderr: ""),
                       ClaudeCLI.AuthInfo(loggedIn: false))
        XCTAssertEqual(ClaudeCLI.parseAuthStatus(stdout: "", stderr: "Logged in as someone"),
                       ClaudeCLI.AuthInfo(loggedIn: true))
        XCTAssertNil(ClaudeCLI.parseAuthStatus(stdout: "¯\\_(ツ)_/¯", stderr: ""))
        let status = ClaudeCLI.interpretStatus(path: "/c", version: output("2.1.337"), auth: output("???"), hasAPIKey: false)
        XCTAssertFalse(status.loggedIn)
        XCTAssertTrue(status.detail?.hasPrefix("Couldn't check the sign-in status") == true)
    }

    func testTimeoutsAndBrokenBinary() {
        let timedOut = ClaudeCLI.interpretStatus(path: "/c", version: output("2.1.337"),
                                                 auth: output("", status: -1, timedOut: true), hasAPIKey: false)
        XCTAssertFalse(timedOut.loggedIn)
        XCTAssertEqual(timedOut.detail, "Couldn't check the sign-in status (claude auth status timed out).")
        let broken = ClaudeCLI.interpretStatus(path: "/c", version: nil, auth: nil, hasAPIKey: false)
        XCTAssertNil(broken.version)
        XCTAssertEqual(broken.detail, "Found Claude Code at /c, but it didn't run. Try reinstalling it.")
    }

    // MARK: Process runner

    func testRunnerCapturesOutputAndStatus() throws {
        let result = try XCTUnwrap(ClaudeProcessRunner.run("/bin/sh", ["-c", "echo out; echo err >&2; exit 4"], timeout: 5))
        XCTAssertEqual(result.stdout, "out\n")
        XCTAssertEqual(result.stderr, "err\n")
        XCTAssertEqual(result.status, 4)
        XCTAssertFalse(result.timedOut)
    }

    func testRunnerTimesOut() throws {
        let started = Date()
        let result = try XCTUnwrap(ClaudeProcessRunner.run("/bin/sleep", ["10"], timeout: 0.2))
        XCTAssertTrue(result.timedOut)
        XCTAssertLessThan(Date().timeIntervalSince(started), 2)
    }

    func testRunnerReportsUnlaunchableExecutable() {
        XCTAssertNil(ClaudeProcessRunner.run(tempDir.appendingPathComponent("missing").path, [], timeout: 1))
    }

    // MARK: Startup & substituted filesystem

    func testStartupWithKnownPathStartsPrewarmWithZeroSubprocessesBeforeStatus() async {
        let fakeHome = "/fake-home"
        let knownBinary = "\(fakeHome)/.local/bin/claude"
        let events = RecordedEvents()
        let locator = ClaudeCLI.Locator(environment: makeFakeEnvironment(
            home: fakeHome,
            executables: [knownBinary],
            onProcess: { exe, args in
                events.append("process:\(exe) \(args.joined(separator: " "))")
                if args == ["--version"] { return ClaudeProcessOutput(status: 0, stdout: "2.1.0", stderr: "", timedOut: false) }
                if args == ["auth", "status"] {
                    return ClaudeProcessOutput(status: 0, stdout: #"{"loggedIn":true,"authMethod":"claude.ai"}"#, stderr: "", timedOut: false)
                }
                return nil
            }
        ))

        let coordinator = await MainActor.run {
            ClaudeStartupCoordinator(
                locator: locator,
                prewarm: { events.append("prewarm") },
                onStatus: { status in events.append("status:\(status.isInstalled):\(status.loggedIn)") }
            )
        }

        await MainActor.run {
            coordinator.launch(usesClaudeCode: true, override: "")
        }
        // Prewarm ran synchronously before any async status task.
        XCTAssertEqual(events.snapshot(), ["prewarm"])

        await coordinator.waitForStatusForTesting()
        let recorded = events.snapshot()
        XCTAssertEqual(recorded.first, "prewarm")
        XCTAssertFalse(recorded.contains { $0.contains("zsh") }, "well-known path must never spawn login shell")
        XCTAssertTrue(recorded.contains { $0.hasPrefix("status:true:true") })
    }

    func testStartupWithoutKnownPathFallsBackToLoginShellOnceAndKeepsMissingError() async throws {
        let fakeHome = "/fake-home"
        let customBinary = "/opt/custom/bin/claude"

        // 1) Found via login shell fallback: runs zsh once, prewarms immediately, then checks status.
        do {
            let events = RecordedEvents()
            let locator = ClaudeCLI.Locator(environment: makeFakeEnvironment(
                home: fakeHome,
                executables: [customBinary],
                onProcess: { exe, args in
                    events.append("process:\(exe) \(args.joined(separator: " "))")
                    if exe == "/bin/zsh" { return ClaudeProcessOutput(status: 0, stdout: "\(customBinary)\n", stderr: "", timedOut: false) }
                    if args == ["--version"] { return ClaudeProcessOutput(status: 0, stdout: "2.1.0", stderr: "", timedOut: false) }
                    if args == ["auth", "status"] {
                        return ClaudeProcessOutput(status: 0, stdout: #"{"loggedIn":true,"authMethod":"claude.ai"}"#, stderr: "", timedOut: false)
                    }
                    return nil
                }
            ))
            let coordinator = await MainActor.run {
                ClaudeStartupCoordinator(
                    locator: locator,
                    prewarm: { events.append("prewarm") },
                    onStatus: { status in events.append("status:\(status.isInstalled):\(status.loggedIn)") }
                )
            }
            await MainActor.run {
                coordinator.launch(usesClaudeCode: true, override: "")
            }
            await coordinator.waitForStatusForTesting()
            let recorded = events.snapshot()
            XCTAssertEqual(recorded.filter { $0.contains("zsh") }.count, 1)
            let zshIndex = try XCTUnwrap(recorded.firstIndex { $0.contains("zsh") })
            let prewarmIndex = try XCTUnwrap(recorded.firstIndex(of: "prewarm"))
            let versionIndex = try XCTUnwrap(recorded.firstIndex { $0.contains("--version") })
            XCTAssertLessThan(zshIndex, prewarmIndex)
            XCTAssertLessThan(prewarmIndex, versionIndex, "status checks must not run before prewarm")
        }

        // 2) Missing everywhere: login shell runs once, prewarm never runs, missing error is unchanged.
        do {
            let events = RecordedEvents()
            let captured = RecordedValue<ClaudeStatus>()
            let locator = ClaudeCLI.Locator(environment: makeFakeEnvironment(
                home: fakeHome,
                executables: [],
                onProcess: { exe, args in
                    events.append("process:\(exe) \(args.joined(separator: " "))")
                    return ClaudeProcessOutput(status: 1, stdout: "", stderr: "", timedOut: false)
                }
            ))
            let coordinator = await MainActor.run {
                ClaudeStartupCoordinator(
                    locator: locator,
                    prewarm: { events.append("prewarm") },
                    onStatus: { status in captured.set(status) }
                )
            }
            await MainActor.run {
                coordinator.launch(usesClaudeCode: true, override: "")
            }
            await coordinator.waitForStatusForTesting()
            let recorded = events.snapshot()
            XCTAssertEqual(recorded.filter { $0.contains("zsh") }.count, 1, "missed shell lookup must be cached across status check")
            XCTAssertFalse(recorded.contains("prewarm"))
            let lastStatus = captured.get()
            XCTAssertEqual(lastStatus?.isInstalled, false)
            XCTAssertEqual(lastStatus?.detail, "Claude Code isn't installed. Install it, then run claude auth login in Terminal.")
        }
    }

    func testDataDirectoryInjectionAndFakeEnvironmentIsolation() throws {
        let workspaceBase = tempDir.appendingPathComponent("support-base", isDirectory: true)
        let workspace = ClaudeCLI.workspaceDirectory(in: workspaceBase)
        XCTAssertEqual(workspace, workspaceBase.appendingPathComponent("Hyperglide/workspace", isDirectory: true))
        XCTAssertFalse(FileManager.default.fileExists(atPath: workspace.path))

        let createdPath = ClaudeCLI.defaultWorkingDirectory(in: workspace)
        XCTAssertEqual(createdPath, workspace.path)
        XCTAssertTrue(FileManager.default.fileExists(atPath: workspace.path))
        XCTAssertFalse(createdPath.contains("/Library/Application Support/Hyperglide"))

        let openCodeBase = tempDir.appendingPathComponent("opencode-base", isDirectory: true)
        let openCodeSupport = OpenCodeCLI.supportDirectory(in: openCodeBase)
        XCTAssertEqual(openCodeSupport, openCodeBase.appendingPathComponent("Hyperglide/OpenCode", isDirectory: true))
        XCTAssertFalse(openCodeSupport.path.contains("/Library/Application Support/Hyperglide"))

        let fakeEnv = makeFakeEnvironment(home: tempDir.path, executables: [], onProcess: { _, _ in nil })
        let fakeCwd = fakeEnv.workingDirectory()
        let tempRoot = URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath().path
        let resolvedCwd = URL(fileURLWithPath: fakeCwd).resolvingSymlinksInPath().path
        XCTAssertTrue(resolvedCwd.hasPrefix(tempRoot), "Test working directory must stay inside temporary directory: \(fakeCwd)")
        XCTAssertFalse(fakeCwd.contains("/Library/Application Support/Hyperglide"))
        XCTAssertFalse(fakeCwd.contains("/Library/Caches/Hyperglide"))
    }

    private func makeFakeEnvironment(
        home: String,
        executables: Set<String>,
        onProcess: @escaping @Sendable (_ exe: String, _ args: [String]) -> ClaudeProcessOutput?
    ) -> ClaudeCLI.Environment {
        let workspace = tempDir.appendingPathComponent("workspace", isDirectory: true).path
        return ClaudeCLI.Environment(
            homeDirectory: { home },
            directoryContents: { _ in nil },
            isExecutableFile: { executables.contains($0) },
            fileExists: { _ in false },
            fileData: { _ in nil },
            processEnvironment: { ["HOME": home, "PATH": "/usr/bin:/bin"] },
            workingDirectory: { workspace },
            runProcess: { exe, args, _, _, _ in onProcess(exe, args) },
            isMainThread: { Thread.isMainThread },
            now: { Date() }
        )
    }
}

private final class RecordedEvents: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String] = []

    func append(_ event: String) {
        lock.withLock { items.append(event) }
    }

    func snapshot() -> [String] {
        lock.withLock { items }
    }
}

private final class RecordedValue<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T?

    func set(_ newValue: T) { lock.withLock { value = newValue } }
    func get() -> T? { lock.withLock { value } }
}
