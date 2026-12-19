import CoreGraphics
import XCTest
@testable import Glide

@MainActor
final class ScreenStudioControlTests: XCTestCase {

    private var server: FakeScreenStudioServer!
    private var launcher: FakeScreenStudioLauncher!
    private var control: ScreenStudioControl!

    override func setUp() async throws {
        usePolishInterface()
        server = FakeScreenStudioServer()
        launcher = FakeScreenStudioLauncher()
        control = ScreenStudioControl(transport: server, launcher: launcher, timeouts: .fast)
    }

    private func assertThrows(_ expected: ScreenStudioError, _ body: () async throws -> String,
                              file: StaticString = #filePath, line: UInt = #line) async {
        do {
            let output = try await body()
            XCTFail("Expected \(expected), got output: \(output)", file: file, line: line)
        } catch let error as ScreenStudioError {
            XCTAssertEqual(error, expected, file: file, line: line)
            XCTAssertFalse((error.errorDescription ?? "").isEmpty, file: file, line: line)
        } catch {
            XCTFail("Unexpected error \(error)", file: file, line: line)
        }
    }

    private func thrownError(_ body: () async throws -> String) async -> ScreenStudioError? {
        do { _ = try await body(); return nil } catch { return error as? ScreenStudioError }
    }

    // MARK: start

    func testStartFromIdleRecordsDisplayUnderCursorWithPickedDevices() async throws {
        let output = try await control.perform(.start)

        XCTAssertEqual(server.toolCalls, ["recording_get_state", "app_permissions_get", "recording_start"])
        let arguments = try XCTUnwrap(server.arguments(of: "recording_start"))
        XCTAssertEqual(arguments["source"] as? [String: String], ["type": "display"])
        XCTAssertNil(arguments["cameraDeviceId"], "picked camera: argument left out")
        XCTAssertNil(arguments["microphoneDeviceId"])
        XCTAssertNil(arguments["systemAudio"])
        XCTAssertEqual(Set(arguments.keys), ["source"])
        XCTAssertEqual(output, "Nagrywanie Screen Studio rozpoczęte (ekran pod kursorem).")
        XCTAssertEqual(server.phase, "recording")
        XCTAssertTrue(launcher.launches.isEmpty)
    }

    func testStartRefusesSecondRecording() async {
        server.phase = "recording"
        server.elapsedMs = 83_000
        let error = await thrownError { try await self.control.perform(.start) }
        guard case .invalidState(let message)? = error else { return XCTFail("\(String(describing: error))") }
        XCTAssertTrue(message.contains("1:23"), message)
        XCTAssertEqual(server.toolCalls, ["recording_get_state"])
    }

    func testStartRefusesWhilePaused() async {
        server.phase = "paused"
        let error = await thrownError { try await self.control.perform(.start) }
        guard case .invalidState? = error else { return XCTFail("\(String(describing: error))") }
        XCTAssertFalse(server.toolCalls.contains("recording_start"))
    }

    func testStartRefusesUnknownState() async {
        server.phase = "countdown"
        let error = await thrownError { try await self.control.perform(.start) }
        guard case .invalidState(let message)? = error else { return XCTFail("\(String(describing: error))") }
        XCTAssertTrue(message.contains("countdown"))
        XCTAssertFalse(server.toolCalls.contains("recording_start"))
    }

    func testStartWithoutScreenRecordingPermissionNamesIt() async {
        server.permissions = ["isScreenRecordingAllowed": false, "isAccessibilityAllowed": true, "canRecord": false]
        let error = await thrownError { try await self.control.perform(.start) }
        guard case .permissionNeeded(let message)? = error else { return XCTFail("\(String(describing: error))") }
        XCTAssertTrue(message.contains("Nagrywanie ekranu"), message)
        XCTAssertFalse(message.contains("Dostępność"), message)
        XCTAssertTrue(message.contains("Ustawieniach systemowych"), message)
        XCTAssertFalse(server.toolCalls.contains("recording_start"))
    }

    func testStartWithoutAccessibilityNamesIt() async {
        server.permissions = ["isScreenRecordingAllowed": true, "isAccessibilityAllowed": false, "canRecord": false]
        let error = await thrownError { try await self.control.perform(.start) }
        guard case .permissionNeeded(let message)? = error else { return XCTFail("\(String(describing: error))") }
        XCTAssertTrue(message.contains("Dostępność"), message)
    }

    func testStartConsentRefusedByToolBecomesPermissionMessage() async {
        server.toolErrors["recording_start"] = "The user did not approve this agent (permission denied)."
        let error = await thrownError { try await self.control.perform(.start) }
        guard case .permissionNeeded(let message)? = error else { return XCTFail("\(String(describing: error))") }
        XCTAssertTrue(message.contains("permission denied"), message)
        XCTAssertTrue(message.contains("Zatwierdź"), message)
        XCTAssertEqual(server.toolCalls.filter { $0 == "recording_start" }.count, 1)
    }

    func testStartTimeoutIsNotRetried() async {
        server.hangingTools = ["recording_start"]
        await assertThrows(.noResponse(action: "rozpocznij nagrywanie", seconds: 0)) {
            try await self.control.perform(.start)
        }
        XCTAssertEqual(server.toolCalls.filter { $0 == "recording_start" }.count, 1)
    }

    func testStartConnectionDropIsNotRetried() async {
        server.droppingTools = ["recording_start"]
        await assertThrows(.interrupted(action: "rozpocznij nagrywanie")) { try await self.control.perform(.start) }
        XCTAssertEqual(server.toolCalls.filter { $0 == "recording_start" }.count, 1)
    }

    func testStartLaunchesScreenStudioWhenNotRunning() async throws {
        server.online = false
        launcher.isRunning = false
        let server = self.server!
        launcher.onLaunch = { server.online = true }

        let output = try await control.perform(.start)

        XCTAssertEqual(launcher.launches, [false], "launched once, in the background")
        XCTAssertEqual(server.toolCalls, ["recording_get_state", "app_permissions_get", "recording_start"])
        XCTAssertTrue(output.contains("rozpoczęte"))
    }

    func testStartReportsUnavailableMCPAfterLaunchWait() async {
        server.online = false
        launcher.isRunning = false
        await assertThrows(.mcpUnavailable) { try await self.control.perform(.start) }
        XCTAssertEqual(launcher.launches.count, 1)
        XCTAssertTrue(server.toolCalls.isEmpty)
    }

    func testRunningAppWithoutMCPIsNotRelaunched() async {
        server.online = false
        launcher.isRunning = true
        await assertThrows(.mcpUnavailable) { try await self.control.perform(.start) }
        XCTAssertTrue(launcher.launches.isEmpty)
    }

    func testStartWhenNotInstalled() async {
        server.online = false
        launcher.isRunning = false
        launcher.isInstalled = false
        await assertThrows(.notInstalled) { try await self.control.perform(.start) }
        XCTAssertTrue(launcher.launches.isEmpty)
    }

    // MARK: start test area

    func testStartTestAreaSendsAreaAndNullDevices() async throws {
        let output = try await control.startTestArea(CGRect(x: 100, y: 120, width: 400, height: 300))

        let arguments = try XCTUnwrap(server.arguments(of: "recording_start"))
        let source = try XCTUnwrap(arguments["source"] as? [String: Any])
        XCTAssertEqual(source["type"] as? String, "area")
        let bounds = try XCTUnwrap(source["bounds"] as? [String: Double])
        XCTAssertEqual(bounds, ["x": 100, "y": 120, "width": 400, "height": 300])
        XCTAssertTrue(arguments["cameraDeviceId"] is NSNull)
        XCTAssertTrue(arguments["microphoneDeviceId"] is NSNull)
        XCTAssertTrue(arguments["systemAudio"] is NSNull)
        XCTAssertEqual(output, "Nagrywanie Screen Studio rozpoczęte (obszar 400×300, bez kamery, mikrofonu i dźwięku systemu).")
    }

    func testStartTestAreaOnSecondaryDisplayAboveMain() async throws {
        // The secondary display starts at y = -378 (top-left origin, y down).
        _ = try await control.startTestArea(CGRect(x: 2700, y: -300, width: 200, height: 200))
        XCTAssertEqual(server.toolCalls.last, "recording_start")
    }

    func testStartTestAreaRejectsEmptyOrOffscreenBounds() async {
        for rect in [CGRect(x: 0, y: 0, width: 0, height: 100),
                     CGRect(x: 10_000, y: 10_000, width: 100, height: 100),
                     CGRect(x: CGFloat.nan, y: 0, width: 100, height: 100)] {
            await assertThrows(.invalidArea) { try await self.control.startTestArea(rect) }
        }
        XCTAssertFalse(server.toolCalls.contains("recording_start"))
    }

    func testStartTestAreaRefusesSecondRecording() async {
        server.phase = "recording"
        let error = await thrownError { try await self.control.startTestArea(CGRect(x: 0, y: 0, width: 100, height: 100)) }
        guard case .invalidState? = error else { return XCTFail("\(String(describing: error))") }
        XCTAssertFalse(server.toolCalls.contains("recording_start"))
    }

    // MARK: pause / resume / marker / finish

    func testPauseOnlyWhileRecording() async throws {
        server.phase = "recording"
        server.elapsedMs = 65_000
        let out1 = try await control.perform(.pause)
        XCTAssertEqual(out1, "Nagrywanie wstrzymane (1:05).")
        XCTAssertEqual(server.toolCalls, ["recording_get_state", "recording_pause"])

        let out2 = try await control.perform(.pause)
        XCTAssertEqual(out2, "Nagrywanie już jest wstrzymane (1:05).")
        XCTAssertEqual(server.toolCalls.filter { $0 == "recording_pause" }.count, 1, "no second pause")

        server.phase = "idle"
        let error = await thrownError { try await self.control.perform(.pause) }
        guard case .invalidState? = error else { return XCTFail("\(String(describing: error))") }
    }

    func testResumeOnlyWhilePaused() async throws {
        server.phase = "paused"
        let out3 = try await control.perform(.resume)
        XCTAssertEqual(out3, "Nagrywanie wznowione.")
        XCTAssertEqual(server.toolCalls, ["recording_get_state", "recording_resume"])
        let out4 = try await control.perform(.resume)
        XCTAssertTrue(out4.hasPrefix("Nagrywanie już trwa"))
        XCTAssertEqual(server.toolCalls.filter { $0 == "recording_resume" }.count, 1)

        server.phase = "idle"
        let error = await thrownError { try await self.control.perform(.resume) }
        guard case .invalidState? = error else { return XCTFail("\(String(describing: error))") }
    }

    func testMarkerOnlyWhileRecording() async throws {
        server.phase = "recording"
        server.elapsedMs = 3_723_000
        server.markerCount = 2
        let out5 = try await control.perform(.marker)
        XCTAssertEqual(out5, "Marker 3 dodany (1:02:03).")
        XCTAssertEqual(server.toolCalls, ["recording_get_state", "recording_add_marker"])

        server.phase = "paused"
        var error = await thrownError { try await self.control.perform(.marker) }
        guard case .invalidState? = error else { return XCTFail("\(String(describing: error))") }
        server.phase = "idle"
        error = await thrownError { try await self.control.perform(.marker) }
        guard case .invalidState? = error else { return XCTFail("\(String(describing: error))") }
        XCTAssertEqual(server.toolCalls.filter { $0 == "recording_add_marker" }.count, 1)
    }

    func testFinishFromRecordingAndPaused() async throws {
        server.phase = "paused"
        server.elapsedMs = 90_000
        let output = try await control.perform(.finish)
        XCTAssertEqual(output, "Nagrywanie zakończone (1:30). Projekt „Demo 2026-12-18” otwarty w Screen Studio.")
        XCTAssertEqual(server.toolCalls, ["recording_get_state", "recording_finish"])

        server.phase = "recording"
        server.finishResult = ["projectPath": NSNull()]
        let out6 = try await control.perform(.finish)
        XCTAssertTrue(out6.contains("nie utworzyło projektu"))
    }

    func testFinishWhenIdleDoesNothing() async {
        let error = await thrownError { try await self.control.perform(.finish) }
        guard case .invalidState? = error else { return XCTFail("\(String(describing: error))") }
        XCTAssertEqual(server.toolCalls, ["recording_get_state"])
    }

    func testFinishTimeoutIsNotRetried() async {
        server.phase = "recording"
        server.hangingTools = ["recording_finish"]
        await assertThrows(.noResponse(action: "zakończ nagrywanie", seconds: 0)) { try await self.control.perform(.finish) }
        XCTAssertEqual(server.toolCalls.filter { $0 == "recording_finish" }.count, 1)
    }

    func testCommandsOtherThanStartAndOpenControlsNeverLaunch() async {
        server.online = false
        launcher.isRunning = false
        for command: ScreenStudioCommand in [.pause, .resume, .marker, .finish, .status] {
            await assertThrows(.appNotRunning) { try await self.control.perform(command) }
        }
        XCTAssertTrue(launcher.launches.isEmpty)
    }

    // MARK: status / open controls

    func testStatusDescribesEachPhaseWithoutPrivateWindowContent() async throws {
        var active: [Bool] = []
        control.onRecordingStatus = { active.append($0) }
        let out7 = try await control.perform(.status)
        XCTAssertEqual(out7, "Screen Studio nic nie nagrywa.")
        server.isCaptureOpen = true
        let out8 = try await control.perform(.status)
        XCTAssertEqual(out8, "Screen Studio nic nie nagrywa. Panel nagrywania jest otwarty.")
        server.phase = "recording"; server.elapsedMs = 42_000; server.markerCount = 1
        let recording = try await control.perform(.status)
        XCTAssertEqual(recording, "Screen Studio nagrywa: 0:42, 1 marker.")
        server.phase = "paused"; server.markerCount = 3
        let out9 = try await control.perform(.status)
        XCTAssertEqual(out9, "Nagrywanie wstrzymane na 0:42, markery: 3.")
        XCTAssertFalse(recording.contains(server.privateWindowTitle))
        XCTAssertEqual(Set(server.toolCalls), ["recording_get_state"], "status only reads")
        XCTAssertEqual(active, [false, false, true, true])
    }

    func testOpenControlsLaunchesInForegroundAndOpensCapture() async throws {
        server.online = false
        launcher.isRunning = false
        let server = self.server!
        launcher.onLaunch = { server.online = true }

        let out10 = try await control.perform(.openControls)
        XCTAssertEqual(out10, "Otworzyłem panel nagrywania Screen Studio.")
        XCTAssertEqual(launcher.launches, [true])
        XCTAssertEqual(server.toolCalls, ["recording_get_state", "recording_open_capture"])
    }

    func testOpenControlsRefusedWhileRecording() async {
        server.phase = "recording"
        let error = await thrownError { try await self.control.perform(.openControls) }
        guard case .invalidState? = error else { return XCTFail("\(String(describing: error))") }
        XCTAssertFalse(server.toolCalls.contains("recording_open_capture"))
    }

    // MARK: concurrency and sessions

    func testSecondCommandWhileFirstRunsIsRefused() async throws {
        server.hangingTools = ["recording_start"]
        let first = Task { try await self.control.perform(.start) }
        // Let the first command reach recording_start.
        for _ in 0..<200 where !server.toolCalls.contains("recording_start") {
            try await Task.sleep(nanoseconds: 2_000_000)
        }
        await assertThrows(.busy) { try await self.control.perform(.start) }
        await assertThrows(.busy) { try await self.control.startTestArea(CGRect(x: 0, y: 0, width: 10, height: 10)) }
        _ = try? await first.value
        XCTAssertEqual(server.toolCalls.filter { $0 == "recording_start" }.count, 1)
    }

    func testExpiredSessionRenewedForStateRead() async throws {
        _ = try await control.perform(.status)
        server.expireSessionBeforeNextCall = true
        server.phase = "recording"
        let out11 = try await control.perform(.status)
        XCTAssertTrue(out11.hasPrefix("Screen Studio nagrywa"))
        XCTAssertEqual(server.methods.filter { $0 == "initialize" }.count, 2)
    }

    func testDisplayUnderCursorOmitsDisplayId() {
        XCTAssertEqual(ScreenStudioRecordingSource.displayUnderCursor.json as? [String: String], ["type": "display"])
    }

    func testClockFormatting() {
        XCTAssertEqual(ScreenStudioControl.clock(nil), "0:00")
        XCTAssertEqual(ScreenStudioControl.clock(59_999), "0:59")
        XCTAssertEqual(ScreenStudioControl.clock(600_000), "10:00")
        XCTAssertEqual(ScreenStudioControl.clock(3_600_000), "1:00:00")
    }

    func testProjectPathKeys() {
        XCTAssertEqual(ScreenStudioControl.projectPath(in: ["path": "/a/B.screenstudio"]), "/a/B.screenstudio")
        XCTAssertEqual(ScreenStudioControl.projectPath(in: "/a/C.screenstudio"), "/a/C.screenstudio")
        XCTAssertNil(ScreenStudioControl.projectPath(in: ["projectPath": NSNull()]))
        XCTAssertNil(ScreenStudioControl.projectPath(in: "Recording finished"))
    }

    func testStateParsingIgnoresWindowsAndReadsDisplays() throws {
        let state = try ScreenStudioRecordingState(json: [
            "state": "paused", "elapsedMs": 1200, "markerCount": 2, "isCaptureOpen": false,
            "devices": ["displays": [["displayId": 1, "bounds": ["x": 2560, "y": -378, "width": 1728, "height": 1117]]],
                        "windows": [["title": "secret"]]],
        ])
        XCTAssertEqual(state, ScreenStudioRecordingState(phase: .paused, elapsedMs: 1200, markerCount: 2,
                                                         displays: [CGRect(x: 2560, y: -378, width: 1728, height: 1117)]))
        XCTAssertThrowsError(try ScreenStudioRecordingState(json: ["nope": 1]))
    }
}
