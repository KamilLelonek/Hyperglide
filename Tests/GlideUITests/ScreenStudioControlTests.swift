import CoreGraphics
import GlideCore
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

    // MARK: confirming every change (approve given)

    private struct Denied: Error {}

    /// Counts questions and records what Screen Studio had received when each was asked.
    @MainActor
    private final class ApprovalProbe {
        var asked = 0
        var callsWhenAsked: [[String]] = []
        var launchesWhenAsked: [[Bool]] = []
        var duringQuestion: () throws -> Void = {}

        func approval(_ server: FakeScreenStudioServer, _ launcher: FakeScreenStudioLauncher) -> ScreenStudioControl.Approval {
            { [self] in
                asked += 1
                callsWhenAsked.append(server.toolCalls)
                launchesWhenAsked.append(launcher.launches)
                try duringQuestion()
            }
        }
    }

    private static let changeCases: [(ScreenStudioCommand, String, String)] = [
        (.pause, "recording", "recording_pause"), (.resume, "paused", "recording_resume"),
        (.marker, "recording", "recording_add_marker"), (.finish, "recording", "recording_finish"),
        (.finish, "paused", "recording_finish"),
    ]

    private var stoppedChanged: ScreenStudioError { .invalidState(L10n.tr("risk.consent.stopped_changed")) }
    private var stoppedUnverifiable: ScreenStudioError { .invalidState(L10n.tr("risk.consent.stopped_unverifiable")) }

    func testConfirmModeAsksOnceThenActsOnSameRecording() async throws {
        for (command, phase, tool) in Self.changeCases {
            let server = FakeScreenStudioServer()
            server.phase = phase
            server.recordingId = "rec-A"
            let control = ScreenStudioControl(transport: server, launcher: launcher, timeouts: .fast)
            let probe = ApprovalProbe()

            _ = try await control.perform(command, approve: probe.approval(server, launcher))

            XCTAssertEqual(probe.asked, 1, "\(command)")
            XCTAssertEqual(probe.callsWhenAsked, [["recording_get_state"]], "\(command): asked after the recording was known")
            XCTAssertEqual(server.toolCalls, ["recording_get_state", "recording_get_state", tool],
                           "\(command): read again after the yes, then acted once")
        }
        XCTAssertTrue(launcher.launches.isEmpty)
    }

    func testConfirmModeNumericRecordingIdCounts() async throws {
        server.phase = "recording"
        server.recordingId = 7
        let probe = ApprovalProbe()
        _ = try await control.perform(.finish, approve: probe.approval(server, launcher))
        XCTAssertEqual(probe.asked, 1)
        XCTAssertEqual(server.toolCalls.last, "recording_finish")
    }

    func testConfirmModeRecordingReplacedDuringQuestionStopsCommand() async {
        for (command, phase, tool) in Self.changeCases {
            let server = FakeScreenStudioServer()
            server.phase = phase
            server.recordingId = "rec-A"
            server.markerCount = 1
            let control = ScreenStudioControl(transport: server, launcher: launcher, timeouts: .fast)
            let probe = ApprovalProbe()
            // Recording A ends and B starts in the same phase while the question is open.
            probe.duringQuestion = { server.recordingId = "rec-B"; server.elapsedMs = 0; server.markerCount = 0 }

            await assertThrows(stoppedChanged) { try await control.perform(command, approve: probe.approval(server, self.launcher)) }

            XCTAssertEqual(probe.asked, 1, "\(command)")
            XCTAssertFalse(server.toolCalls.contains(tool), "\(command): B is never touched")
            XCTAssertEqual(server.toolCalls, ["recording_get_state", "recording_get_state"], "\(command): nothing retried")
            XCTAssertEqual(server.phase, phase, "\(command)")
            XCTAssertEqual(server.markerCount, 0, "\(command)")
        }
    }

    func testConfirmModePhaseChangedDuringQuestionStopsCommand() async {
        let cases: [(ScreenStudioCommand, String, String, String)] = [
            (.pause, "recording", "paused", "recording_pause"), (.resume, "paused", "recording", "recording_resume"),
            (.marker, "recording", "paused", "recording_add_marker"), (.finish, "recording", "idle", "recording_finish"),
        ]
        for (command, before, after, tool) in cases {
            let server = FakeScreenStudioServer()
            server.phase = before
            server.recordingId = "rec-A"
            let control = ScreenStudioControl(transport: server, launcher: launcher, timeouts: .fast)
            let probe = ApprovalProbe()
            probe.duringQuestion = { server.phase = after }

            await assertThrows(stoppedChanged) { try await control.perform(command, approve: probe.approval(server, self.launcher)) }
            XCTAssertFalse(server.toolCalls.contains(tool), "\(command)")
            XCTAssertEqual(server.phase, after, "\(command)")
        }
    }

    func testConfirmModeWithoutRecordingIdRefusesWithoutAsking() async {
        for (command, phase, tool) in Self.changeCases {
            for missing: Any? in [nil, "", "   ", true, NSNull()] {
                let server = FakeScreenStudioServer()
                server.phase = phase
                server.recordingId = missing
                let control = ScreenStudioControl(transport: server, launcher: launcher, timeouts: .fast)
                let probe = ApprovalProbe()

                await assertThrows(stoppedUnverifiable) { try await control.perform(command, approve: probe.approval(server, self.launcher)) }
                XCTAssertEqual(probe.asked, 0, "\(command) \(String(describing: missing)): no question without an identifier")
                XCTAssertEqual(server.toolCalls, ["recording_get_state"], "\(command)")
                XCTAssertFalse(server.toolCalls.contains(tool))
                XCTAssertEqual(server.phase, phase)
            }
        }
    }

    func testConfirmModeIdentifierGoneAfterQuestionStopsCommand() async {
        server.phase = "recording"
        server.recordingId = "rec-A"
        let server = self.server!
        let probe = ApprovalProbe()
        probe.duringQuestion = { server.recordingId = nil }

        await assertThrows(stoppedUnverifiable) { try await self.control.perform(.finish, approve: probe.approval(server, self.launcher)) }
        XCTAssertEqual(probe.asked, 1)
        XCTAssertFalse(server.toolCalls.contains("recording_finish"))
        XCTAssertEqual(server.phase, "recording")
    }

    func testConfirmModeDenialChangesNothing() async throws {
        for (command, phase, tool) in Self.changeCases {
            let server = FakeScreenStudioServer()
            server.phase = phase
            server.recordingId = "rec-A"
            let control = ScreenStudioControl(transport: server, launcher: launcher, timeouts: .fast)
            let probe = ApprovalProbe()
            probe.duringQuestion = { throw Denied() }
            do {
                let output = try await control.perform(command, approve: probe.approval(server, launcher))
                XCTFail("\(command): expected denial, got \(output)")
            } catch is Denied {
            } catch {
                XCTFail("\(command): expected denial, got \(error)")
            }
            XCTAssertEqual(server.toolCalls, ["recording_get_state"], "\(command): no second read, no \(tool)")
            XCTAssertEqual(server.phase, phase)

            // The gate was released: the next confirmed command runs on the same control.
            _ = try await control.perform(command, approve: ApprovalProbe().approval(server, launcher))
            XCTAssertEqual(server.toolCalls.last, tool, "\(command)")
        }
    }

    func testConfirmModeCancelledDuringQuestionChangesNothing() async {
        server.phase = "recording"
        server.recordingId = "rec-A"
        let server = self.server!
        var task: Task<String, Error>?
        let probe = ApprovalProbe()
        probe.duringQuestion = { task?.cancel() }
        let control = self.control!
        let approval = probe.approval(server, launcher)
        task = Task { try await control.perform(.finish, approve: approval) }

        await assertCancelled(task!)
        XCTAssertEqual(server.toolCalls, ["recording_get_state"], "no read or finish after Stop")
        XCTAssertEqual(server.phase, "recording")
    }

    func testConfirmModeOpenControlsAsksBeforeLaunchAndOpen() async throws {
        server.online = false
        launcher.isRunning = false
        let server = self.server!
        launcher.onLaunch = { server.online = true }
        let probe = ApprovalProbe()

        let output = try await control.perform(.openControls, approve: probe.approval(server, launcher))

        XCTAssertEqual(output, "Otworzyłem panel nagrywania Screen Studio.")
        XCTAssertEqual(probe.asked, 1)
        XCTAssertEqual(probe.launchesWhenAsked, [[]], "nothing launched before the yes")
        XCTAssertEqual(probe.callsWhenAsked, [[]])
        XCTAssertEqual(launcher.launches, [true])
        XCTAssertEqual(server.toolCalls, ["recording_get_state", "recording_open_capture"])
    }

    func testConfirmModeOpenControlsRunningAppReadsAskThenRereads() async throws {
        let probe = ApprovalProbe()
        _ = try await control.perform(.openControls, approve: probe.approval(server, launcher))
        XCTAssertEqual(probe.callsWhenAsked, [["recording_get_state"]])
        XCTAssertEqual(server.toolCalls, ["recording_get_state", "recording_get_state", "recording_open_capture"])
        XCTAssertTrue(launcher.launches.isEmpty)
    }

    func testConfirmModeOpenControlsRecordingStartedDuringQuestionIsRefused() async {
        let server = self.server!
        let probe = ApprovalProbe()
        probe.duringQuestion = { server.phase = "recording" }
        let error = await thrownError { try await self.control.perform(.openControls, approve: probe.approval(server, self.launcher)) }
        guard case .invalidState? = error else { return XCTFail("\(String(describing: error))") }
        XCTAssertFalse(server.toolCalls.contains("recording_open_capture"))
        XCTAssertFalse(server.isCaptureOpen)
    }

    func testConfirmModeOpenControlsBusyRefusedWithoutAsking() async {
        server.phase = "recording"
        let probe = ApprovalProbe()
        let error = await thrownError { try await self.control.perform(.openControls, approve: probe.approval(self.server, self.launcher)) }
        guard case .invalidState? = error else { return XCTFail("\(String(describing: error))") }
        XCTAssertEqual(probe.asked, 0)
        XCTAssertEqual(server.toolCalls, ["recording_get_state"])
    }

    func testConfirmModeOpenControlsDeniedLaunchesAndOpensNothing() async {
        server.online = false
        launcher.isRunning = false
        let server = self.server!
        launcher.onLaunch = { server.online = true }
        let probe = ApprovalProbe()
        probe.duringQuestion = { throw Denied() }
        do {
            _ = try await control.perform(.openControls, approve: probe.approval(server, launcher))
            XCTFail("expected denial")
        } catch is Denied {
        } catch {
            XCTFail("expected denial, got \(error)")
        }
        XCTAssertTrue(launcher.launches.isEmpty)
        XCTAssertFalse(server.toolCalls.contains("recording_open_capture"))
    }

    func testConfirmModeNeverAsksForStartOrStatus() async throws {
        let probe = ApprovalProbe()
        let approval = probe.approval(server, launcher)
        _ = try await control.perform(.status, approve: approval)
        _ = try await control.perform(.start, approve: approval)
        _ = try await control.perform(.status, approve: approval)
        XCTAssertEqual(probe.asked, 0)
        XCTAssertEqual(server.toolCalls, ["recording_get_state", "recording_get_state", "app_permissions_get",
                                          "recording_start", "recording_get_state"])
    }

    func testWithoutApprovalRecordingIdIsIgnored() async throws {
        server.phase = "recording"
        server.recordingId = "rec-A"
        _ = try await control.perform(.pause)
        XCTAssertEqual(server.toolCalls, ["recording_get_state", "recording_pause"], "one read, as before")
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

    // MARK: cancellation (Stop or a mode change cancels the awaiting task)

    /// Long limits, so a test's own cancellation always comes before any deadline.
    private static let patient = ScreenStudioTimeouts(connect: 5, read: 5, control: 5, start: 5, finish: 5,
                                                      launchWait: 5, launchPoll: 0.02)

    private func assertCancelled(_ task: Task<String, Error>, _ message: String = "",
                                 file: StaticString = #filePath, line: UInt = #line) async {
        do {
            let output = try await task.value
            XCTFail("expected CancellationError, got output: \(output) \(message)", file: file, line: line)
        } catch is CancellationError {
        } catch {
            XCTFail("expected CancellationError, got \(error) \(message)", file: file, line: line)
        }
    }

    func testCancelledCommandSendsNothingAndLeavesGateFree() async throws {
        let task = Task { try await self.control.perform(.start) }
        task.cancel()

        await assertCancelled(task)
        XCTAssertTrue(server.methods.isEmpty, "no initialize, read or start")
        XCTAssertTrue(launcher.launches.isEmpty)
        let output = try await control.perform(.status)
        XCTAssertEqual(output, "Screen Studio nic nie nagrywa.")
    }

    func testLateReadAfterCancellationStartsNoRecording() async {
        for step in ["recording_get_state", "app_permissions_get"] {
            let server = FakeScreenStudioServer()
            let transport = ScreenStudioCancellingTransport(server)
            let control = ScreenStudioControl(transport: transport, launcher: launcher, timeouts: .fast)
            let task = Task { try await control.perform(.start) }
            transport.cancel(task, after: step)

            await assertCancelled(task, step)
            XCTAssertEqual(transport.cancellations, 1, step)
            XCTAssertEqual(server.toolCalls.last, step, step)
            XCTAssertFalse(server.toolCalls.contains("recording_start"), step)
            XCTAssertEqual(server.phase, "idle", step)
        }
        XCTAssertTrue(launcher.launches.isEmpty)
    }

    func testLateStateReadAfterCancellationChangesNothing() async {
        let cases: [(ScreenStudioCommand, String)] = [
            (.pause, "recording"), (.resume, "paused"), (.marker, "recording"), (.finish, "recording"),
            (.openControls, "idle"), (.status, "recording"),
        ]
        var reported: [Bool] = []
        for (command, phase) in cases {
            let server = FakeScreenStudioServer()
            server.phase = phase
            let transport = ScreenStudioCancellingTransport(server)
            let control = ScreenStudioControl(transport: transport, launcher: launcher, timeouts: .fast)
            control.onRecordingStatus = { reported.append($0) }
            let task = Task { try await control.perform(command) }
            transport.cancel(task, after: "recording_get_state")

            await assertCancelled(task, "\(command)")
            XCTAssertEqual(transport.cancellations, 1, "\(command)")
            XCTAssertEqual(server.toolCalls, ["recording_get_state"], "\(command): no control tool after cancellation")
            XCTAssertEqual(server.phase, phase, "\(command)")
            XCTAssertEqual(server.markerCount, 0, "\(command)")
            XCTAssertFalse(server.isCaptureOpen, "\(command)")
        }
        XCTAssertTrue(reported.isEmpty, "a cancelled status reports nothing")
        XCTAssertTrue(launcher.launches.isEmpty)
    }

    func testCancellationDuringLaunchSendsNothingAfterIt() async {
        server.online = false
        launcher.isRunning = false
        let server = self.server!
        var task: Task<String, Error>?
        launcher.onLaunch = {
            server.online = true
            task?.cancel()
        }
        let control = self.control!
        task = Task { try await control.perform(.start) }

        await assertCancelled(task!)
        XCTAssertEqual(launcher.launches, [false], "launched once, never again")
        XCTAssertTrue(server.methods.isEmpty, "no initialize, read or start after the launch")
        XCTAssertEqual(server.phase, "idle")
    }

    func testCancellationStopsWaitingForLaunchedApp() async throws {
        server.online = false
        launcher.isRunning = false
        let server = self.server!
        let transport = ScreenStudioCancellingTransport(server)
        // From the launch on, every poll (initialize) is held until cancelled.
        launcher.onLaunch = {
            server.online = true
            transport.hold("initialize")
        }
        // Without cancellation the poll would end only at its 5 s limit and the wait at 30 s.
        let timeouts = ScreenStudioTimeouts(connect: 5, read: 5, control: 5, start: 5, finish: 5,
                                            launchWait: 30, launchPoll: 0.02)
        let control = ScreenStudioControl(transport: transport, launcher: launcher, timeouts: timeouts)
        let task = Task { try await control.perform(.start) }
        for _ in 0..<2500 where transport.heldRequests == 0 {
            try await Task.sleep(nanoseconds: 2_000_000)
        }
        XCTAssertEqual(transport.heldRequests, 1, "the first poll after the launch is held")
        let cancelledAt = Date()
        task.cancel()

        await assertCancelled(task)
        XCTAssertLessThan(Date().timeIntervalSince(cancelledAt), 4, "ended by cancellation, not by the 5 s poll limit")
        XCTAssertEqual(transport.heldRequests, 1, "no poll after cancellation")
        XCTAssertTrue(server.methods.isEmpty, "the held poll was never forwarded")
        XCTAssertEqual(launcher.launches, [false])
        XCTAssertEqual(server.phase, "idle")
    }

    func testStartCancelledInFlightIsNotRepeatedAndFreesGate() async throws {
        let control = ScreenStudioControl(transport: server, launcher: launcher, timeouts: Self.patient)
        server.hangingTools = ["recording_start"]
        let task = Task { try await control.perform(.start) }
        for _ in 0..<500 where !server.toolCalls.contains("recording_start") {
            try await Task.sleep(nanoseconds: 2_000_000)
        }
        XCTAssertTrue(server.toolCalls.contains("recording_start"), "the start reached Screen Studio")
        task.cancel()

        await assertCancelled(task)
        server.hangingTools = []
        _ = try await control.perform(.status)
        XCTAssertEqual(server.toolCalls.filter { $0 == "recording_start" }.count, 1, "sent once, never repeated")
        XCTAssertFalse(server.toolCalls.contains("recording_finish"), "no automatic Stop")
        XCTAssertEqual(server.toolCalls.last, "recording_get_state", "the gate was released for the next command")
        XCTAssertTrue(launcher.launches.isEmpty)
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

    func testStateParsingReadsOnlyAnExplicitRecordingId() throws {
        func id(_ value: Any?) throws -> String? {
            var json: [String: Any] = ["state": "recording", "elapsedMs": 5000, "markerCount": 1]
            if let value { json["recordingId"] = value }
            return try ScreenStudioRecordingState(json: json).recordingID
        }
        XCTAssertNil(try id(nil), "no field: no identity, not guessed from phase, time or markers")
        XCTAssertEqual(try id("rec-A"), "rec-A")
        XCTAssertEqual(try id(42), "42")
        XCTAssertEqual(try id(1), "1")
        XCTAssertNil(try id(""))
        XCTAssertNil(try id("  "))
        XCTAssertNil(try id(true))
        XCTAssertNil(try id(NSNull()))
        let other = try ScreenStudioRecordingState(json: ["state": "recording", "id": "x", "sessionId": "y"])
        XCTAssertNil(other.recordingID, "other keys are not read as the recording's identity")
    }
}
