import AppKit
import XCTest
import GlideCore
@testable import Glide

@MainActor
final class GlideStudioModeTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        suiteName = "GlideStudioModeTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        defaults.removePersistentDomain(forName: suiteName)
    }

    override func tearDown() {
        if let suiteName {
            defaults?.removePersistentDomain(forName: suiteName)
        }
        defaults = nil
        suiteName = nil
        super.tearDown()
    }

    // MARK: - Stage 1: GlideStudioMode contract & persistence

    func testDefaultsAndContractProperties() {
        let mode = GlideStudioMode(defaults: defaults)

        XCTAssertFalse(mode.isManual)
        XCTAssertFalse(mode.isRecording)
        XCTAssertTrue(mode.soundsEnabled)
        XCTAssertFalse(mode.isActive)
        XCTAssertTrue(mode.shouldPlayCues)
        XCTAssertNil(mode.onClearDrawings)
    }

    func testIsActiveAndShouldPlayCuesTruthTable() {
        let mode = GlideStudioMode(defaults: defaults)

        mode.isManual = true
        XCTAssertTrue(mode.isActive)
        XCTAssertFalse(mode.shouldPlayCues)

        mode.isRecording = true
        XCTAssertTrue(mode.isActive)
        XCTAssertFalse(mode.shouldPlayCues)

        mode.isManual = false
        XCTAssertTrue(mode.isActive)
        XCTAssertFalse(mode.shouldPlayCues)

        mode.isRecording = false
        XCTAssertFalse(mode.isActive)
        XCTAssertTrue(mode.shouldPlayCues)

        mode.soundsEnabled = false
        XCTAssertFalse(mode.shouldPlayCues)

        mode.isManual = true
        XCTAssertFalse(mode.shouldPlayCues)
    }

    func testOnlySoundsPreferencePersistsAcrossInstances() {
        let first = GlideStudioMode(defaults: defaults)
        first.isManual = true
        first.isRecording = true
        first.soundsEnabled = false

        let restarted = GlideStudioMode(defaults: defaults)
        XCTAssertFalse(restarted.isManual, "isManual is session-only and must reset on restart")
        XCTAssertFalse(restarted.isRecording, "isRecording is session-only and must reset on restart")
        XCTAssertFalse(restarted.isActive)
        XCTAssertFalse(restarted.soundsEnabled, "soundsEnabled must persist across restarts")
        XCTAssertFalse(restarted.shouldPlayCues)

        restarted.soundsEnabled = true
        let third = GlideStudioMode(defaults: defaults)
        XCTAssertTrue(third.soundsEnabled)
        XCTAssertTrue(third.shouldPlayCues)
    }

    func testOnClearDrawingsCallbackIsInvoked() {
        let mode = GlideStudioMode(defaults: defaults)
        var clearedCount = 0
        mode.onClearDrawings = { clearedCount += 1 }
        mode.onClearDrawings?()
        XCTAssertEqual(clearedCount, 1)
    }

    // MARK: - Stage 2: StatusItemController menu & Combine bindings

    func testStatusMenuStructureAndActions() throws {
        let mode = GlideStudioMode(defaults: defaults)
        var clearCalls = 0
        mode.onClearDrawings = { clearCalls += 1 }

        let settings = AppSettings(defaults: defaults, preferredLanguages: ["en-US"])
        addTeardownBlock { L10n.setSelection(.system) }
        var newConversationCalls = 0
        let controller = StatusItemController(
            settings: settings,
            hotKeyName: "⌥Space",
            onShowPanel: {},
            onStopTask: {},
            onNewConversation: { newConversationCalls += 1 },
            onSettings: {},
            onSetup: {},
            onQuit: {},
            studioMode: mode
        )
        addTeardownBlock {
            MainActor.assumeIsolated { controller.removeStatusItemForTesting() }
        }

        let menu = try XCTUnwrap(controller.menuForTesting)
        XCTAssertEqual(menu.title, "Hyperglide")
        XCTAssertEqual(menu.items.first?.title, "Hyperglide")
        XCTAssertEqual(menu.items.first?.isSectionHeader, true)
        XCTAssertNil(menu.items.first?.action)

        let style = try XCTUnwrap(menu.item(withTitle: "Bar Appearance")?.submenu)
        let classic = try XCTUnwrap(style.item(withTitle: "Classic"))
        let hybrid = try XCTUnwrap(style.item(withTitle: "Hybrid"))
        XCTAssertEqual(classic.state, .off)
        XCTAssertEqual(hybrid.state, .on)
        trigger(classic, in: style)
        XCTAssertFalse(settings.hybridBar)
        XCTAssertFalse(AppSettings(defaults: defaults, preferredLanguages: ["en-US"]).hybridBar)
        XCTAssertEqual(classic.state, .on)
        XCTAssertEqual(hybrid.state, .off)
        trigger(hybrid, in: style)
        XCTAssertTrue(settings.hybridBar)
        XCTAssertTrue(AppSettings(defaults: defaults, preferredLanguages: ["en-US"]).hybridBar)
        settings.hybridBar = false
        XCTAssertEqual(classic.state, .on)
        settings.hybridBar = true
        XCTAssertEqual(hybrid.state, .on)

        let presentationItem = try XCTUnwrap(menu.items.first { $0.title == "Presentation Mode" })
        let soundsItem = try XCTUnwrap(menu.items.first { $0.title == "Push-to-Talk Sounds" })
        let clearItem = try XCTUnwrap(menu.items.first { $0.title == "Clear Annotations" })

        XCTAssertEqual(presentationItem.state, .off)
        XCTAssertFalse((presentationItem.toolTip ?? "").isEmpty)
        XCTAssertTrue((presentationItem.toolTip ?? "").localizedCaseInsensitiveContains("Screen Studio"))
        XCTAssertEqual(soundsItem.state, .on)

        // Click Presentation Mode -> toggles isManual and updates item state & status tooltip.
        trigger(presentationItem, in: menu)
        XCTAssertTrue(mode.isManual)
        XCTAssertEqual(presentationItem.state, .on)
        XCTAssertTrue((controller.buttonToolTipForTesting ?? "").contains("Presentation Mode"))

        // External change to isRecording keeps Presentation Mode active even if manual turns off.
        mode.isRecording = true
        trigger(presentationItem, in: menu)
        XCTAssertFalse(mode.isManual)
        XCTAssertTrue(mode.isActive)
        XCTAssertEqual(presentationItem.state, .on)

        mode.isRecording = false
        XCTAssertEqual(presentationItem.state, .off)

        // Click Push-to-Talk Sounds -> toggles and persists soundsEnabled.
        trigger(soundsItem, in: menu)
        XCTAssertFalse(mode.soundsEnabled)
        XCTAssertEqual(soundsItem.state, .off)
        XCTAssertFalse(GlideStudioMode(defaults: defaults).soundsEnabled)

        mode.soundsEnabled = true
        XCTAssertEqual(soundsItem.state, .on)

        // Click Clear Annotations -> calls onClearDrawings.
        trigger(clearItem, in: menu)
        XCTAssertEqual(clearCalls, 1)

        let newThreadItem = try XCTUnwrap(menu.items.first { $0.title == "New Thread" })
        XCTAssertTrue(newThreadItem.isEnabled)
        trigger(newThreadItem, in: menu)
        XCTAssertEqual(newConversationCalls, 1)

        // Existing busy state still works cleanly.
        controller.setBusy(true)
        let stopItem = try XCTUnwrap(menu.items.first { $0.title == "Stop Task" })
        XCTAssertTrue(stopItem.isEnabled)
        XCTAssertFalse(newThreadItem.isEnabled)
        XCTAssertTrue((controller.buttonToolTipForTesting ?? "").contains("Hyperglide"))
        controller.setBusy(false)
        XCTAssertTrue(newThreadItem.isEnabled)
    }

    // MARK: - Stage 3: OverlayController sharingType, dismiss chip, glow, rebuild

    func testOverlayControllerUpdatesSharingTypeInFlightAndAcrossRebuild() throws {
        try XCTSkipIf(NSScreen.screens.isEmpty, "Requires at least one display")

        let mode = GlideStudioMode(defaults: defaults)
        let overlay = OverlayController(studioMode: mode)

        XCTAssertFalse(overlay.overlaySharingTypesForTesting.isEmpty)
        XCTAssertTrue(overlay.overlaySharingTypesForTesting.allSatisfy { $0 == .none })

        mode.isManual = true
        XCTAssertTrue(overlay.overlaySharingTypesForTesting.allSatisfy { $0 == .readOnly })

        overlay.rebuildWindowsForTesting()
        XCTAssertTrue(overlay.overlaySharingTypesForTesting.allSatisfy { $0 == .readOnly })

        mode.isRecording = true
        mode.isManual = false
        XCTAssertTrue(overlay.overlaySharingTypesForTesting.allSatisfy { $0 == .readOnly })

        mode.isRecording = false
        XCTAssertTrue(overlay.overlaySharingTypesForTesting.allSatisfy { $0 == .none })

        overlay.rebuildWindowsForTesting()
        XCTAssertTrue(overlay.overlaySharingTypesForTesting.allSatisfy { $0 == .none })
    }

    func testOverlayControllerSuppressesGlowAndDismissMonitorsDuringPresentationMode() throws {
        try XCTSkipIf(NSScreen.screens.isEmpty, "Requires at least one display")

        let mode = GlideStudioMode(defaults: defaults)
        let overlay = OverlayController(studioMode: mode)

        // Working glow shows in normal mode, hides immediately in presentation mode, and resumes on exit.
        overlay.setWorking(true)
        XCTAssertTrue(overlay.hasVisibleGlowForTesting)

        mode.isManual = true
        XCTAssertFalse(overlay.hasVisibleGlowForTesting)

        overlay.rebuildWindowsForTesting()
        XCTAssertFalse(overlay.hasVisibleGlowForTesting)

        mode.isManual = false
        XCTAssertTrue(overlay.hasVisibleGlowForTesting)
        overlay.setWorking(false)

        // With dismissOnMouseMove enabled (default), pointer monitors remain active in presentation mode
        // so manual mouse movement still clears drawings, while the hover × chip stays suppressed.
        let screenPoint = OverlayDrawing.visibleFrame(near: .zero).center
        let annotation = ResolvedAnnotation(
            kind: .box,
            rect: CGRect(x: screenPoint.x - 40, y: screenPoint.y - 20, width: 80, height: 40),
            points: [],
            label: "Target",
            color: nil
        )
        let id = overlay.showAnnotation(annotation)
        XCTAssertEqual(overlay.annotationCountForTesting, 1)
        XCTAssertTrue(overlay.hasActivePointerMonitorsForTesting)
        XCTAssertEqual(overlay.pointerMonitorCountForTesting, 2)
        let normalPlan = try XCTUnwrap(overlay.currentPlanForTesting(id))

        mode.isRecording = true
        XCTAssertTrue(overlay.hasActivePointerMonitorsForTesting)
        XCTAssertFalse(overlay.isDismissChipShownForTesting)
        let studioPlan = try XCTUnwrap(overlay.currentPlanForTesting(id))
        XCTAssertNotEqual(normalPlan.bounds, studioPlan.bounds, "Presentation mode re-plans annotations in flight")

        overlay.rebuildWindowsForTesting()
        XCTAssertTrue(overlay.hasActivePointerMonitorsForTesting)
        XCTAssertEqual(overlay.annotationCountForTesting, 1)

        // When dismissOnMouseMove is disabled, hover pointer monitors are suspended during presentation mode
        // (no × in Presentation Mode) and restored afterward.
        overlay.dismissOnMouseMove = false
        XCTAssertFalse(overlay.hasActivePointerMonitorsForTesting)
        XCTAssertFalse(overlay.isDismissChipShownForTesting)

        overlay.rebuildWindowsForTesting()
        XCTAssertFalse(overlay.hasActivePointerMonitorsForTesting)
        XCTAssertEqual(overlay.annotationCountForTesting, 1)

        mode.isRecording = false
        XCTAssertTrue(overlay.hasActivePointerMonitorsForTesting)

        overlay.clearAnnotations()
        XCTAssertFalse(overlay.hasActivePointerMonitorsForTesting)
    }

    // MARK: - Stage 4: OverlayDrawing presentation legibility

    func testOverlayDrawingPresentationArrowClearanceAndLayerStyling() throws {
        let screenCenter = OverlayDrawing.visibleFrame(near: .zero).center
        let target = CGRect(x: screenCenter.x - 60, y: screenCenter.y - 22, width: 120, height: 44)
        let annotation = ResolvedAnnotation(
            kind: .arrow,
            rect: target,
            points: [],
            label: "Wyślij polecenie",
            color: nil
        )

        let normalPlan = try XCTUnwrap(OverlayDrawing.plan(for: annotation, presentationMode: false))
        let studioPlan = try XCTUnwrap(OverlayDrawing.plan(for: annotation, presentationMode: true))

        var normalWidth: CGFloat = 0
        var studioWidth: CGFloat = 0
        var studioStrokeBox: CGRect = .null
        var studioPillFrame: CGRect = .null

        for element in normalPlan.elements {
            if case let .stroke(_, width, _) = element { normalWidth = width }
        }
        for element in studioPlan.elements {
            switch element {
            case let .stroke(path, width, _):
                studioWidth = width
                studioStrokeBox = path.boundingBoxOfPath
            case let .pill(_, frame):
                studioPillFrame = frame
            default:
                break
            }
        }

        XCTAssertGreaterThan(studioWidth, normalWidth)
        XCTAssertFalse(studioStrokeBox.isNull)
        XCTAssertFalse(studioPillFrame.isNull)
        // Arrow stroke bounding box and pill label must maintain clear separation.
        XCTAssertFalse(studioStrokeBox.insetBy(dx: -2, dy: -2).intersects(studioPillFrame))

        let normalPillSize = OverlayDrawing.pillSize(for: "Wyślij polecenie", presentationMode: false)
        let studioPillSize = OverlayDrawing.pillSize(for: "Wyślij polecenie", presentationMode: true)
        XCTAssertGreaterThan(studioPillSize.width, normalPillSize.width)
        XCTAssertGreaterThan(studioPillSize.height, normalPillSize.height)

        let normalGroup = OverlayDrawing.makeLayer(for: normalPlan, scale: 2, animated: false, presentationMode: false)
        let studioGroup = OverlayDrawing.makeLayer(for: studioPlan, scale: 2, animated: false, presentationMode: true)
        let normalPill = try XCTUnwrap(normalGroup.sublayers?.last)
        let studioPill = try XCTUnwrap(studioGroup.sublayers?.last)
        XCTAssertEqual(normalPill.shadowOpacity, 0)
        XCTAssertGreaterThan(studioPill.shadowOpacity, 0)
        XCTAssertEqual(studioPill.contentsScale, 2)
    }

    private func trigger(_ item: NSMenuItem, in menu: NSMenu) {
        let index = menu.index(of: item)
        XCTAssertGreaterThanOrEqual(index, 0)
        menu.performActionForItem(at: index)
    }
}
