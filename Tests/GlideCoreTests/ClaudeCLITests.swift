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

    /// The launch config always uses the single unified prompt (with user preferences) and keeps built-in tools off.
    func testMakeLaunchConfigUsesUnifiedPromptWithoutBuiltInTools() throws {
        let path = try makeFile("bin/claude", executable: true)
        let config = try XCTUnwrap(ClaudeCLI.makeLaunchConfig(
            settings: AgentSettings(model: "sonnet", effort: "medium", customInstructions: "Be brief", claudePath: path),
            workingDirectory: { "/tmp/ws" }))

        XCTAssertEqual(config.systemPrompt, SystemPrompt.build(customInstructions: "Be brief"))
        XCTAssertTrue(config.systemPrompt.contains("click #"))
        XCTAssertTrue(config.systemPrompt.contains("Never claim or invent access to files"))
        XCTAssertTrue(config.systemPrompt.hasSuffix("Be brief"))
        let args = config.arguments()
        guard let toolsIndex = args.firstIndex(of: "--tools"), toolsIndex + 1 < args.count else {
            return XCTFail("missing --tools flag")
        }
        XCTAssertEqual(args[toolsIndex + 1], "")
    }

    // MARK: Status interpretation

    private func output(_ stdout: String, status: Int32 = 0, stderr: String = "", timedOut: Bool = false) -> ClaudeProcessOutput {
        ClaudeProcessOutput(status: status, stdout: stdout, stderr: stderr, timedOut: timedOut)
    }

    func testParseVersion() {
        XCTAssertEqual(ClaudeCLI.parseVersion("2.1.337 (Claude Code)\n"), "2.1.337")
        XCTAssertEqual(ClaudeCLI.parseVersion("\nclaude version v2\n"), "claude version v2")
        XCTAssertNil(ClaudeCLI.parseVersion("  \n"))

        // A choice the user makes needs a Claude Code version number, and nothing else.
        for (stdout, number) in [("2.1.337 (Claude Code)\n", "2.1.337"), ("2.1.337", "2.1.337"), ("  2.1.0\r\n", "2.1.0"),
                                 ("2.1.337-beta.1 (Claude Code)", "2.1.337-beta.1")] {
            XCTAssertEqual(ClaudeCLI.confirmedVersion(output(stdout)), number, stdout)
        }
        for stdout in ["", " \n", "¯\\_(ツ)_/¯", "claude version v2", "Claude Code 2.1.337", "2.1", "2.1.337.4",
                       "2.1.337 extra", "2.1.337 (Something Else)", "2.1.337\nWarning: update available",
                       "Error: 2.1.337", "2.1.x", "2.1.337-", "-2.1.337"] {
            XCTAssertNil(ClaudeCLI.confirmedVersion(output(stdout)), stdout)
        }
        XCTAssertNil(ClaudeCLI.confirmedVersion(nil))
        XCTAssertNil(ClaudeCLI.confirmedVersion(output("2.1.337", status: 1)))
        XCTAssertNil(ClaudeCLI.confirmedVersion(output("2.1.337", timedOut: true)))
        XCTAssertNil(ClaudeCLI.confirmedVersion(ClaudeProcessOutput(status: 0, stdout: "2.1.337", stderr: "", timedOut: false,
                                                                    cancelled: true)), "stopped, even with status 0")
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

    func testAConfirmedSessionNeedsAWorkingBinaryAndAnAuthStatusSayingSo() {
        let signedIn = output(#"{"loggedIn": true, "authMethod": "claude.ai"}"#)
        let signedOut = ClaudeCLI.interpretStatus(path: "/c", version: output("2.1.337"),
                                                  auth: output(#"{"loggedIn": false, "authMethod": "none"}"#, status: 1),
                                                  hasAPIKey: true, hasSavedLogin: true, requireConfirmedSession: true)
        XCTAssertFalse(signedOut.loggedIn, "a stored sign-in or a key in the environment confirms nothing")
        XCTAssertEqual(signedOut.detail, "Claude Code isn't signed in. Run claude in Terminal once and sign in there.")
        let silent = ClaudeCLI.interpretStatus(path: "/c", version: output("2.1.337"), auth: output("", status: -1, timedOut: true),
                                               hasAPIKey: true, hasSavedLogin: true, requireConfirmedSession: true)
        XCTAssertFalse(silent.loggedIn)
        XCTAssertEqual(silent.detail, "Couldn't check the sign-in status (claude auth status timed out).")
        for version in [nil, output("", status: 1), output("", status: -1, timedOut: true)] {
            let broken = ClaudeCLI.interpretStatus(path: "/c", version: version, auth: signedIn, hasAPIKey: false,
                                                   requireConfirmedSession: true)
            XCTAssertFalse(broken.loggedIn, "a binary that doesn't run")
            XCTAssertEqual(broken.detail, "Found Claude Code at /c, but it didn't run. Try reinstalling it.")
        }
        let confirmed = ClaudeCLI.interpretStatus(path: "/c", version: output("2.1.337"), auth: signedIn, hasAPIKey: false,
                                                  requireConfirmedSession: true)
        XCTAssertTrue(confirmed.loggedIn)
        XCTAssertEqual(confirmed.detail, "Signed in with claude.ai")

        // Words of a failed or stopped auth status confirm nothing, and nothing of them is shown.
        let failures = [output(#"{"loggedIn": true, "authMethod": "claude.ai"}"#, status: 1),
                        output("", status: 2, stderr: "Error: refresh failed, still signed in as someone"),
                        ClaudeProcessOutput(status: -1, stdout: #"{"loggedIn": true}"#, stderr: "", timedOut: false, cancelled: true)]
        for auth in failures {
            let refused = ClaudeCLI.interpretStatus(path: "/c", version: output("2.1.337"), auth: auth, hasAPIKey: false,
                                                    requireConfirmedSession: true)
            XCTAssertFalse(refused.loggedIn, "\(auth)")
            XCTAssertNil(refused.authMethod)
            XCTAssertEqual(refused.detail, "Couldn't check the sign-in status. Run claude auth login in Terminal if Hyperglide can't reach Claude.")
        }
        let everyday = ClaudeCLI.interpretStatus(path: "/c", version: output("2.1.337"), auth: failures[0], hasAPIKey: false)
        XCTAssertTrue(everyday.loggedIn, "the saved configuration's check stays as lenient as it was")

        // A file that isn't Claude Code: its --version says nothing, something else or another program's words.
        for version in [output(""), output("hello"), output("Python 3.12.1"), output("2.1.337\nlogged in")] {
            let foreign = ClaudeCLI.interpretStatus(path: "/c", version: version, auth: signedIn, hasAPIKey: false,
                                                    requireConfirmedSession: true)
            XCTAssertFalse(foreign.loggedIn, "\(version)")
            XCTAssertNil(foreign.version)
            XCTAssertEqual(foreign.detail, "Found Claude Code at /c, but it didn't run. Try reinstalling it.")
        }
        // Only JSON on stdout saying "loggedIn": true, from an auth status that ended normally, confirms a session.
        let unclear = [output("You are not currently signed in"), output("Logged in as someone"),
                       output("", stderr: "Error: you are not currently signed in"),
                       output("Warning: update available\n{\"loggedIn\": true, \"authMethod\": \"claude.ai\"}"),
                       output(#"{"loggedIn": "true"}"#), output(#"{"loggedIn": 1}"#), output(#"{"authMethod": "claude.ai"}"#)]
        for auth in unclear {
            let refused = ClaudeCLI.interpretStatus(path: "/c", version: output("2.1.337 (Claude Code)"), auth: auth,
                                                    hasAPIKey: true, hasSavedLogin: true, requireConfirmedSession: true)
            XCTAssertFalse(refused.loggedIn, "\(auth)")
            XCTAssertNil(refused.authMethod)
            XCTAssertEqual(refused.version, "2.1.337")
        }
        XCTAssertTrue(ClaudeCLI.interpretStatus(path: "/c", version: output("2.1.337"), auth: output(" {\"loggedIn\": true}\n"),
                                                hasAPIKey: false, requireConfirmedSession: true).loggedIn, "blanks around the JSON")

        let unknown = ClaudeCLI.interpretStatus(path: "/c", version: output("2.1.337"),
                                                auth: output(#"{"loggedIn": true, "authMethod": "x-made-up", "apiProvider": "x-cloud"}"#),
                                                hasAPIKey: false, requireConfirmedSession: true)
        XCTAssertTrue(unknown.loggedIn)
        XCTAssertEqual(unknown.detail, "Signed in", "names the CLI made up aren't shown")
        XCTAssertEqual(ClaudeCLI.describeSignIn(method: "x-made-up", provider: nil), "Signed in (x-made-up)", "as before elsewhere")
    }

    func testAnExactPathIsCheckedAsGivenWhileEverydayChecksKeepTheirFallbacks() async {
        let home = "/fake-home"
        let wellKnown = "\(home)/.local/bin/claude"
        let chosen = "/opt/chosen/claude"
        let events = RecordedEvents()
        let locator = ClaudeCLI.Locator(environment: makeFakeEnvironment(
            home: home, executables: [wellKnown, chosen], credentialsFile: true,
            onProcess: { exe, args in
                events.append("\(exe) \(args.joined(separator: " "))")
                if args == ["--version"] { return ClaudeProcessOutput(status: 0, stdout: "2.1.0", stderr: "", timedOut: false) }
                if args == ["auth", "status"] {
                    return ClaudeProcessOutput(status: 1, stdout: #"{"loggedIn":false,"authMethod":"none"}"#, stderr: "", timedOut: false)
                }
                return ClaudeProcessOutput(status: 0, stdout: "", stderr: "", timedOut: false)
            }))

        let wrong = await locator.status(override: "/opt/missing/claude", exactPath: true)
        XCTAssertFalse(wrong.isInstalled, "another install doesn't stand in for the chosen path")
        XCTAssertFalse(wrong.loggedIn)
        XCTAssertEqual(wrong.detail, "Claude Code isn't installed. Install it, then run claude auth login in Terminal.")
        XCTAssertEqual(events.snapshot(), [], "nothing was run")

        let everyday = await locator.status(override: "/opt/missing/claude")
        XCTAssertEqual(everyday.cliPath, wellKnown, "the saved configuration keeps its fallback")
        XCTAssertTrue(everyday.loggedIn, "and its stored sign-in")

        let before = events.snapshot().count
        let exact = await locator.status(override: chosen, exactPath: true)
        XCTAssertEqual(exact.cliPath, chosen)
        XCTAssertFalse(exact.loggedIn, "a stored sign-in doesn't confirm what auth status denies")
        XCTAssertEqual(Array(events.snapshot().dropFirst(before)),
                       ["\(chosen) --version", "\(chosen) auth status"], "only the chosen binary, version first, no other lookup")
    }

    func testAnExactPathRunsAuthStatusOnlyAfterAVersionNumberAndNeverAfterACancel() async {
        let chosen = "/opt/chosen/claude"
        let events = RecordedEvents()
        let versionOutput = RecordedValue<ClaudeProcessOutput>()
        var environment = makeFakeEnvironment(home: "/fake-home", executables: [chosen], credentialsFile: true,
                                              onProcess: { _, _ in nil })
        environment.runProcess = { _, args, _, _, _, cancellation in
            events.append(args.joined(separator: " "))
            if args == ["auth", "status"] {
                return ClaudeProcessOutput(status: 0, stdout: #"{"loggedIn":true,"authMethod":"claude.ai"}"#, stderr: "", timedOut: false)
            }
            guard let answer = versionOutput.get() else {
                // Waits for its own cancel, then reports status 0 as a stopped command might.
                let deadline = Date().addingTimeInterval(10)
                while cancellation?.isCancelled != true, Date() < deadline { usleep(1_000) }
                return ClaudeProcessOutput(status: 0, stdout: "2.1.337 (Claude Code)", stderr: "", timedOut: false,
                                           cancelled: cancellation?.isCancelled == true)
            }
            return answer
        }
        let locator = ClaudeCLI.Locator(environment: environment)

        let stopped = Task { await locator.status(override: chosen, exactPath: true) }
        await waitUntil(timeout: 10, "--version") { events.snapshot() == ["--version"] }
        stopped.cancel()
        let late = await stopped.value
        XCTAssertFalse(late.loggedIn)
        XCTAssertEqual(events.snapshot(), ["--version"], "no auth status after a cancel")

        let rejected: [ClaudeProcessOutput] = [
            ClaudeProcessOutput(status: 0, stdout: "", stderr: "", timedOut: false),
            ClaudeProcessOutput(status: 0, stdout: "Hello from another tool", stderr: "", timedOut: false),
            ClaudeProcessOutput(status: 0, stdout: "", stderr: "Error: you are not currently signed in", timedOut: false),
            ClaudeProcessOutput(status: 1, stdout: "2.1.337 (Claude Code)", stderr: "", timedOut: false),
            ClaudeProcessOutput(status: 0, stdout: "2.1.337", stderr: "", timedOut: true),
        ]
        for answer in rejected {
            versionOutput.set(answer)
            let before = events.snapshot().count
            let status = await locator.status(override: chosen, exactPath: true)
            XCTAssertFalse(status.loggedIn, "\(answer)")
            XCTAssertEqual(status.detail, "Found Claude Code at \(chosen), but it didn't run. Try reinstalling it.")
            XCTAssertEqual(Array(events.snapshot().dropFirst(before)), ["--version"], "no auth status for \(answer)")
        }

        versionOutput.set(ClaudeProcessOutput(status: 0, stdout: "2.1.337 (Claude Code)\n", stderr: "", timedOut: false))
        let before = events.snapshot().count
        let confirmed = await locator.status(override: chosen, exactPath: true)
        XCTAssertTrue(confirmed.loggedIn)
        XCTAssertEqual(confirmed.version, "2.1.337")
        XCTAssertEqual(Array(events.snapshot().dropFirst(before)), ["--version", "auth status"])
    }

    func testCancellingOneStatusCheckStopsOnlyItsOwnCommandsAndNeverReadsAsSignedIn() async {
        let home = "/fake-home"
        let binary = "\(home)/.local/bin/claude"
        let events = RecordedEvents()
        let watchers = RecordedEvents()
        let released = RecordedValue<Bool>()
        var environment = makeFakeEnvironment(home: home, executables: [binary], onProcess: { _, _ in nil })
        environment.runProcess = { _, args, _, _, _, cancellation in
            let name = args.first ?? ""
            watchers.append(cancellation.map { "\(ObjectIdentifier($0))" } ?? "none")
            events.append("start \(name)")
            // Answers once its own check is cancelled, or once released.
            let deadline = Date().addingTimeInterval(10)
            while cancellation?.isCancelled != true, released.get() != true, Date() < deadline { usleep(1_000) }
            events.append(cancellation?.isCancelled == true ? "stopped \(name)" : "answered \(name)")
            if name == "find-generic-password" { return ClaudeProcessOutput(status: 0, stdout: "", stderr: "", timedOut: false) }
            return ClaudeProcessOutput(status: 0, stdout: #"{"loggedIn":true,"authMethod":"claude.ai"}"#, stderr: "", timedOut: false)
        }
        let locator = ClaudeCLI.Locator(environment: environment)
        let cancelled = Task { await locator.status(override: "") }
        let other = Task { await locator.status(override: "") }
        // --version, auth status and the stored sign-in lookup, for each check.
        await waitUntil(timeout: 10, "both checks") { events.snapshot().filter { $0.hasPrefix("start") }.count == 6 }
        XCTAssertEqual(Set(watchers.snapshot()).count, 6, "a cancellation of its own for every command: \(watchers.snapshot())")
        XCTAssertFalse(watchers.snapshot().contains("none"))
        cancelled.cancel()
        let late = await cancelled.value
        XCTAssertFalse(late.loggedIn, "a stopped check never reads as signed in")
        XCTAssertEqual(events.snapshot().filter { $0.hasPrefix("stopped") }.count, 3)
        XCTAssertFalse(events.snapshot().contains { $0.hasPrefix("answered") }, "the other check still waits")

        released.set(true)
        let answered = await other.value
        XCTAssertTrue(answered.loggedIn)
        XCTAssertEqual(events.snapshot().filter { $0.hasPrefix("stopped") }.count, 3, "nothing of the other check was stopped")
        XCTAssertEqual(locator.cachedOrWellKnown(override: ""), binary, "the shared lookup is untouched")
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

    func testRunnerCancelStopsOnlyItsOwnProcessAtOnce() async throws {
        let marker = tempDir.appendingPathComponent("pid")
        let bystander = Process()
        bystander.executableURL = URL(fileURLWithPath: "/bin/sleep")
        bystander.arguments = ["30"]
        try bystander.run()
        defer { bystander.terminate() }
        let cancellation = ClaudeProcessCancellation()
        let script = "echo $$ > '\(marker.path)'; exec /bin/sleep 30"
        let running = Task.detached { ClaudeProcessRunner.run("/bin/sh", ["-c", script], timeout: 30, cancellation: cancellation) }
        await waitUntil(timeout: 10, "the command") { ((try? String(contentsOf: marker, encoding: .utf8)) ?? "").hasSuffix("\n") }
        let pid = try XCTUnwrap(pid_t(String(contentsOf: marker, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)))
        let cancelledAt = Date()
        cancellation.cancel()
        let finished = await running.value
        let result = try XCTUnwrap(finished)
        XCTAssertTrue(result.cancelled)
        XCTAssertFalse(result.timedOut)
        XCTAssertLessThan(Date().timeIntervalSince(cancelledAt), 5)
        XCTAssertNotEqual(kill(pid, 0), 0, "its process is gone")
        XCTAssertTrue(bystander.isRunning, "another process is left alone")
    }

    /// The time limit ends it gently; a cancel that comes while it ignores that must not skip the SIGKILL.
    func testACancelWhileATimedOutCommandIgnoresTermStillEndsOnlyThatProcess() async throws {
        let marker = tempDir.appendingPathComponent("pid")
        let term = tempDir.appendingPathComponent("term")
        let bystander = Process()
        bystander.executableURL = URL(fileURLWithPath: "/bin/sleep")
        bystander.arguments = ["30"]
        try bystander.run()
        defer { bystander.terminate() }
        let cancellation = ClaudeProcessCancellation()
        // Notes the SIGTERM and goes on: only a SIGKILL ends it.
        let script = "trap \"echo term > '\(term.path)'\" TERM; echo $$ > '\(marker.path)'; "
            + "while :; do /bin/sleep 0.05 </dev/null >/dev/null 2>&1; done"
        let running = Task.detached { ClaudeProcessRunner.run("/bin/sh", ["-c", script], timeout: 0.3, cancellation: cancellation) }
        await waitUntil(timeout: 10, "the command") { ((try? String(contentsOf: marker, encoding: .utf8)) ?? "").hasSuffix("\n") }
        let pid = try XCTUnwrap(pid_t(String(contentsOf: marker, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)))
        await waitUntil(timeout: 10, "the SIGTERM") { FileManager.default.fileExists(atPath: term.path) }
        let cancelledAt = Date()
        cancellation.cancel() // Inside the 1 s it gets before the SIGKILL.
        let finished = await running.value
        let result = try XCTUnwrap(finished)
        XCTAssertTrue(result.timedOut)
        XCTAssertFalse(result.cancelled, "the time limit came first")
        XCTAssertNotEqual(result.status, -1, "it ended")
        XCTAssertNotEqual(kill(pid, 0), 0, "its process is gone")
        XCTAssertLessThan(Date().timeIntervalSince(cancelledAt), 5)
        XCTAssertTrue(bystander.isRunning, "another process is left alone")
    }

    func testRunnerCancelledBeforeItStartsRunsNothingAndATimeOutIsNoCancel() throws {
        let marker = tempDir.appendingPathComponent("ran")
        let command = ["-c", "touch '\(marker.path)'"]
        let cancellation = ClaudeProcessCancellation()
        cancellation.cancel()
        let skipped = try XCTUnwrap(ClaudeProcessRunner.run("/bin/sh", command, timeout: 5, cancellation: cancellation))
        XCTAssertTrue(skipped.cancelled)
        XCTAssertFalse(skipped.timedOut)
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))

        let retried = try XCTUnwrap(ClaudeProcessRunner.run("/bin/sh", command, timeout: 5, cancellation: ClaudeProcessCancellation()))
        XCTAssertEqual(retried.status, 0)
        XCTAssertFalse(retried.cancelled)
        XCTAssertTrue(FileManager.default.fileExists(atPath: marker.path))

        let slow = try XCTUnwrap(ClaudeProcessRunner.run("/bin/sleep", ["10"], timeout: 0.2, cancellation: ClaudeProcessCancellation()))
        XCTAssertTrue(slow.timedOut)
        XCTAssertFalse(slow.cancelled)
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
        credentialsFile: Bool = false,
        onProcess: @escaping @Sendable (_ exe: String, _ args: [String]) -> ClaudeProcessOutput?
    ) -> ClaudeCLI.Environment {
        let workspace = tempDir.appendingPathComponent("workspace", isDirectory: true).path
        return ClaudeCLI.Environment(
            homeDirectory: { home },
            directoryContents: { _ in nil },
            isExecutableFile: { executables.contains($0) },
            fileExists: { credentialsFile && $0.hasSuffix("/.credentials.json") },
            fileData: { _ in nil },
            processEnvironment: { ["HOME": home, "PATH": "/usr/bin:/bin"] },
            workingDirectory: { workspace },
            runProcess: { exe, args, _, _, _, _ in onProcess(exe, args) },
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
