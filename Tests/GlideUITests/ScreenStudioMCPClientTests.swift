import Foundation
import XCTest
@testable import Glide

@MainActor
final class ScreenStudioMCPClientTests: XCTestCase {

    private var server: FakeScreenStudioServer!
    private var client: ScreenStudioMCPClient!

    override func setUp() async throws {
        server = FakeScreenStudioServer()
        client = ScreenStudioMCPClient(transport: server)
    }

    func testEndpointIsLoopbackOnly() {
        XCTAssertEqual(ScreenStudioMCPClient.endpoint.absoluteString, "http://127.0.0.1:38240/mcp")
        XCTAssertEqual(ScreenStudioURLSessionTransport().endpoint, ScreenStudioMCPClient.endpoint)
    }

    func testOnlyRecordingToolsAreAllowed() {
        XCTAssertEqual(ScreenStudioMCPClient.allowedTools, [
            "recording_get_state", "app_permissions_get", "recording_start", "recording_pause", "recording_resume",
            "recording_add_marker", "recording_finish", "recording_open_capture",
        ])
        for forbidden in ["recording_cancel", "recording_restart", "permission_request", "app_preferences_update",
                          "recording_recover_unfinished", "project_close", "clip_remove"] {
            XCTAssertFalse(ScreenStudioMCPClient.allowedTools.contains(forbidden), forbidden)
        }
    }

    func testDisallowedToolSendsNothing() async {
        do {
            _ = try await client.callTool("recording_cancel", action: "x", timeout: 1)
            XCTFail("expected refusal")
        } catch {
            XCTAssertEqual(error as? ScreenStudioError, .toolNotAllowed("recording_cancel"))
        }
        XCTAssertTrue(server.methods.isEmpty)
    }

    func testInitializeOpensSessionAndReusesIt() async throws {
        _ = try await client.callTool("recording_get_state", action: "s", timeout: 1)
        _ = try await client.callTool("app_permissions_get", action: "p", timeout: 1)

        XCTAssertEqual(server.methods, ["initialize", "notifications/initialized", "tools/call", "tools/call"])
        XCTAssertEqual(server.sessionHeaders, [nil, "session-1", "session-1", "session-1"])
        XCTAssertEqual(server.protocolHeaders, [nil, "2025-03-26", "2025-03-26", "2025-03-26"])
        XCTAssertEqual(client.sessionID, "session-1")
    }

    func testReadsSSEAfterProgressNotificationAndPlainJSON() async throws {
        let sse = try await client.callTool("app_permissions_get", action: "p", timeout: 1) as? [String: Bool]
        XCTAssertEqual(sse?["canRecord"], true)

        server.useJSONContentType = true
        let json = try await client.callTool("app_permissions_get", action: "p", timeout: 1) as? [String: Bool]
        XCTAssertEqual(json?["canRecord"], true)
    }

    func testRejectsAnotherServerOnThePort() async {
        server.serverName = "something-else"
        do {
            _ = try await client.callTool("recording_get_state", action: "s", timeout: 1)
            XCTFail("expected protocol failure")
        } catch {
            guard case .protocolFailure? = error as? ScreenStudioError else { return XCTFail("\(error)") }
        }
        XCTAssertFalse(server.methods.contains("tools/call"))
    }

    func testExpiredSessionRetriesReadOnlyOnce() async throws {
        _ = try await client.callTool("recording_get_state", action: "s", timeout: 1)
        server.expireSessionBeforeNextCall = true
        _ = try await client.callTool("recording_get_state", action: "s", timeout: 1)
        XCTAssertEqual(server.toolCalls, ["recording_get_state", "recording_get_state"])
        XCTAssertEqual(server.methods.filter { $0 == "initialize" }.count, 2)
    }

    func testExpiredSessionNeverRetriesControlTool() async throws {
        _ = try await client.callTool("recording_get_state", action: "s", timeout: 1)
        server.phase = "recording"
        server.expireSessionBeforeNextCall = true
        do {
            _ = try await client.callTool("recording_pause", action: "wstrzymaj nagrywanie", timeout: 1)
            XCTFail("expected sessionExpired")
        } catch {
            XCTAssertEqual(error as? ScreenStudioError, .sessionExpired(action: "wstrzymaj nagrywanie"))
        }
        XCTAssertEqual(server.phase, "recording", "the pause was not executed")
        XCTAssertNil(client.sessionID)
    }

    func testHTTPRedirectStatusIsRejected() async {
        server.statusOverride = 307
        do {
            _ = try await client.callTool("recording_get_state", action: "s", timeout: 1)
            XCTFail("expected redirect refusal")
        } catch {
            XCTAssertEqual(error as? ScreenStudioTransportError, .redirected)
        }
        XCTAssertEqual(server.methods, ["initialize"], "nothing followed")
    }

    func testNoRedirectDelegateRefusesEveryRedirect() {
        let delegate = ScreenStudioNoRedirectDelegate()
        let url = URL(string: "http://127.0.0.1:38240/mcp")!
        let response = HTTPURLResponse(url: url, statusCode: 302, httpVersion: "HTTP/1.1",
                                       headerFields: ["Location": "http://127.0.0.1:38240/other"])!
        var followed: URLRequest? = URLRequest(url: url)
        delegate.urlSession(URLSession.shared, task: URLSession.shared.dataTask(with: url),
                            willPerformHTTPRedirection: response, newRequest: URLRequest(url: URL(string: "http://127.0.0.1:38240/other")!)) {
            followed = $0
        }
        XCTAssertNil(followed)
    }

    func testControlToolTimeoutBecomesNoResponse() async throws {
        _ = try await client.callTool("recording_get_state", action: "s", timeout: 1)
        server.hangingTools = ["recording_add_marker"]
        let started = Date()
        do {
            _ = try await client.callTool("recording_add_marker", action: "dodaj marker", timeout: 0.2)
            XCTFail("expected timeout")
        } catch {
            XCTAssertEqual(error as? ScreenStudioError, .noResponse(action: "dodaj marker", seconds: 0))
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 2, "hard deadline, not the transport's 30 s hang")
        XCTAssertEqual(server.toolCalls.filter { $0 == "recording_add_marker" }.count, 1)
    }

    func testReadOnlyTimeoutStaysTransportError() async throws {
        _ = try await client.callTool("recording_get_state", action: "s", timeout: 1)
        server.hangingTools = ["recording_get_state"]
        do {
            _ = try await client.callTool("recording_get_state", action: "s", timeout: 0.1)
            XCTFail("expected timeout")
        } catch {
            XCTAssertEqual(error as? ScreenStudioTransportError, .timedOut)
        }
    }

    func testUnreachableServerIsTransportError() async {
        server.online = false
        do {
            _ = try await client.callTool("recording_get_state", action: "s", timeout: 1)
            XCTFail("expected unreachable")
        } catch {
            XCTAssertEqual(error as? ScreenStudioTransportError, .unreachable)
        }
    }

    /// Real Screen Studio, read-only (state + permissions; no window titles kept). Skipped unless
    /// SCREEN_STUDIO_LIVE=1, e.g. `SCREEN_STUDIO_LIVE=1 swift test --filter testLiveReadOnly`.
    func testLiveReadOnly() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SCREEN_STUDIO_LIVE"] == "1", "live Screen Studio check")
        let live = ScreenStudioMCPClient(transport: ScreenStudioURLSessionTransport())
        let state = try ScreenStudioRecordingState(json: try await live.callTool("recording_get_state", action: "s", timeout: 5))
        let permissions = try await live.callTool("app_permissions_get", action: "p", timeout: 5) as? [String: Bool]
        XCTAssertNotNil(live.sessionID)
        XCTAssertFalse(state.displays.isEmpty)
        XCTAssertNotNil(permissions?["canRecord"])
        print("LIVE phase=\(state.phase) displays=\(state.displays.count) canRecord=\(permissions?["canRecord"] ?? false)")
    }

    // MARK: Cancellation

    func testCancelledCallSendsNothing() async {
        for tool in ["recording_get_state", "recording_start"] {
            let task = Task { _ = try await self.client.callTool(tool, action: "a", timeout: 1) }
            task.cancel()
            await assertCancelled(task, tool)
        }
        XCTAssertTrue(server.methods.isEmpty, "not even initialize")
        XCTAssertEqual(server.phase, "idle")
    }

    /// `connect` has no check of its own on entry: the request's child task stops before the transport.
    func testCancelledConnectReachesNoTransport() async {
        let client = self.client!
        let task = Task { try await client.connect(timeout: 1) }
        task.cancel()

        await assertCancelled(task)
        XCTAssertTrue(server.methods.isEmpty, "initialize never reached the transport")
        XCTAssertNil(client.sessionID)
    }

    func testInitializeReplyAfterCancellationOpensNoSessionAndCallsNoTool() async {
        let transport = ScreenStudioCancellingTransport(server)
        let client = ScreenStudioMCPClient(transport: transport)
        server.phase = "recording"
        let task = Task { _ = try await client.callTool("recording_pause", action: "wstrzymaj nagrywanie", timeout: 1) }
        transport.cancel(task, after: "initialize")

        await assertCancelled(task)
        XCTAssertEqual(transport.cancellations, 1)
        XCTAssertEqual(server.methods, ["initialize"], "no notifications/initialized, no tools/call")
        XCTAssertTrue(server.toolCalls.isEmpty)
        XCTAssertEqual(server.phase, "recording", "the pause was not executed")
        XCTAssertNil(client.sessionID, "the late reply opened no session")
    }

    func testReadReplyAfterCancellationIsNotReturned() async {
        let transport = ScreenStudioCancellingTransport(server)
        let client = ScreenStudioMCPClient(transport: transport)
        let task = Task { _ = try await client.callTool("recording_get_state", action: "s", timeout: 1) }
        transport.cancel(task, after: "recording_get_state")

        await assertCancelled(task)
        XCTAssertEqual(transport.cancellations, 1)
        XCTAssertEqual(server.toolCalls, ["recording_get_state"])
    }

    func testExpiredSessionIsNotRenewedAfterCancellation() async throws {
        let transport = ScreenStudioCancellingTransport(server)
        let client = ScreenStudioMCPClient(transport: transport)
        _ = try await client.callTool("recording_get_state", action: "s", timeout: 1)
        server.expireSessionBeforeNextCall = true
        let task = Task { _ = try await client.callTool("recording_get_state", action: "s", timeout: 1) }
        transport.cancel(task, after: "recording_get_state")

        await assertCancelled(task)
        XCTAssertEqual(transport.cancellations, 1)
        XCTAssertEqual(server.methods.filter { $0 == "initialize" }.count, 1, "no new session after cancellation")
        XCTAssertEqual(server.toolCalls, ["recording_get_state"], "the read was not repeated")
    }

    func testControlToolCancelledInFlightIsNotRetried() async throws {
        _ = try await client.callTool("recording_get_state", action: "s", timeout: 1)
        server.phase = "recording"
        server.hangingTools = ["recording_pause"]
        let client = self.client!
        let task = Task { _ = try await client.callTool("recording_pause", action: "wstrzymaj nagrywanie", timeout: 5) }
        for _ in 0..<500 where !server.toolCalls.contains("recording_pause") {
            try await Task.sleep(nanoseconds: 2_000_000)
        }
        XCTAssertTrue(server.toolCalls.contains("recording_pause"), "the pause reached the server")
        task.cancel()

        await assertCancelled(task)
        XCTAssertEqual(server.toolCalls.filter { $0 == "recording_pause" }.count, 1, "sent once, never repeated")
    }

    private func assertCancelled(_ task: Task<Void, Error>, _ message: String = "",
                                 file: StaticString = #filePath, line: UInt = #line) async {
        do {
            try await task.value
            XCTFail("expected CancellationError \(message)", file: file, line: line)
        } catch is CancellationError {
        } catch {
            XCTFail("expected CancellationError, got \(error) \(message)", file: file, line: line)
        }
    }

    // MARK: Decoding

    func testExtractMessageSkipsNotificationsAndOtherIDs() {
        let body = """
        event: message
        data: {"jsonrpc":"2.0","method":"notifications/progress","params":{}}

        event: message
        data: {"jsonrpc":"2.0","id":6,"result":{"stale":true}}

        event: message
        data: {"jsonrpc":"2.0","id":7,
        data: "result":{"ok":true}}

        """.replacingOccurrences(of: "\n", with: "\r\n")
        let response = ScreenStudioHTTPResponse(status: 200, contentType: "text/event-stream; charset=utf-8",
                                                sessionID: nil, body: Data(body.utf8))
        let message = ScreenStudioMCPClient.extractMessage(from: response, id: 7)
        XCTAssertEqual((message?["result"] as? [String: Bool])?["ok"], true)
        XCTAssertNil(ScreenStudioMCPClient.extractMessage(from: response, id: 8))
        XCTAssertNil(ScreenStudioMCPClient.extractMessage(
            from: ScreenStudioHTTPResponse(status: 200, contentType: "text/html", sessionID: nil, body: Data("<html>".utf8)), id: 7))
    }

    func testDecodeToolResultErrors() {
        usePolishInterface()
        let permission: [String: Any] = ["result": ["content": [["type": "text", "text": "Screen Recording permission is required"]],
                                                    "isError": true]]
        XCTAssertThrowsError(try ScreenStudioMCPClient.decodeToolResult(permission, action: "rozpocznij nagrywanie")) { error in
            guard case .permissionNeeded(let message)? = error as? ScreenStudioError else { return XCTFail("\(error)") }
            XCTAssertTrue(message.contains("„rozpocznij nagrywanie”"))
        }
        let failure: [String: Any] = ["result": ["content": [["type": "text", "text": "Nothing is recording"]], "isError": true]]
        XCTAssertThrowsError(try ScreenStudioMCPClient.decodeToolResult(failure, action: "wstrzymaj nagrywanie")) { error in
            XCTAssertEqual(error as? ScreenStudioError, .toolFailed(action: "wstrzymaj nagrywanie", message: "Nothing is recording"))
        }
        let rpcError: [String: Any] = ["error": ["code": -32602, "message": "Invalid arguments"]]
        XCTAssertThrowsError(try ScreenStudioMCPClient.decodeToolResult(rpcError, action: "a"))
    }

    func testDecodeToolResultValues() throws {
        let text: [String: Any] = ["result": ["content": [["type": "text", "text": "Recording started"]]]]
        XCTAssertEqual(try ScreenStudioMCPClient.decodeToolResult(text, action: "a") as? String, "Recording started")
        let json: [String: Any] = ["result": ["content": [["type": "text", "text": "{\"projectPath\":null}"]]]]
        let decoded = try ScreenStudioMCPClient.decodeToolResult(json, action: "a") as? [String: Any]
        XCTAssertTrue(decoded?["projectPath"] is NSNull)
    }

    func testErrorMessagesArePolish() {
        usePolishInterface()
        let cases: [ScreenStudioError] = [.notInstalled, .appNotRunning, .mcpUnavailable, .busy, .invalidArea,
                                          .noResponse(action: "dodaj marker", seconds: 10)]
        for error in cases {
            let text = error.errorDescription ?? ""
            XCTAssertFalse(text.isEmpty)
        }
        XCTAssertTrue(ScreenStudioError.mcpUnavailable.errorDescription!.contains("127.0.0.1:38240"))
        XCTAssertTrue(ScreenStudioError.noResponse(action: "x", seconds: 45).errorDescription!.contains("Nie ponawiam"))
    }
}

/// Passes every request to the fake server. `cancel(_:after:)` cancels a task right after the fake replied
/// to a step (a late answer together with Stop), once. `hold(_:)` defers every later request for a step
/// until its task is cancelled (at most 30 s) and counts them. A step is a tool name or a JSON-RPC method
/// such as "initialize". Also used by ScreenStudioControlTests.
final class ScreenStudioCancellingTransport: ScreenStudioHTTPTransport, @unchecked Sendable {
    let server: FakeScreenStudioServer
    private let lock = NSLock()
    private var step: String?
    private var cancelTask: (@Sendable () -> Void)?
    private var fired = 0
    private var heldStep: String?
    private var held = 0

    init(_ server: FakeScreenStudioServer) {
        self.server = server
    }

    var cancellations: Int {
        lock.lock(); defer { lock.unlock() }
        return fired
    }

    func cancel<Success: Sendable, Failure: Error>(_ task: Task<Success, Failure>, after step: String) {
        lock.lock(); defer { lock.unlock() }
        self.step = step
        cancelTask = { task.cancel() }
    }

    var heldRequests: Int {
        lock.lock(); defer { lock.unlock() }
        return held
    }

    func hold(_ step: String) {
        lock.lock(); defer { lock.unlock() }
        heldStep = step
    }

    func send(_ request: ScreenStudioHTTPRequest) async throws -> ScreenStudioHTTPResponse {
        let object = (try? JSONSerialization.jsonObject(with: request.body)) as? [String: Any]
        let method = object?["method"] as? String
        let tool = (object?["params"] as? [String: Any])?["name"] as? String
        if countHold(method: method, tool: tool) {
            // Ends with CancellationError when the task is cancelled; never forwards a cancelled request.
            try await Task.sleep(nanoseconds: 30_000_000_000)
        }
        let response = try await server.send(request)
        takeTrigger(method: method, tool: tool)?()
        return response
    }

    private static func matches(_ step: String?, method: String?, tool: String?) -> Bool {
        guard let step else { return false }
        return step == method || (method == "tools/call" && step == tool)
    }

    private func countHold(method: String?, tool: String?) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard Self.matches(heldStep, method: method, tool: tool) else { return false }
        held += 1
        return true
    }

    private func takeTrigger(method: String?, tool: String?) -> (@Sendable () -> Void)? {
        lock.lock(); defer { lock.unlock() }
        guard Self.matches(step, method: method, tool: tool) else { return nil }
        self.step = nil
        fired += 1
        let action = cancelTask
        cancelTask = nil
        return action
    }
}
