import XCTest
@testable import GlideCore

final class OpenCodeTests: XCTestCase {
    private let sid = "ses_abc"

    private func line(_ type: String, _ properties: [String: Any]) -> String {
        let data = try! JSONSerialization.data(withJSONObject: ["id": "evt_1", "type": type, "properties": properties])
        return "data: " + String(decoding: data, as: UTF8.self)
    }

    private func text(_ signals: [OpenCodeTurnSignal]) -> String {
        signals.compactMap { if case let .text(t) = $0 { return t } else { return nil } }.joined()
    }

    /// The sequence OpenCode 1.18 sent for "Open Calculator" (recorded, trimmed): the user's message, a
    /// reasoning part with deltas, then the reply's text part, then idle.
    func testReplyTextSkipsUserMessageAndReasoning() {
        var reader = OpenCodeTurnReader(sessionID: sid)
        var all: [OpenCodeTurnSignal] = []
        let lines = [
            line("server.connected", [:]),
            line("message.updated", ["sessionID": sid, "info": ["id": "msg_u", "role": "user", "sessionID": sid]]),
            line("message.part.updated", ["sessionID": sid, "time": 1, "part": ["id": "prt_u", "type": "text", "messageID": "msg_u", "text": "<user>Open Calculator</user>"]]),
            line("session.status", ["sessionID": sid, "status": ["type": "busy"]]),
            line("message.updated", ["sessionID": sid, "info": ["id": "msg_a", "role": "assistant", "sessionID": sid]]),
            line("message.part.updated", ["sessionID": sid, "time": 1, "part": ["id": "prt_r", "type": "reasoning", "messageID": "msg_a", "text": ""]]),
            line("message.part.delta", ["sessionID": sid, "messageID": "msg_a", "partID": "prt_r", "field": "text", "delta": "The user wants"]),
            line("message.part.updated", ["sessionID": sid, "time": 1, "part": ["id": "prt_t", "type": "text", "messageID": "msg_a", "text": ""]]),
            line("message.part.delta", ["sessionID": sid, "messageID": "msg_a", "partID": "prt_t", "field": "text", "delta": "open Calculator"]),
            line("message.updated", ["sessionID": sid, "info": ["id": "msg_a", "role": "assistant", "sessionID": sid, "finish": "stop",
                                                                "time": ["created": 1, "completed": 2],
                                                                "tokens": ["input": 185, "output": 3, "cache": ["read": 0, "write": 0]]]]),
            line("session.status", ["sessionID": sid, "status": ["type": "idle"]]),
        ]
        for l in lines { all += reader.read(line: l) }
        XCTAssertEqual(text(all), "open Calculator")
        XCTAssertTrue(all.contains(.usage(input: 185, output: 3, cacheRead: 0, finish: "stop")))
        XCTAssertEqual(all.last, .idle)
    }

    func testOtherSessionsAreIgnored() {
        var reader = OpenCodeTurnReader(sessionID: sid)
        XCTAssertEqual(reader.read(line: line("session.status", ["sessionID": "ses_other", "status": ["type": "idle"]])), [])
        XCTAssertEqual(reader.read(line: line("message.part.delta", ["sessionID": "ses_other", "messageID": "m", "partID": "p", "field": "text", "delta": "x"])), [])
        XCTAssertEqual(reader.read(line: ": comment"), [])
        XCTAssertEqual(reader.read(line: "data: not json"), [])
    }

    func testDeltaBeforeItsPartIsHeldUntilThePartIsKnown() {
        var reader = OpenCodeTurnReader(sessionID: sid)
        XCTAssertEqual(reader.read(line: line("message.part.delta", ["sessionID": sid, "messageID": "msg_a", "partID": "prt_t", "field": "text", "delta": "key "])), [])
        let signals = reader.read(line: line("message.part.updated", ["sessionID": sid, "time": 1, "part": ["id": "prt_t", "type": "text", "messageID": "msg_a", "text": "key "]]))
        XCTAssertEqual(text(signals), "key ")
        // A held delta of a reasoning part is dropped.
        _ = reader.read(line: line("message.part.delta", ["sessionID": sid, "messageID": "msg_a", "partID": "prt_r", "field": "text", "delta": "thinking"]))
        XCTAssertEqual(reader.read(line: line("message.part.updated", ["sessionID": sid, "time": 1, "part": ["id": "prt_r", "type": "reasoning", "messageID": "msg_a"]])), [])
    }

    func testTextThatArrivesWholeIsReportedOnce() {
        var reader = OpenCodeTurnReader(sessionID: sid)
        _ = reader.read(line: line("message.updated", ["sessionID": sid, "info": ["id": "msg_a", "role": "assistant"]]))
        let first = reader.read(line: line("message.part.updated", ["sessionID": sid, "time": 1, "part": ["id": "p", "type": "text", "messageID": "msg_a", "text": "click #3\n"]]))
        XCTAssertEqual(text(first), "click #3\n")
        let again = reader.read(line: line("message.part.updated", ["sessionID": sid, "time": 2, "part": ["id": "p", "type": "text", "messageID": "msg_a", "text": "click #3\nlook"]]))
        XCTAssertEqual(text(again), "look")
    }

    func testErrorsAndRetries() {
        var reader = OpenCodeTurnReader(sessionID: sid)
        let retry = reader.read(line: line("session.status", ["sessionID": sid, "status": ["type": "retry", "attempt": 1, "message": "Free usage exceeded, subscribe to Go", "next": 1]]))
        XCTAssertEqual(retry, [.retrying("Free usage exceeded, subscribe to Go")])
        let failed = reader.read(line: line("session.error", ["sessionID": sid, "error": ["name": "APIError", "data": ["message": "invalid api key", "statusCode": 401]]]))
        XCTAssertEqual(failed, [.failed("invalid api key")])
        XCTAssertEqual(reader.read(line: line("session.error", ["sessionID": sid, "error": ["name": "MessageAbortedError", "data": [:]]])), [])
        let messageError = reader.read(line: line("message.updated", ["sessionID": sid, "info": ["id": "m", "role": "assistant", "error": ["name": "ProviderAuthError", "data": ["message": "sign in"]]]]))
        XCTAssertEqual(messageError.first, .failed("sign in"))
    }

    func testUserMessages() {
        let freeLimit = L10n.tr("opencode.error.free_limit")
        XCTAssertEqual(OpenCodeSession.userMessage("Free usage exceeded, subscribe to Go"), freeLimit)
        XCTAssertEqual(OpenCodeSession.userMessage("Free usage limit reached. Free models work in OpenCode"), freeLimit)
        XCTAssertEqual(OpenCodeSession.userMessage("Too many requests"), L10n.format("http.error.429", "OpenCode", ""))
        XCTAssertEqual(OpenCodeSession.userMessage("invalid api key"), L10n.tr("opencode.error.auth"))
        XCTAssertEqual(OpenCodeSession.userMessage("HTTP 403"), L10n.tr("opencode.error.auth"))
        XCTAssertEqual(OpenCodeSession.userMessage("401"), L10n.tr("opencode.error.auth"))
        XCTAssertEqual(OpenCodeSession.userMessage("Error 429: slow down"), L10n.format("http.error.429", "OpenCode", ""))
        XCTAssertEqual(OpenCodeSession.userMessage("status code: 503"), L10n.format("http.error.529", "OpenCode"))
        // Digits inside an id or a path are no status code.
        XCTAssertEqual(OpenCodeSession.userMessage("request req-4401-403x failed at /v1/429/run id 5040"),
                       L10n.format("http.error.reported", "OpenCode", ""))
        XCTAssertEqual(OpenCodeSession.userMessage("Model not found: x"), L10n.format("opencode.error.prefix", L10n.tr("opencode.error.check_model")))
        XCTAssertEqual(OpenCodeSession.userMessage("OpenCode is busy"), L10n.format("http.error.529", "OpenCode"))
        XCTAssertEqual(OpenCodeSession.userMessage("request timed out"), L10n.tr("opencode.error.timed_out"))
        XCTAssertEqual(OpenCodeSession.userMessage("something else"), L10n.format("http.error.reported", "OpenCode", ""))
    }

    /// Whatever OpenCode's error quotes (a key, an address, a sign-in link, a reply) stays out of the message.
    func testAnErrorsOwnWordsNeverReachTheMessage() {
        let secret = "SYNTH-SECRET-7Q sk-synthetic-0000 someone@example.invalid https://auth.example.invalid/login?code=SYNTH"
        for message in ["invalid api key \(secret)", "Rate limit: \(secret)", "\(secret)", "OpenCode \(secret)"] {
            let shown = OpenCodeSession.userMessage(message)
            for part in ["SYNTH", "sk-synthetic", "example.invalid", "code="] { XCTAssertFalse(shown.contains(part)) }
        }
    }

    func testModelSplitAndListParsing() {
        XCTAssertTrue(OpenCodeCLI.split(model: "deepseek-v4.1-flash-free") == ("opencode", "deepseek-v4.1-flash-free"))
        XCTAssertTrue(OpenCodeCLI.split(model: "github-copilot/gpt-5.4-mini") == ("github-copilot", "gpt-5.4-mini"))
        XCTAssertTrue(OpenCodeCLI.split(model: " opencode/big-pickle ") == ("opencode", "big-pickle"))
        let list = "opencode/gpt-5.4\nopencode/deepseek-v4.1-flash-free\nminimax/DeepSeek-Flash\nnot a model\n"
        XCTAssertEqual(OpenCodeCLI.parseModelList(list), ["deepseek-v4.1-flash-free", "gpt-5.4", "minimax/DeepSeek-Flash"])

        // Empty parts, paths and sign-in links with a query are no models; a group or region keeps its provider.
        let messy = ["opencode//x", "opencode/", "/x", "/Users/someone/models/x", "https://auth.example.invalid/login?code=SYNTH",
                     "auth.example.invalid/login?code=SYNTH", "opencode/team/x", "openrouter/team/x:free",
                     "amazon-bedrock/eu.anthropic.claude-x", "opencode/y-free"].joined(separator: "\n")
        let listed = OpenCodeCLI.parseModelList(messy)
        XCTAssertEqual(listed, ["y-free", "opencode/team/x", "openrouter/team/x:free", "amazon-bedrock/eu.anthropic.claude-x"])
        XCTAssertTrue(OpenCodeCLI.split(model: "y-free") == ("opencode", "y-free"))
        XCTAssertTrue(OpenCodeCLI.split(model: "opencode/team/x") == ("opencode", "team/x"), "still OpenCode's own")
        XCTAssertTrue(OpenCodeCLI.split(model: "openrouter/team/x:free") == ("openrouter", "team/x:free"))
        XCTAssertTrue(OpenCodeCLI.split(model: "amazon-bedrock/eu.anthropic.claude-x") == ("amazon-bedrock", "eu.anthropic.claude-x"))
    }

    func testListeningURLIsLoopbackOnly() {
        XCTAssertEqual(OpenCodeCLI.listeningURL(in: "opencode server listening on http://127.0.0.1:52811")?.port, 52811)
        XCTAssertNil(OpenCodeCLI.listeningURL(in: "opencode server listening on http://10.0.0.5:52811"))
        XCTAssertNil(OpenCodeCLI.listeningURL(in: "Warning: OPENCODE_SERVER_PASSWORD is not set"))
        XCTAssertEqual(OpenCodeCLI.listeningURL(in: "OpenCode Server Listening On http://localhost:4096\r\n")?.absoluteString,
                       "http://localhost:4096")
        for line in ["Warning: see http://127.0.0.1:52811 for help", "note: opencode server listening on http://127.0.0.1:52811",
                     "opencode server listening on http://127.0.0.1:0", "opencode server listening on http://127.0.0.1:65536",
                     "opencode server listening on http://127.0.0.1:", "opencode server listening on https://127.0.0.1:52811",
                     "opencode server listening on http://user:pw@127.0.0.1:52811",
                     "opencode server listening on http://127.0.0.1:52811/path",
                     "opencode server listening on http://127.0.0.1:52811?code=x",
                     "opencode server listening on http://127.0.0.1:52811#x",
                     "opencode server listening on http://127.0.0.1:52811 and more",
                     "opencode server listening on http://127.0.0.1.example.invalid:52811"] {
            XCTAssertNil(OpenCodeCLI.listeningURL(in: line), line)
        }
    }

    func testServerEnvironmentKeepsUserSetupOut() {
        let env = OpenCodeCLI.environment(base: ["HOME": "/Users/x", "PATH": "/usr/bin", "OPENCODE_CONFIG": "/Users/x/oc.json",
                                                 "OPENCODE_SERVER_PASSWORD": "old"],
                                          configHome: URL(fileURLWithPath: "/tmp/ff/config"), password: "pw", configContent: "{}")
        XCTAssertEqual(env["XDG_CONFIG_HOME"], "/tmp/ff/config")
        XCTAssertEqual(env["OPENCODE_SERVER_PASSWORD"], "pw")
        XCTAssertNil(env["OPENCODE_CONFIG"])
        XCTAssertEqual(env["OPENCODE_DISABLE_EXTERNAL_SKILLS"], "1")
        XCTAssertEqual(env["OPENCODE_DISABLE_PROJECT_CONFIG"], "1")
    }

    func testAgentConfigOnlyOffersReadAndItMustAsk() throws {
        let json = OpenCodeCLI.configContent(agentPrompt: "PROMPT", environment: [:])
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        let agent = try XCTUnwrap((object["agent"] as? [String: Any])?["glide"] as? [String: Any])
        XCTAssertEqual(agent["prompt"] as? String, "PROMPT")
        XCTAssertNil(agent["tools"], "tools are set through permissions only")
        XCTAssertEqual(agent["permission"] as? [String: String], ["*": "deny", "read": "ask"])
        // OpenCode applies the last matching rule: "*" must come first so `read` asks instead of being denied.
        let star = try XCTUnwrap(json.range(of: #""*":"deny""#)), read = try XCTUnwrap(json.range(of: #""read":"ask""#))
        XCTAssertLessThan(star.lowerBound, read.lowerBound)
        XCTAssertFalse(agent.values.contains { "\($0)".contains("allow") }, "nothing may run without an answer")
        XCTAssertEqual(object["share"] as? String, "disabled")
        let prompt = OpenCodeCLI.agentPrompt(systemPrompt: "S", exampleUser: "U", exampleReply: "R")
        XCTAssertTrue(prompt.hasPrefix("S") && prompt.contains("U") && prompt.hasSuffix("R"))
        XCTAssertTrue(prompt.contains("never read files or call a tool"))
        XCTAssertTrue(OpenCodeCLI.agentPrompt(systemPrompt: "S", exampleUser: "", exampleReply: "").contains("never read files"))
    }

    func testDebugPermissionOverrideOnlyChangesPermissions() throws {
        let json = OpenCodeCLI.configContent(agentPrompt: "P", environment: ["GLIDE_OPENCODE_PERMISSIONS": #"{"*":"deny","glob":"ask"}"#])
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        let agent = try XCTUnwrap((object["agent"] as? [String: Any])?["glide"] as? [String: Any])
        XCTAssertEqual(agent["permission"] as? [String: String], ["*": "deny", "glob": "ask"])
        XCTAssertEqual(agent["prompt"] as? String, "P")
    }

    func testToolCallPlaceholderIsInvalidNotProse() {
        let placeholder = OpenCodeSession.toolCallPlaceholder("read")
        XCTAssertTrue(placeholder.hasSuffix("\n"))
        guard case .invalid = ActionParser.parse(line: placeholder.trimmingCharacters(in: .newlines)) else {
            return XCTFail("a prose result would end the task with this line shown to the user")
        }
    }

    func testDebugPermissionOverrideNeverAllows() throws {
        let json = OpenCodeCLI.configContent(agentPrompt: "P", environment: ["GLIDE_OPENCODE_PERMISSIONS": #"{"*":"deny","bash":"allow","read":"ask"}"#])
        XCTAssertFalse(json.contains("allow"))
        XCTAssertTrue(json.contains(#""read":"ask""#))
    }

    func testPermissionRequestsAreReportedForThisSessionOnly() {
        var reader = OpenCodeTurnReader(sessionID: sid)
        let asked = line("permission.asked", ["id": "per_1", "sessionID": sid, "permission": "read",
                                              "patterns": ["Users/x/workdir"], "always": ["*"], "metadata": [:]])
        XCTAssertEqual(reader.read(line: asked), [.permissionAsked(requestID: "per_1", permission: "read")])
        let v2 = line("permission.v2.asked", ["id": "per_2", "sessionID": sid, "action": "bash", "resources": ["ls"]])
        XCTAssertEqual(reader.read(line: v2), [.permissionAsked(requestID: "per_2", permission: "bash")])
        XCTAssertEqual(reader.read(line: line("permission.asked", ["id": "per_3", "sessionID": "ses_other", "permission": "read"])), [])
        XCTAssertEqual(reader.read(line: line("permission.asked", ["sessionID": sid, "permission": "read"])), [], "no id, nothing to answer")
        XCTAssertEqual(reader.read(line: line("permission.replied", ["sessionID": sid, "requestID": "per_1", "reply": "reject"])), [])
    }

    func testPresetNeedsNoKey() {
        let preset = ModelPreset.opencode
        XCTAssertEqual(preset.backend, .openCode)
        XCTAssertFalse(preset.makeConfig(model: preset.defaultModel, systemPrompt: "").requiresAPIKey)
        XCTAssertEqual(ModelPreset.preset(id: "opencode"), preset)
    }

    // MARK: Pid files and connection test folders

    private func scratchFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("glide-opencode-pid-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }

    func testAPidRecordNeedsTheNumberAndTheStartTime() throws {
        XCTAssertNil(OpenCodeProcessRecord(line: "4242"), "a bare number (Glide 0.5) proves nothing")
        XCTAssertNil(OpenCodeProcessRecord(line: "1 2 3"))
        XCTAssertNil(OpenCodeProcessRecord(line: "x 2 3"))
        XCTAssertEqual(OpenCodeProcessRecord(line: " 4242 17 18\n")?.line, "4242 17 18")
        let me = try XCTUnwrap(OpenCodeProcessRecord.running(pid: getpid())?.record)
        XCTAssertTrue(me.isRunning)
        XCTAssertFalse(OpenCodeProcessRecord(pid: me.pid, startSeconds: me.startSeconds + 1, startMicroseconds: me.startMicroseconds).isRunning,
                       "the same number with another start is another process")
    }

    func testALeftoverServerIsStoppedOnlyWhenTheFileNamesThatVeryOrphan() async throws {
        let pidFile = try scratchFolder().appendingPathComponent("server.pid")
        // As a crashed Hyperglide leaves its server: started by a parent that is gone.
        let orphan = try orphanProcess("/bin/sleep 30")
        // Another process of the user's, whose parent (this test) runs.
        let bystander = Process()
        bystander.executableURL = URL(fileURLWithPath: "/bin/sleep")
        bystander.arguments = ["30"]
        try bystander.run()
        defer { bystander.terminate() }
        let owned = try XCTUnwrap(OpenCodeProcessRecord.running(pid: bystander.processIdentifier)?.record)

        func leftover(_ text: String) throws -> Bool {
            try Data(text.utf8).write(to: pidFile)
            return OpenCodeServerProcess.stopLeftover(pidFile: pidFile)
        }
        XCTAssertTrue(try leftover("\(orphan.pid)"))
        XCTAssertTrue(try leftover("\(orphan.pid) \(orphan.startSeconds + 1) \(orphan.startMicroseconds)"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: pidFile.path))
        XCTAssertTrue(orphan.isRunning, "a number alone stops nothing")

        XCTAssertFalse(try leftover(owned.line))
        XCTAssertTrue(FileManager.default.fileExists(atPath: pidFile.path), "a running app's file stays")
        XCTAssertTrue(bystander.isRunning)

        try FileManager.default.removeItem(at: pidFile)
        try FileManager.default.createSymbolicLink(at: pidFile, withDestinationURL: URL(fileURLWithPath: "/dev/null"))
        XCTAssertTrue(OpenCodeServerProcess.stopLeftover(pidFile: pidFile), "a link is never followed")
        XCTAssertNil(try? FileManager.default.attributesOfItem(atPath: pidFile.path))

        XCTAssertTrue(try leftover(orphan.line))
        XCTAssertFalse(FileManager.default.fileExists(atPath: pidFile.path))
        XCTAssertFalse(orphan.isRunning, "gone before its file is")
        XCTAssertTrue(bystander.isRunning)

        // An orphan that ignores SIGTERM gets a SIGKILL once it is checked again.
        let stubborn = try orphanProcess("(trap '' TERM; exec /bin/sleep 30)")
        try Data(stubborn.line.utf8).write(to: pidFile)
        XCTAssertTrue(OpenCodeServerProcess.stopLeftover(pidFile: pidFile, grace: 0.3))
        XCTAssertFalse(stubborn.isRunning)
        XCTAssertFalse(FileManager.default.fileExists(atPath: pidFile.path))
        XCTAssertTrue(bystander.isRunning)
    }

    /// Starts `command` in the background of a shell that ends at once, as a crashed Hyperglide leaves its server.
    private func orphanProcess(_ command: String) throws -> OpenCodeProcessRecord {
        let shell = try XCTUnwrap(ClaudeProcessRunner.run("/bin/sh", ["-c", "\(command) </dev/null >/dev/null 2>&1 & echo $!"], timeout: 5))
        let pid = try XCTUnwrap(pid_t(shell.stdout.trimmingCharacters(in: .whitespacesAndNewlines)))
        let deadline = Date().addingTimeInterval(5)
        while OpenCodeProcessRecord.running(pid: pid)?.parent != 1, Date() < deadline { usleep(10_000) }
        let found = try XCTUnwrap(OpenCodeProcessRecord.running(pid: pid))
        XCTAssertEqual(found.parent, 1)
        addTeardownBlock { if found.record.isRunning { kill(found.record.pid, SIGKILL) } }
        return found.record
    }

    func testAMissingBinaryStartsNothingAndAFolderInThePidFilesPlaceStays() async throws {
        let support = try scratchFolder()
        let pidFile = support.appendingPathComponent("server.pid")
        try FileManager.default.createDirectory(at: pidFile, withIntermediateDirectories: true)
        let inside = pidFile.appendingPathComponent("keep")
        try Data("someone's".utf8).write(to: inside)
        XCTAssertTrue(OpenCodeServerProcess.stopLeftover(pidFile: pidFile))
        OpenCodeServerProcess.removePIDFile(pidFile, ifItNames: "someone's")
        let started = Date()
        do {
            _ = try await OpenCodeServerProcess.launch(executable: support.appendingPathComponent("missing").path, agentPrompt: "",
                                                       supportDirectory: support, onExit: {})
            XCTFail("no binary, no server")
        } catch {
            guard case OpenCodeError.launchFailed = error else { return XCTFail("\(error)") }
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 5, "nothing to wait for")
        XCTAssertEqual(try String(contentsOf: inside, encoding: .utf8), "someone's", "a folder there is left as it is")
    }

    func testAServerRemovesOnlyAPidFileThatStillNamesIt() throws {
        let pidFile = try scratchFolder().appendingPathComponent("server.pid")
        try Data("4242 17 18".utf8).write(to: pidFile)
        OpenCodeServerProcess.removePIDFile(pidFile, ifItNames: "4343 17 18")
        XCTAssertTrue(FileManager.default.fileExists(atPath: pidFile.path), "another server's file")
        OpenCodeServerProcess.removePIDFile(pidFile, ifItNames: "4242 17 18")
        XCTAssertFalse(FileManager.default.fileExists(atPath: pidFile.path))

        let target = pidFile.deletingLastPathComponent().appendingPathComponent("elsewhere")
        try Data("4242 17 18".utf8).write(to: target)
        try FileManager.default.createSymbolicLink(at: pidFile, withDestinationURL: target)
        OpenCodeServerProcess.removePIDFile(pidFile, ifItNames: "4242 17 18")
        XCTAssertNotNil(try? FileManager.default.attributesOfItem(atPath: pidFile.path), "a link is not read through")
        XCTAssertTrue(FileManager.default.fileExists(atPath: target.path))
    }

    func testOnlyTheConnectionTestFoldersOfAGoneHyperglideAreRemoved() throws {
        let root = try scratchFolder()
        let probes = root.appendingPathComponent("probes")
        let mine = try XCTUnwrap(OpenCodeServerProcess.makeProbeFolder(in: probes))
        let fm = FileManager.default
        func folder(_ name: String) throws -> URL {
            let url = probes.appendingPathComponent(name)
            try fm.createDirectory(at: url.appendingPathComponent("workdir"), withIntermediateDirectories: true)
            return url
        }
        let gone = try folder("4242-1-2-\(UUID().uuidString)")
        let lowercase = try folder("4242-1-2-\(UUID().uuidString.lowercased())")
        let padded = try folder("04242-1-2-\(UUID().uuidString)")
        let notes = try folder("notes")
        let elsewhere = try folder("../elsewhere")
        let link = probes.appendingPathComponent("4242-1-3-\(UUID().uuidString)")
        try fm.createSymbolicLink(at: link, withDestinationURL: elsewhere)

        OpenCodeServerProcess.removeAbandonedProbes(in: probes)
        XCTAssertTrue(fm.fileExists(atPath: mine.path), "this Hyperglide runs")
        XCTAssertFalse(fm.fileExists(atPath: gone.path))
        for kept in [lowercase, padded, notes] { XCTAssertTrue(fm.fileExists(atPath: kept.path), kept.lastPathComponent) }
        XCTAssertNotNil(try? fm.attributesOfItem(atPath: link.path), "a link is left alone")
        XCTAssertTrue(fm.fileExists(atPath: elsewhere.appendingPathComponent("workdir").path))

        let linkedProbes = root.appendingPathComponent("linked")
        try fm.createSymbolicLink(at: linkedProbes, withDestinationURL: probes)
        XCTAssertNil(OpenCodeServerProcess.makeProbeFolder(in: linkedProbes), "no folder through a link")
    }

    // MARK: DeepSeek tool-call markup

    func testToolCallMarkupIsTurnedIntoCommands() {
        // Lines DeepSeek V4.1 Flash wrote through OpenCode (recorded).
        XCTAssertEqual(ActionParser.parse(line: "<｜DSML｜ invoke name=\"click #15</｜DSML｜ parameter>"),
                       ActionParser.parse(line: "click #15"))
        XCTAssertEqual(ActionParser.parse(line: "<｜DSML｜ invoke name=\"key cmd+t</｜DSML｜ parameter>"),
                       ActionParser.parse(line: "key cmd+t"))
        XCTAssertEqual(ActionParser.parse(line: "<｜DSML｜ invoke name=\"type \"weather in Paris\"\">"),
                       ActionParser.parse(line: "type \"weather in Paris\""))
        for markup in ["<｜DSML｜ calls>", "</｜DSML｜ invoke>", "</｜DSML｜ calls>",
                       "<｜DSML｜ parameter name=\"tool_calls\" string=\"false\">[{\"recipi"] {
            XCTAssertNil(ActionParser.parse(line: markup), markup)
        }
        // Ordinary lines are untouched.
        XCTAssertNil(ActionParser.toolCallMarkup("type \"a < b\""))
    }
}
