import Foundation
@testable import Glide

/// In-memory stand-in for Screen Studio's MCP server: answers initialize and tools/call over the
/// Streamable HTTP wire format (SSE bodies, Mcp-Session-Id) and keeps a small recording state machine.
final class FakeScreenStudioServer: ScreenStudioHTTPTransport, @unchecked Sendable {
    private let lock = NSLock()

    // Behaviour
    private var _online = true
    var online: Bool { get { locked { _online } } set { locked { _online = newValue } } }
    var serverName = "screen-studio"
    var useJSONContentType = false
    var expireSessionBeforeNextCall = false
    var toolErrors: [String: String] = [:]
    var hangingTools: Set<String> = []
    var droppingTools: Set<String> = []
    var finishResult: Any = ["projectPath": "/Users/test/Screen Studio Projects/Demo 2026-12-18.screenstudio"]
    var permissions: [String: Bool] = ["isScreenRecordingAllowed": true, "isAccessibilityAllowed": true, "canRecord": true]
    var statusOverride: Int?

    // Recording state
    var phase = "idle"
    var elapsedMs: Int? = nil
    var markerCount = 0
    var isCaptureOpen = false
    /// Sent as `recordingId` only when set; the modelled Screen Studio 4.2.1 state has no such field.
    var recordingId: Any? = nil
    let privateWindowTitle = "Bank - saldo konta 12 345 zł"

    // Observations
    private(set) var methods: [String] = []
    private(set) var toolCalls: [String] = []
    private(set) var toolArguments: [String: Data] = [:]
    private(set) var sessionHeaders: [String?] = []
    private(set) var protocolHeaders: [String?] = []
    private var sessionCounter = 0
    private var currentSession: String?

    private func locked<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock(); defer { lock.unlock() }
        return try body()
    }

    func arguments(of tool: String) -> [String: Any]? {
        guard let data = locked({ toolArguments[tool] }) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    func send(_ request: ScreenStudioHTTPRequest) async throws -> ScreenStudioHTTPResponse {
        let object = try JSONSerialization.jsonObject(with: request.body) as! [String: Any]
        let method = object["method"] as! String
        let id = object["id"] as? Int
        let params = object["params"] as? [String: Any] ?? [:]

        let action: () throws -> ScreenStudioHTTPResponse = { [self] in
            guard _online else { throw ScreenStudioTransportError.unreachable }
            methods.append(method)
            sessionHeaders.append(request.sessionID)
            protocolHeaders.append(request.protocolVersion)
            if let status = statusOverride { return ScreenStudioHTTPResponse(status: status, contentType: nil, sessionID: nil, body: Data()) }

            if method == "initialize" {
                sessionCounter += 1
                currentSession = "session-\(sessionCounter)"
                return reply(id: id!, result: [
                    "protocolVersion": "2025-03-26",
                    "capabilities": ["tools": [String: Any]()],
                    "serverInfo": ["name": serverName, "title": serverName == "screen-studio" ? "Screen Studio" : serverName,
                                   "version": "4.2.1-5132"],
                ], session: currentSession)
            }
            if method.hasPrefix("notifications/") {
                return ScreenStudioHTTPResponse(status: 202, contentType: nil, sessionID: nil, body: Data())
            }
            guard request.sessionID != nil, request.sessionID == currentSession else {
                return ScreenStudioHTTPResponse(status: 404, contentType: "text/plain", sessionID: nil, body: Data("Session not found".utf8))
            }
            if expireSessionBeforeNextCall {
                expireSessionBeforeNextCall = false
                currentSession = nil
                return ScreenStudioHTTPResponse(status: 404, contentType: "text/plain", sessionID: nil, body: Data("Session not found".utf8))
            }
            return ScreenStudioHTTPResponse(status: -1, contentType: nil, sessionID: nil, body: Data())
        }

        let first = try locked(action)
        if first.status != -1 { return first }

        // tools/call
        let name = params["name"] as! String
        let arguments = params["arguments"] ?? [String: Any]()
        locked {
            toolCalls.append(name)
            toolArguments[name] = try? JSONSerialization.data(withJSONObject: arguments)
        }
        if locked({ hangingTools.contains(name) }) {
            try await Task.sleep(nanoseconds: 30_000_000_000)
        }
        return try locked { () throws -> ScreenStudioHTTPResponse in
            if droppingTools.contains(name) { throw ScreenStudioTransportError.unreachable }
            if let error = toolErrors[name] {
                return reply(id: id!, result: ["content": [["type": "text", "text": error]], "isError": true])
            }
            let payload: Any
            switch name {
            case "recording_get_state":
                var state: [String: Any] = [
                    "state": phase, "isCaptureOpen": isCaptureOpen, "elapsedMs": elapsedMs.map { $0 as Any } ?? NSNull(),
                    "markerCount": markerCount, "systemAudio": "all",
                    "devices": [
                        "cameras": [["deviceId": "cam-1", "name": "Kamera FaceTime HD", "isSelected": true]],
                        "microphones": [["deviceId": "mic-1", "name": "MV7+", "isSelected": true]],
                        "displays": [
                            ["displayId": 2, "bounds": ["x": 0, "y": 0, "width": 2560, "height": 1440], "isMain": true],
                            ["displayId": 1, "bounds": ["x": 2560, "y": -378, "width": 1728, "height": 1117], "isMain": false],
                        ],
                        "windows": [["windowId": 504, "appName": "Bank", "bundleId": "com.bank", "title": privateWindowTitle]],
                        "externalDevices": [Any](),
                    ],
                ]
                if let recordingId { state["recordingId"] = recordingId }
                payload = state
            case "app_permissions_get":
                payload = permissions
            case "recording_start":
                phase = "recording"; elapsedMs = 0; markerCount = 0
                payload = ["state": "recording"]
            case "recording_pause":
                phase = "paused"; payload = ["state": "paused"]
            case "recording_resume":
                phase = "recording"; payload = ["state": "recording"]
            case "recording_add_marker":
                markerCount += 1; payload = ["markerCount": markerCount]
            case "recording_finish":
                phase = "idle"; payload = finishResult
            case "recording_open_capture":
                isCaptureOpen = true; payload = ["isCaptureOpen": true]
            default:
                return reply(id: id!, error: "Unknown tool \(name)")
            }
            let text = String(data: try JSONSerialization.data(withJSONObject: payload, options: [.fragmentsAllowed]), encoding: .utf8)!
            return reply(id: id!, result: ["content": [["type": "text", "text": text]]])
        }
    }

    private func reply(id: Int, result: [String: Any]? = nil, error: String? = nil, session: String? = nil) -> ScreenStudioHTTPResponse {
        var message: [String: Any] = ["jsonrpc": "2.0", "id": id]
        if let result { message["result"] = result }
        if let error { message["error"] = ["code": -32602, "message": error] }
        let json = String(data: try! JSONSerialization.data(withJSONObject: message), encoding: .utf8)!
        if useJSONContentType {
            return ScreenStudioHTTPResponse(status: 200, contentType: "application/json", sessionID: session, body: Data(json.utf8))
        }
        // A progress notification first, like a long-running tool may send, then the response.
        let sse = "event: message\ndata: {\"jsonrpc\":\"2.0\",\"method\":\"notifications/progress\",\"params\":{\"progress\":1}}\n\nevent: message\ndata: \(json)\n\n"
        return ScreenStudioHTTPResponse(status: 200, contentType: "text/event-stream", sessionID: session, body: Data(sse.utf8))
    }
}

@MainActor
final class FakeScreenStudioLauncher: ScreenStudioAppLauncher {
    var isInstalled = true
    var isRunning = true
    private(set) var launches: [Bool] = []
    var onLaunch: () -> Void = {}

    func launch(activate: Bool) async throws {
        launches.append(activate)
        isRunning = true
        onLaunch()
    }
}

extension ScreenStudioTimeouts {
    static let fast = ScreenStudioTimeouts(connect: 0.5, read: 0.5, control: 0.3, start: 0.3, finish: 0.3,
                                           launchWait: 0.6, launchPoll: 0.02)
}
