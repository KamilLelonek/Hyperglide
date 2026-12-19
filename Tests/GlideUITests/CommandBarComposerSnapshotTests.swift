import AppKit
import XCTest
import GlideCore
@testable import Glide

/// Renders the composer offscreen (the panel is never visible: alpha 0, no keyboard) to PNGs, in light and
/// dark, and checks its footprint. PNGs are written only when GLIDE_COMPOSER_SNAPSHOTS names a folder.
@MainActor
final class CommandBarComposerSnapshotTests: XCTestCase {
    private var suite = ""

    private final class Delegate: PanelDelegate {
        let settings: AppSettings
        init(settings: AppSettings) { self.settings = settings }
        func panelSubmitted(_ text: String) {}
        func panelRequestedStop() {}
        func panelToggledVoice() {}
        func panelCancelledVoice() {}
        func panelRequestedNewConversation() {}
        func panelRequestedSettings() {}
        func panelSelectedModel(_ modelID: String) { settings.activateAI(model: modelID) }
    }

    override func tearDown() {
        UserDefaults().removePersistentDomain(forName: suite)
        NSApplication.shared.appearance = nil
        super.tearDown()
    }

    private func pause(_ seconds: Double = 0.6) async {
        try? await Task.sleep(for: .seconds(seconds))
    }

    /// The content height, from the controller's snapshot description.
    private func height(_ description: String) -> CGFloat {
        guard let range = description.range(of: "contentHeight ") else { return 0 }
        let number = description[range.upperBound...].prefix { $0.isNumber || $0 == "." }
        return CGFloat(Double(number) ?? 0)
    }

    func testHybridAnswersStayAboveControlsAndRevertInPlace() async throws {
        APIKeyStore.shared.usesKeychain = false
        suite = "app.glide.tests.hybrid-\(UUID().uuidString)"
        let settings = AppSettings(defaults: UserDefaults(suiteName: suite)!)
        settings.hybridBar = true
        settings.activateAI(model: "sonnet")
        settings.effort = "medium"
        settings.voiceCommitPause = 1.5
        NSApplication.shared.appearance = NSAppearance(named: .darkAqua)
        let panel = CommandPanelController(settings: settings, offscreen: true)
        let path = ProcessInfo.processInfo.environment["GLIDE_COMPOSER_SNAPSHOTS"]
        let folder = path.map { URL(fileURLWithPath: $0) } ?? FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer {
            panel.hide()
            if path == nil { try? FileManager.default.removeItem(at: folder) }
        }
        @discardableResult
        func shot(_ name: String, wait: Double = 0.6) async throws -> CGFloat {
            await pause(wait)
            let url = folder.appendingPathComponent("hybrid-\(name).png")
            let info = panel.debugSnapshot(to: url)
            let image = try XCTUnwrap(NSImage(contentsOf: url), info)
            let measured = height(info)
            XCTAssertGreaterThan(measured, 35, info)
            XCTAssertLessThanOrEqual(measured, panel.model.maxCardHeight + 1, info)
            XCTAssertEqual(image.size.width / image.size.height, panel.model.width / measured, accuracy: 0.06, info)
            return measured
        }

        panel.show()
        try await shot("rest")
        panel.focusInput()
        try await shot("input")
        let window = try XCTUnwrap(panel.model.textField?.window, "The remaining field must still belong to the panel after the spring settles")
        let original = window.frame
        panel.agentTaskStarted("Jak nagrać strzałki w Screen Studio?")
        panel.agentPhaseChanged(.acting)
        panel.agentActivity("Sprawdzam Screen Studio")
        try await shot("work")
        XCTAssertGreaterThan(window.frame.midX, original.midX)
        XCTAssertEqual(window.frame.maxY, original.maxY, accuracy: 1)
        panel.agentSaid("1. W Screen Studio wybierz ekran lub obszar.\n2. W Hyperglide włącz tryb prezentacji.")
        panel.agentPhaseChanged(.idle)
        let answer = try await shot("reply")
        XCTAssertEqual(window.frame.midX, original.midX, accuracy: 1)
        XCTAssertEqual(window.frame.maxY, original.maxY, accuracy: 1)
        panel.setListening(true)
        panel.setLiveTranscript("A jak zostawić je na dłużej?")
        for level: Float in [0.2, 0.7, 0.4, 0.8] { panel.setVoiceLevel(level) }
        let live = try await shot("voice", wait: 1.2)
        XCTAssertEqual(window.frame.midX, original.midX, accuracy: 1)
        XCTAssertEqual(window.frame.maxY, original.maxY, accuracy: 1)
        XCTAssertGreaterThan(live, answer + 30)
        XCTAssertLessThan(live, answer + 75)
        settings.hybridBar = false
        let classic = try await shot("voice-classic", wait: 1.1)
        XCTAssertGreaterThan(classic, live)
        settings.hybridBar = true
        let restored = try await shot("voice-restored")
        XCTAssertEqual(live, restored, accuracy: 1)
        panel.setListening(true, pushToTalk: true)
        let hold = try await shot("hold")
        XCTAssertEqual(hold, VoicePill.size.height, accuracy: 1)
        panel.setListening(false)
        panel.setLiveTranscript(nil)
        panel.agentTaskStarted("A jak zostawić je na dłużej?")
        panel.agentPhaseChanged(.acting)
        panel.agentSaid("1. W Behavior wyłącz usuwanie po ruchu myszy.\n2. Wyłącz też wygaszanie po 8 sekundach.")
        panel.agentPhaseChanged(.idle)
        panel.model.historyExpanded = true
        let history = try await shot("history")
        XCTAssertGreaterThan(history, answer + 40)
        panel.focusInput()
        panel.debugSetInput("Jak to ustawić?")
        try await shot("draft")
        let field = try XCTUnwrap(panel.model.textField)
        XCTAssertTrue(field.window === window)
        settings.hybridBar = false
        try await shot("classic")
        XCTAssertTrue(panel.model.textField === field)
        settings.hybridBar = true
        XCTAssertEqual(panel.model.input, "Jak to ustawić?")
        panel.model.showsEffortDial = true
        let withDial = try await shot("effort")
        XCTAssertTrue(panel.model.textField === field)
        XCTAssertEqual(field.stringValue, "Jak to ustawić?")
        XCTAssertTrue(field.window === window)
        XCTAssertTrue(panel.model.showsEffortDial)
        XCTAssertGreaterThan(withDial, answer + 120)
        panel.agentTaskStarted("Pokaż szczegóły")
        panel.agentPhaseChanged(.acting)
        panel.agentSaid(String(repeating: "W ustawieniach głosu możesz zmienić mikrofon oraz długość pauzy. ", count: 40))
        panel.agentPhaseChanged(.idle)
        panel.setListening(true)
        panel.setLiveTranscript(String(repeating: "Dłuższa wypowiedź z kilkoma pytaniami. ", count: 8))
        try await shot("long")
        panel.setListening(false)
        panel.setLiveTranscript(nil)
        panel.agentTaskStarted("Który model wybrać?")
        panel.agentPhaseChanged(.acting)
        panel.agentSaid("1. Otwórz Voice w ustawieniach Hyperglide.\n2. Wybierz Parakeet TDT v3.")
        panel.agentPhaseChanged(.idle)
        panel.model.historyExpanded = true
        try await shot("history-long")
        // Only the latest reply has orange step numbers in this column, outside the toolbar.
        let png = try Data(contentsOf: folder.appendingPathComponent("hybrid-history-long.png"))
        let bitmap = try XCTUnwrap(NSBitmapImageRep(data: png))
        let scale = CGFloat(bitmap.pixelsWide) / panel.model.width
        let skip = Int(65 * scale)
        guard bitmap.pixelsHigh > 2 * skip else { return XCTFail("History viewport is missing") }
        let rows = (skip..<(bitmap.pixelsHigh - skip)).filter { y in
            (Int(21 * scale)..<Int(39 * scale)).contains { x in
                guard let c = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return false }
                return c.redComponent - c.blueComponent > 0.3
            }
        }
        XCTAssertGreaterThan((rows.last ?? 0) - (rows.first ?? 0), Int(19 * scale), "Both steps should be visible below the question")
        panel.clearConversation()
        panel.focusInput()
        panel.debugSetInput("")
        panel.setModel("codex/gpt-6.3-astra")
        try await shot("codex")
    }

    func testComposerStatesRenderInLightAndDark() async throws {
        APIKeyStore.shared.usesKeychain = false
        suite = "app.glide.tests.composer-snap-\(UUID().uuidString)"
        let settings = AppSettings(defaults: UserDefaults(suiteName: suite)!)
        settings.hybridBar = false
        settings.activateAI(model: "sonnet")
        settings.effort = "medium"
        settings.voiceCommitPause = 1.5
        let panel = CommandPanelController(settings: settings, offscreen: true)
        let delegate = Delegate(settings: settings)
        panel.delegate = delegate
        let folder = ProcessInfo.processInfo.environment["GLIDE_COMPOSER_SNAPSHOTS"].map { URL(fileURLWithPath: $0) }
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("glide-composer-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder ?? scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }

        var heights: [String: CGFloat] = [:]
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", NSAppearance.Name.darkAqua)] {
            NSApplication.shared.appearance = NSAppearance(named: appearance)
            func shot(_ state: String) {
                let url = (folder ?? scratch).appendingPathComponent("composer-\(state)-\(name).png")
                let description = panel.debugSnapshot(to: url)
                heights["\(state)-\(name)"] = height(description)
                XCTAssertTrue(FileManager.default.fileExists(atPath: url.path), "\(state)-\(name): \(description)")
            }

            panel.debugReset()
            panel.model.onSelectModel("sonnet")
            panel.show()
            panel.resignKeyFocus()
            await pause()
            shot("resting")
            panel.focusInput()
            await pause()
            shot("claude-empty")

            panel.model.onSelectModel("codex/gpt-6.3-astra")
            panel.model.onSelectEffort("xhigh")
            panel.debugSetInput("Zaznacz strzałką miejsce, w którym zmieniam model.")
            await pause()
            shot("codex-draft")
            panel.model.showsEffortDial = true
            await pause()
            shot("effort")
            panel.model.onEscape()
            XCTAssertFalse(panel.model.showsEffortDial)
            XCTAssertTrue(panel.model.canSend)

            panel.model.onSelectModel("openai/gpt-5.4-mini")
            await pause()
            shot("openai-no-level")

            panel.debugReset()
            panel.model.onSelectModel("sonnet")
            panel.agentTaskStarted("Gdzie zmienię model?")
            panel.agentPhaseChanged(.acting)
            panel.agentSaid("Kliknij Sonnet pod polem tekstowym. Z listy możesz wybrać Astrę.")
            panel.agentPhaseChanged(.idle)
            await pause()
            shot("reply")
            panel.setListening(true)
            panel.setLiveTranscript("A jak zmienię poziom rozumowania?")
            for level: Float in [0.2, 0.7, 0.4, 0.8] { panel.setVoiceLevel(level) }
            await pause(1)
            shot("followup")
            panel.setListening(true, pushToTalk: true)
            await pause()
            shot("ptt-reply")
            panel.setLiveTranscript(nil)
            panel.setListening(false)
            panel.agentTaskStarted("A jak zmienię poziom rozumowania?")
            panel.agentPhaseChanged(.acting)
            panel.agentSaid("Kliknij Medium obok nazwy modelu i przesuń suwak.")
            panel.agentPhaseChanged(.idle)
            panel.focusInput()
            await pause()
            shot("conversation")

            panel.debugReset()
            panel.focusInput()
            panel.setListening(true)
            panel.setLiveTranscript("Otwórz T3 Code i wpisz pomysł na następny odcinek.")
            for level: Float in [0.12, 0.62, 0.67, 0.40, 0.85, 0.45, 0.95] {
                panel.setVoiceLevel(level)
            }
            await pause()
            shot("listening")
            panel.setListening(true, pushToTalk: true)
            await pause()
            shot("ptt")
            panel.setListening(false)
            panel.debugReset()
            panel.resignKeyFocus()
            panel.showClipResult("Astra: Na ekranie pojawiły się kody 7314 i 2059. W nagraniu słychać „fioletowa żyrafa” i kod 4826.", autoShown: false)
            await pause()
            shot("astra")
            panel.debugReset()
            panel.agentTaskStarted("Przedstaw szczegóły")
            panel.agentPhaseChanged(.acting)
            panel.agentSaid(String(repeating: "W ustawieniach głosu możesz zmienić mikrofon oraz długość pauzy. ", count: 40))
            panel.agentPhaseChanged(.idle)
            panel.setListening(true)
            await pause()
            shot("long-reply")
            panel.debugReset()
        }
        panel.hide()

        for name in ["light", "dark"] {
            let typing = heights["claude-empty-\(name)"] ?? 0
            let listening = heights["listening-\(name)"] ?? 0
            XCTAssertGreaterThan(typing, CommandPanelView.rowHeight, "the toolbar adds a row while typing")
            XCTAssertGreaterThan(listening, GlyphDictationView.size.height)
            XCTAssertGreaterThan(heights["followup-\(name)"] ?? 0, listening + 45)
            XCTAssertGreaterThan(heights["ptt-reply-\(name)"] ?? 0, VoicePill.size.height + 45)
            let long = heights["long-reply-\(name)"] ?? 0
            XCTAssertGreaterThan(long, listening + 150)
            XCTAssertLessThanOrEqual(long, listening + CommandPanelView.replyMaxHeight + 50)
            XCTAssertEqual(heights["resting-\(name)"] ?? 0, CommandPanelView.restingSize.height, accuracy: 1)
            XCTAssertEqual(heights["ptt-\(name)"] ?? 0, VoicePill.size.height, accuracy: 1)
            XCTAssertGreaterThan(heights["effort-\(name)"] ?? 0, typing)
            XCTAssertEqual(heights["codex-draft-\(name)"] ?? 0, typing, accuracy: 1, "switching models never resizes the bar")
        }
        print("composer heights: \(heights.sorted { $0.key < $1.key })")
    }
}
