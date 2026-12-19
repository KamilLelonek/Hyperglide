import AppKit
import SwiftUI
import XCTest
import GlideCore
@testable import Glide

@MainActor
private final class MockSettingsPermissions: PermissionsProviding {
    var states: [PermissionKind: PermissionState] = [
        .screenRecording: .granted,
        .accessibility: .granted,
        .microphone: .granted,
        .speechRecognition: .notDetermined,
    ]

    func state(_ kind: PermissionKind) -> PermissionState {
        states[kind] ?? .notDetermined
    }

    func request(_ kind: PermissionKind) async -> PermissionState {
        state(kind)
    }

    func openSystemSettings(_ kind: PermissionKind) {}
}

@MainActor
private final class MockSettingsRegistrar: HotKeyRegistrar {
    final class Registration: HotKeyRegistration {
        func unregister() {}
    }

    func register(_ combo: HotKeyCombo, onPress: @escaping @MainActor () -> Void,
                  onRelease: @escaping @MainActor () -> Void) -> HotKeyRegistration? {
        Registration()
    }
}

@MainActor
final class SettingsWindowTests: XCTestCase {
    private var suites: [String] = []
    private var tempDirs: [URL] = []

    override func tearDown() {
        for suite in suites { UserDefaults().removePersistentDomain(forName: suite) }
        suites = []
        for dir in tempDirs { try? FileManager.default.removeItem(at: dir) }
        tempDirs = []
        L10n.setSelection(.system)
        super.tearDown()
    }

    private func makeDefaults() -> UserDefaults {
        let suite = "app.glide.tests.settings-win-\(UUID().uuidString)"
        suites.append(suite)
        return UserDefaults(suiteName: suite)!
    }

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("glide-settings-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        tempDirs.append(dir)
        return dir
    }

    /// Renders every section in the forced dark theme at the minimum, compact, default, and large sizes.
    /// The PNGs stay in `/private/tmp/hyperglide-settings-renders` for a visual check
    /// (`hyperglide-<width>x<height>-<section>.png`); nothing touches real preferences or shows on screen.
    func testControllerRendersAllSectionsDarkAtSmallAndLargeSizesOffscreen() throws {
        APIKeyStore.shared.usesKeychain = false
        let settings = AppSettings(defaults: makeDefaults())
        settings.model = "sonnet"
        settings.voiceLocale = "pl-PL"
        settings.voiceCommitPause = 1.5
        settings.maxStepsPerTask = 80
        settings.astraClipConsent = false
        settings.voiceAccuracy = .parakeetV3
        settings.saveAlias(CommandAlias(phrase: "Myśl mocniej", targetID: "effort"))

        let center = ShortcutCenter(settings: settings, registrar: MockSettingsRegistrar())
        center.astraClipWanted = { settings.holdsAstraClipShortcut }
        center.refresh()

        let controller = SettingsWindowController(
            settings: settings,
            claudeStatus: { ClaudeStatus(cliPath: "/usr/local/bin/claude", version: "1.0.0", loggedIn: true, authMethod: "claude.ai") },
            permissions: MockSettingsPermissions(),
            shortcuts: center,
            autosavesFrame: false
        )

        let mirrorWindow = Mirror(reflecting: controller).children.first { $0.label == "window" }?.value as? UIEditableWindow
        let window: NSWindow = try XCTUnwrap(mirrorWindow)
        window.alphaValue = 0
        window.ignoresMouseEvents = true

        // Theme and brand are fixed by the controller, not by the system appearance.
        XCTAssertEqual(window.appearance?.name, .darkAqua)
        XCTAssertEqual(window.title, "Hyperglide")
        XCTAssertEqual(window.contentMinSize, SettingsWindowController.minimumContentSize)
        XCTAssertGreaterThanOrEqual(SettingsWindowController.minimumContentSize.width, 640)
        XCTAssertGreaterThanOrEqual(SettingsWindowController.minimumContentSize.height, 500)

        let sizes = [
            SettingsWindowController.minimumContentSize,
            NSSize(width: 720, height: 560),
            SettingsWindowController.defaultContentSize,
            NSSize(width: 1120, height: 780),
        ]

        let dir = URL(fileURLWithPath: "/private/tmp/hyperglide-settings-renders", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for size in sizes {
            window.setContentSize(size)
            for section in SettingsSection.allCases {
                controller.selectSection(section)
                XCTAssertEqual(controller.selectedSection, section)
                window.contentView?.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.05))
                let url = dir.appendingPathComponent("hyperglide-\(Int(size.width))x\(Int(size.height))-\(section.rawValue).png")
                let report = controller.debugSnapshot(to: url)
                XCTAssertTrue(report.hasPrefix("window "), "Unexpected snapshot result: \(report)")
                let data = try Data(contentsOf: url)
                XCTAssertGreaterThan(data.count, 1_000, "Rendered PNG should not be empty for \(section)")
                let image = try XCTUnwrap(NSBitmapImageRep(data: data))
                // Top-left corner is the sidebar: graphite, never a light system background.
                let corner = try XCTUnwrap(image.colorAt(x: 4, y: 4)?.usingColorSpace(.sRGB))
                XCTAssertLessThan(corner.brightnessComponent, 0.2, "Sidebar must render dark for \(section) at \(size)")
            }
        }
    }

    func testSmallSavedWindowIsEnlargedToTheMinimum() throws {
        APIKeyStore.shared.usesKeychain = false
        let settings = AppSettings(defaults: makeDefaults())
        let controller = SettingsWindowController(
            settings: settings,
            claudeStatus: { ClaudeStatus() },
            permissions: MockSettingsPermissions(),
            shortcuts: ShortcutCenter(settings: settings, registrar: MockSettingsRegistrar()),
            autosavesFrame: false
        )
        let mirrorWindow = Mirror(reflecting: controller).children.first { $0.label == "window" }?.value as? UIEditableWindow
        let window: NSWindow = try XCTUnwrap(mirrorWindow)
        window.alphaValue = 0

        // A frame autosaved by the old 460×420 window.
        window.contentMinSize = NSSize(width: 100, height: 100)
        window.setContentSize(NSSize(width: 460, height: 420))
        window.contentMinSize = SettingsWindowController.minimumContentSize
        controller.enforceMinimumSize()
        let content = window.contentRect(forFrameRect: window.frame).size
        XCTAssertGreaterThanOrEqual(content.width, SettingsWindowController.minimumContentSize.width)
        XCTAssertGreaterThanOrEqual(content.height, SettingsWindowController.minimumContentSize.height)

        // A window already big enough keeps its size.
        window.setContentSize(NSSize(width: 1000, height: 700))
        controller.enforceMinimumSize()
        XCTAssertEqual(window.contentRect(forFrameRect: window.frame).size, NSSize(width: 1000, height: 700))
    }

    func testControllerSectionSwitchAndCloseCancelShortcutRecording() throws {
        APIKeyStore.shared.usesKeychain = false
        let settings = AppSettings(defaults: makeDefaults())
        let center = ShortcutCenter(settings: settings, registrar: MockSettingsRegistrar())
        center.refresh()

        let controller = SettingsWindowController(
            settings: settings,
            claudeStatus: { ClaudeStatus() },
            permissions: MockSettingsPermissions(),
            shortcuts: center,
            autosavesFrame: false
        )
        let mirrorWindow = Mirror(reflecting: controller).children.first { $0.label == "window" }?.value as? UIEditableWindow
        let window: NSWindow = try XCTUnwrap(mirrorWindow)

        controller.selectSection(.shortcuts)
        center.recorder.start(role: .glide, window: window)
        XCTAssertTrue(center.isRecording)

        controller.selectSection(.ai)
        XCTAssertFalse(center.isRecording)
        XCTAssertNil(center.recordingRole)
        XCTAssertEqual(center.registered[.glide], settings.hotKey)

        // Closing the window while recording also cancels recording cleanly.
        controller.selectSection(.shortcuts)
        center.recorder.start(role: .astraClip, window: window)
        XCTAssertTrue(center.isRecording)
        controller.windowWillClose(Notification(name: NSWindow.willCloseNotification, object: window))
        XCTAssertFalse(center.isRecording)
        XCTAssertNil(center.recordingRole)
    }

    func testAstraSectionAllowsSwitchingFromSonnetToAstraModel() {
        APIKeyStore.shared.usesKeychain = false
        let settings = AppSettings(defaults: makeDefaults())
        settings.model = "sonnet"
        settings.astraClipConsent = true

        let center = ShortcutCenter(settings: settings, registrar: MockSettingsRegistrar())
        center.astraClipWanted = { settings.holdsAstraClipShortcut }
        center.refresh()

        let before = SettingsAstraClipSummary.evaluate(settings: settings, shortcuts: center)
        XCTAssertEqual(before.tone, .needsSwitchToAstra)
        XCTAssertEqual(before.quickAction, .switchToAstra)

        settings.model = AppSettings.astraClipModelID
        center.refresh()
        let after = SettingsAstraClipSummary.evaluate(settings: settings, shortcuts: center)
        XCTAssertEqual(after.tone, .ready)
    }

    func testEffortOptionsAndFormattingCoverClaudeCodexAndAPIProviders() {
        APIKeyStore.shared.usesKeychain = false
        let settings = AppSettings(defaults: makeDefaults())

        settings.model = "sonnet"
        XCTAssertEqual(settings.effortOptions, ["low", "medium", "high"])
        settings.selectedEffort = "high"
        XCTAssertEqual(settings.selectedEffort, "high")

        settings.model = AppSettings.astraClipModelID
        XCTAssertTrue(settings.effortOptions.contains("xhigh"))
        XCTAssertTrue(settings.effortOptions.contains("persistent"))
        settings.selectedEffort = "xhigh"
        XCTAssertEqual(settings.selectedEffort, "xhigh")
        XCTAssertEqual(SettingsAISectionView.effortLabel("xhigh"), "Extra high")
        XCTAssertEqual(SettingsAISectionView.effortLabel("medium"), "Medium")

        settings.model = "openai/gpt-5.4"
        XCTAssertEqual(settings.effortOptions, [])
        XCTAssertEqual(settings.selectedEffort, "")
    }

    func testSidebarFooterPreservesStatusActionsEscAndVoiceOverInNormalAndCompactLayouts() async throws {
        APIKeyStore.shared.usesKeychain = false
        let cases: [(lang: InterfaceLanguage, licenses: String, autosave: String, done: String)] = [
            (.polish, "Licencje", "Autozapis", "Gotowe"),
            (.english, "Licenses", "Autosave", "Done"),
        ]

        for testCase in cases {
            for compact in [false, true] {
                let settings = AppSettings(defaults: makeDefaults(), preferredLanguages: ["en-US"])
                settings.interfaceLanguage = testCase.lang
                let navigation = SettingsNavigationModel(initialSection: .behavior)
                let permissions = UIPermissionMonitor(permissions: MockSettingsPermissions())
                let shortcuts = ShortcutCenter(settings: settings, registrar: MockSettingsRegistrar())

                var licensesCount = 0
                var doneCount = 0
                let sidebar = SettingsSidebarView(
                    navigation: navigation,
                    settings: settings,
                    permissions: permissions,
                    shortcuts: shortcuts,
                    compact: compact,
                    onLicenses: { licensesCount += 1 },
                    onDone: { doneCount += 1 }
                )
                .environment(\.colorScheme, .dark)

                let width = SettingsSidebarView.width(compact: compact)
                let host = NSHostingView(rootView: sidebar)
                let window = NSWindow(
                    contentRect: NSRect(x: 0, y: 0, width: width, height: 520),
                    styleMask: [.titled],
                    backing: .buffered,
                    defer: false
                )
                window.isReleasedWhenClosed = false
                window.appearance = NSAppearance(named: .darkAqua)
                window.contentView = host
                window.alphaValue = 0
                window.ignoresMouseEvents = true
                defer {
                    window.close()
                    AccessibleTexts.enable(false)
                }

                host.frame = NSRect(x: 0, y: 0, width: width, height: 520)
                host.layoutSubtreeIfNeeded()
                XCTAssertLessThanOrEqual(host.fittingSize.width, width + 1,
                                         "Sidebar overflowed at compact=\(compact) lang=\(testCase.lang)")

                AccessibleTexts.enable(true)
                _ = AccessibleTexts.all(in: window)
                try await Task.sleep(for: .milliseconds(60))

                let texts = AccessibleTexts.all(in: window)
                XCTAssertTrue(texts.contains(testCase.licenses),
                              "Missing licenses label '\(testCase.licenses)' for compact=\(compact): \(texts)")
                XCTAssertTrue(texts.contains(testCase.autosave),
                              "Missing autosave status '\(testCase.autosave)' for compact=\(compact): \(texts)")
                XCTAssertTrue(texts.contains(testCase.done),
                              "Missing done label '\(testCase.done)' for compact=\(compact): \(texts)")

                let licensesButtons = findAccessibilityButtons(titled: testCase.licenses, in: window)
                XCTAssertEqual(licensesButtons.count, 1,
                               "Expected one licenses button for compact=\(compact) lang=\(testCase.lang)")
                _ = licensesButtons.first?.perform(NSSelectorFromString("accessibilityPerformPress"))
                XCTAssertEqual(licensesCount, 1)

                let doneButtons = findAccessibilityButtons(titled: testCase.done, in: window)
                XCTAssertEqual(doneButtons.count, 1,
                               "Expected one done button for compact=\(compact) lang=\(testCase.lang)")
                _ = doneButtons.first?.perform(NSSelectorFromString("accessibilityPerformPress"))
                XCTAssertEqual(doneCount, 1)

                let escEvent = try XCTUnwrap(NSEvent.keyEvent(
                    with: .keyDown,
                    location: .zero,
                    modifierFlags: [],
                    timestamp: 0,
                    windowNumber: window.windowNumber,
                    context: nil,
                    characters: "\u{1b}",
                    charactersIgnoringModifiers: "\u{1b}",
                    isARepeat: false,
                    keyCode: 53
                ))
                XCTAssertTrue(window.performKeyEquivalent(with: escEvent),
                              "Esc should trigger Done shortcut at compact=\(compact) lang=\(testCase.lang)")
                XCTAssertEqual(doneCount, 2,
                               "Esc should invoke onDone exactly once at compact=\(compact) lang=\(testCase.lang)")
            }
        }
    }

    private func findAccessibilityButtons(titled title: String, in window: NSWindow) -> [NSObject] {
        guard let content = window.contentView else { return [] }
        var seen = Set<ObjectIdentifier>()
        var matches: [NSObject] = []
        func visit(_ object: NSObject) {
            guard seen.insert(ObjectIdentifier(object)).inserted else { return }
            func read(_ name: String) -> Any? {
                object.responds(to: NSSelectorFromString(name)) ? object.value(forKey: name) : nil
            }
            let role = read("accessibilityRole") as? String
            let labels = ["accessibilityLabel", "accessibilityTitle"].compactMap { key -> String? in
                let value = read(key)
                return value as? String ?? (value as? NSAttributedString)?.string
            }
            if role == "AXButton", labels.contains(title) {
                matches.append(object)
            }
            if let children = read("accessibilityChildren") as? [Any] {
                for case let child as NSObject in children {
                    visit(child)
                }
            }
            if let view = object as? NSView {
                for subview in view.subviews {
                    visit(subview)
                }
            }
        }
        visit(content)
        return matches
    }
}
