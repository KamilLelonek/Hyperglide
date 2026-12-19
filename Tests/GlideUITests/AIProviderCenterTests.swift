import AppKit
import os
import SwiftUI
import XCTest
import GlideCore
@testable import Glide

private final class InMemoryAPIKeyStorage: APIKeyStorage {
    private var entries: [String: (value: String, binding: KeyBinding)] = [:]

    func readValue(account: String) -> KeychainStore.ReadResult {
        guard let entry = entries[account] else { return .notFound }
        return .found(entry.value, .bound(entry.binding))
    }

    func lookUp(account: String) -> KeychainStore.Presence {
        guard let entry = entries[account] else { return .absent }
        return .present(.bound(entry.binding))
    }

    func save(_ value: String, binding: KeyBinding, account: String) -> Bool {
        entries[account] = (value, binding)
        return true
    }

    func bind(_ binding: KeyBinding, account: String) -> Bool {
        guard let existing = entries[account] else { return false }
        entries[account] = (existing.value, binding)
        return true
    }

    func delete(account: String) -> Bool {
        entries.removeValue(forKey: account) != nil
    }
}

@MainActor
private final class AIProviderTestPermissions: PermissionsProviding {
    func state(_ kind: PermissionKind) -> PermissionState { .granted }
    func request(_ kind: PermissionKind) async -> PermissionState { .granted }
    func openSystemSettings(_ kind: PermissionKind) {}
}

@MainActor
private final class AIProviderTestRegistrar: HotKeyRegistrar {
    final class Registration: HotKeyRegistration {
        func unregister() {}
    }

    func register(_ combo: HotKeyCombo, onPress: @escaping @MainActor () -> Void,
                  onRelease: @escaping @MainActor () -> Void) -> HotKeyRegistration? {
        Registration()
    }
}

@MainActor
private final class SpyCatalogPanelDelegate: PanelDelegate {
    let settings: AppSettings
    var requestedTargets: [SettingsAITarget] = []

    init(settings: AppSettings) {
        self.settings = settings
    }

    func panelSubmitted(_ text: String) {}
    func panelRequestedStop() {}
    func panelToggledVoice() {}
    func panelCancelledVoice() {}
    func panelRequestedNewConversation() {}
    func panelRequestedSettings() {}
    func panelRequestedAISetup(target: SettingsAITarget) { requestedTargets.append(target) }
    func panelSelectedModel(_ modelID: String) { settings.activateAI(model: modelID) }
}

@MainActor
final class AIProviderCenterTests: XCTestCase {
    private var suites: [String] = []
    private var previousKeychain = true

    override func setUp() {
        super.setUp()
        previousKeychain = APIKeyStore.shared.usesKeychain
        APIKeyStore.shared.usesKeychain = false
    }

    override func tearDown() {
        for suite in suites {
            UserDefaults().removePersistentDomain(forName: suite)
        }
        suites = []
        APIKeyStore.shared.usesKeychain = previousKeychain
        L10n.setSelection(.system)
        AppLocalization.shared.resetToSystem()
        super.tearDown()
    }

    private func makeDefaults(label: String = "ai-center") -> UserDefaults {
        let suite = "app.hyperglide.tests.\(label).\(UUID().uuidString)"
        suites.append(suite)
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    private func makeIsolatedKeyStore(settings: AppSettings) -> APIKeyStore {
        APIKeyStore(
            storage: InMemoryAPIKeyStorage(),
            allowsEnvironment: false,
            environment: { [:] },
            address: { [weak settings] in settings?.keyAddress(for: $0) }
        )
    }

    func testCleanProfileDoesNotScanAllServicesAndExpandsCatalog() {
        let defaults = makeDefaults(label: "clean-hub")
        let settings = AppSettings(defaults: defaults, preferredLanguages: ["en-US"])
        let keys = makeIsolatedKeyStore(settings: settings)

        let testCount = OSAllocatedUnfairLock(initialState: 0)
        let listCount = OSAllocatedUnfairLock(initialState: 0)
        let claudeCheckCount = OSAllocatedUnfairLock(initialState: 0)
        let claude = UIClaudeStatusModel {
            claudeCheckCount.withLock { $0 += 1 }
            return ClaudeStatus()
        }
        let providerState = UIProviderSetupState(
            testConnection: { _ in
                testCount.withLock { $0 += 1 }
                return ModelConnectionTest(ok: true, firstTokenMs: 1, totalMs: 2, message: "ok")
            },
            listProviderModels: { _, _ in
                listCount.withLock { $0 += 1 }
                return ["m1"]
            }
        )

        let center = AIProviderCenterState(
            liveSettings: settings,
            keys: keys,
            claude: claude,
            providerState: providerState,
            codexStatusProvider: { nil },
            codexInstalledProvider: { false }
        )

        XCTAssertTrue(center.isCatalogExpanded)
        XCTAssertNil(center.activeEntry)
        XCTAssertTrue(center.otherConnectionEntries.isEmpty)
        XCTAssertEqual(testCount.withLock { $0 }, 0)
        XCTAssertEqual(listCount.withLock { $0 }, 0)
        XCTAssertEqual(claudeCheckCount.withLock { $0 }, 0)
    }

    func testInspectingProvidersNeverSwitchesOrActivatesLiveConnection() {
        let defaults = makeDefaults(label: "browse-no-switch")
        let settings = AppSettings(defaults: defaults, preferredLanguages: ["en-US"])
        settings.activateAI(model: "sonnet")
        let keys = makeIsolatedKeyStore(settings: settings)
        let claude = UIClaudeStatusModel {
            ClaudeStatus(cliPath: "/usr/local/bin/claude", version: "2.1.0", loggedIn: true, authMethod: "claude.ai")
        }
        let center = AIProviderCenterState(
            liveSettings: settings,
            keys: keys,
            claude: claude,
            codexStatusProvider: { nil },
            codexInstalledProvider: { false }
        )

        XCTAssertEqual(center.activeEntry?.id, AppSettings.claudeProviderID)
        XCTAssertFalse(center.isCatalogExpanded)

        for providerID in ["openai", "ollama", "opencode", "codex", "custom-openai", "anthropic"] {
            center.inspectProvider(providerID)
            XCTAssertEqual(center.inspectedProviderID, providerID)
            XCTAssertFalse(center.hasUnsavedChanges, "Merely visiting \(providerID) must not dirty draft")
            XCTAssertEqual(settings.model, "sonnet")
            XCTAssertEqual(settings.providerID, AppSettings.claudeProviderID)
            XCTAssertTrue(settings.isAIActivated)
            XCTAssertNil(center.pendingDiscardAction)
        }
    }

    func testSavingInactiveProviderPersistsConfigWithoutSwitchingActiveModelAndRespectsBusyLock() throws {
        let defaults = makeDefaults(label: "save-inactive")
        let settings = AppSettings(defaults: defaults, preferredLanguages: ["en-US"])
        settings.activateAI(model: "sonnet")
        let keys = makeIsolatedKeyStore(settings: settings)
        let claude = UIClaudeStatusModel {
            ClaudeStatus(cliPath: "/usr/local/bin/claude", version: "2.1.0", loggedIn: true, authMethod: "claude.ai")
        }

        var busyProvider: String? = "claude"
        settings.isConnectionInUse = { $0 == busyProvider }

        let center = AIProviderCenterState(
            liveSettings: settings,
            keys: keys,
            claude: claude,
            codexStatusProvider: { nil },
            codexInstalledProvider: { false }
        )

        center.inspectProvider("custom-openai")
        center.providerState.baseURLDraft = "https://llm.example.com/v1"
        center.draftSettings.model = "custom-openai/qwen3-32b"
        center.draftSettings.setImageMode(.never, for: .customOpenAI)
        XCTAssertTrue(center.hasUnsavedChanges)

        // Saving an inactive provider is allowed even while Claude is busy, and does NOT switch active model.
        XCTAssertTrue(center.saveConfiguration())
        XCTAssertFalse(center.hasUnsavedChanges)
        XCTAssertEqual(settings.model, "sonnet")
        XCTAssertEqual(settings.providerID, "claude")
        XCTAssertEqual(settings.providerBaseURLs["custom-openai"], "https://llm.example.com/v1")
        XCTAssertEqual(settings.lastModel(for: .customOpenAI), "qwen3-32b")
        XCTAssertEqual(settings.imageMode(for: .customOpenAI), .never)
        XCTAssertTrue(center.otherConnectionEntries.contains(where: { $0.id == "custom-openai" }))

        // Activating the new provider while Claude is busy is blocked.
        XCTAssertFalse(center.saveAndActivate())
        XCTAssertEqual(center.saveError, L10n.tr("provider.key.in_use"))
        XCTAssertEqual(settings.model, "sonnet")

        // Once Claude is idle, retrying without the required remote key clears the stale busy error and
        // surfaces the missing-key blocker instead of bypassing validation.
        busyProvider = nil
        XCTAssertFalse(center.saveAndActivate())
        XCTAssertNotEqual(center.saveError, L10n.tr("provider.key.in_use"))
        XCTAssertNotNil(center.saveError)
        XCTAssertEqual(settings.model, "sonnet")

        // Saving a synthetic key bound to the custom endpoint satisfies readiness and activates custom-openai.
        let customAddress = try XCTUnwrap(URL(string: "https://llm.example.com/v1"))
        XCTAssertEqual(keys.save("sk-custom-synthetic", for: "custom-openai", address: customAddress), .done)
        XCTAssertTrue(center.canActivateInspectedProvider)
        XCTAssertTrue(center.saveAndActivate())
        XCTAssertNil(center.saveError)
        XCTAssertEqual(settings.model, "custom-openai/qwen3-32b")
        XCTAssertEqual(settings.providerID, "custom-openai")
    }

    func testControllerDraftGuardsProgrammaticCloseSectionSwitchAndBarReentryAndCancelsOperations() async throws {
        let defaults = makeDefaults(label: "discard-guards")
        let settings = AppSettings(defaults: defaults, preferredLanguages: ["en-US"])
        settings.activateAI(model: "sonnet")
        let keys = makeIsolatedKeyStore(settings: settings)

        let testCancelled = OSAllocatedUnfairLock(initialState: false)
        let listCancelled = OSAllocatedUnfairLock(initialState: false)
        let providerState = UIProviderSetupState(
            testConnection: { _ in
                try? await Task.sleep(for: .seconds(5))
                if Task.isCancelled { testCancelled.withLock { $0 = true } }
                return ModelConnectionTest(ok: true, firstTokenMs: 1, totalMs: 2, message: "late")
            },
            listProviderModels: { _, _ in
                try? await Task.sleep(for: .seconds(5))
                if Task.isCancelled { listCancelled.withLock { $0 = true } }
                return ["gpt-5.4-mini"]
            }
        )

        let controller = SettingsWindowController(
            settings: settings,
            claudeStatus: { ClaudeStatus(cliPath: "/usr/local/bin/claude", version: "2.1.0", loggedIn: true) },
            permissions: AIProviderTestPermissions(),
            shortcuts: ShortcutCenter(settings: settings, registrar: AIProviderTestRegistrar()),
            keys: keys,
            codexStatusProvider: { nil },
            codexInstalledProvider: { false },
            makeProviderState: { providerState },
            autosavesFrame: false
        )
        let window = controller.windowForTesting
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        defer { controller.forceCloseForTesting() }

        // Direct navigation to a provider reuses the single window without multiplying windows.
        controller.navigateToAI(.provider("openai"))
        XCTAssertEqual(controller.selectedSection, .ai)
        XCTAssertEqual(controller.inspectedAIProviderID, "openai")
        XCTAssertFalse(controller.hasUnsavedAIDraft)

        // Start a draft edit + secret draft + in-flight operations.
        controller.aiCenterForTesting.providerState.keyDraft = "sk-synthetic-draft"
        controller.aiCenterForTesting.providerState.customModel = "gpt-5.4-custom"
        controller.aiCenterForTesting.providerState.test(
            HTTPModelConfig(backend: .openAI, baseURL: ModelPreset.openai.baseURL, model: "gpt-5.4-mini", systemPrompt: "")
        )
        controller.aiCenterForTesting.providerState.refreshModels(
            HTTPModelConfig(backend: .openAI, baseURL: ModelPreset.openai.baseURL, model: "gpt-5.4-mini", systemPrompt: ""),
            modelsURL: nil
        )
        XCTAssertTrue(controller.hasUnsavedAIDraft)

        // 1. Section switch asks for confirmation instead of losing draft.
        controller.selectSection(.voice)
        XCTAssertEqual(controller.selectedSection, .ai)
        XCTAssertEqual(controller.pendingAIDiscardAction, .switchSection(.voice))
        controller.aiCenterForTesting.cancelDiscard()
        XCTAssertNil(controller.pendingAIDiscardAction)
        XCTAssertEqual(controller.aiCenterForTesting.providerState.keyDraft, "sk-synthetic-draft")

        // 2. Re-entry from command bar to another provider asks for confirmation and keeps draft if cancelled.
        controller.navigateToAI(.provider("ollama"))
        XCTAssertEqual(controller.pendingAIDiscardAction, .navigateAI(.provider("ollama")))
        XCTAssertEqual(controller.inspectedAIProviderID, "openai")
        controller.aiCenterForTesting.cancelDiscard()
        XCTAssertEqual(controller.inspectedAIProviderID, "openai")

        // 3. Programmatic close() AND windowShouldClose both require confirmation when draft is dirty.
        XCTAssertFalse(controller.requestClose())
        XCTAssertEqual(controller.pendingAIDiscardAction, .closeWindow)
        controller.aiCenterForTesting.cancelDiscard()
        XCTAssertFalse(controller.windowShouldClose(window))
        XCTAssertEqual(controller.pendingAIDiscardAction, .closeWindow)

        // Confirming discard clears secret/custom drafts, cancels tasks, and switches/closes.
        controller.aiCenterForTesting.confirmDiscard()
        for _ in 0..<50 where !(testCancelled.withLock { $0 } && listCancelled.withLock { $0 }) {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertNil(controller.pendingAIDiscardAction)
        XCTAssertFalse(controller.hasUnsavedAIDraft)
        XCTAssertEqual(controller.aiCenterForTesting.providerState.keyDraft, "")
        XCTAssertEqual(controller.aiCenterForTesting.providerState.customModel, "")
        XCTAssertFalse(controller.aiCenterForTesting.providerState.testing)
        XCTAssertFalse(controller.aiCenterForTesting.providerState.refreshing)
        XCTAssertTrue(testCancelled.withLock { $0 })
        XCTAssertTrue(listCancelled.withLock { $0 })
        XCTAssertEqual(settings.model, "sonnet")
    }

    func testClaudePathIsIncludedInDraftAndRevertedOnDiscard() {
        let defaults = makeDefaults(label: "claude-path-draft")
        let settings = AppSettings(defaults: defaults, preferredLanguages: ["en-US"])
        settings.claudePath = "/usr/local/bin/claude"
        settings.activateAI(model: "sonnet")
        let keys = makeIsolatedKeyStore(settings: settings)
        let claude = UIClaudeStatusModel {
            ClaudeStatus(cliPath: "/usr/local/bin/claude", version: "2.1.0", loggedIn: true)
        }
        let center = AIProviderCenterState(
            liveSettings: settings,
            keys: keys,
            claude: claude,
            codexStatusProvider: { nil },
            codexInstalledProvider: { false }
        )

        center.inspectProvider(AppSettings.claudeProviderID)
        XCTAssertFalse(center.hasUnsavedChanges)

        center.setDraftClaudePath("/opt/homebrew/bin/claude")
        XCTAssertTrue(center.hasUnsavedChanges)
        XCTAssertEqual(settings.claudePath, "/usr/local/bin/claude")

        center.requestBackToHub()
        XCTAssertEqual(center.pendingDiscardAction, .backToHub)
        center.confirmDiscard()
        XCTAssertNil(center.inspectedProviderID)
        XCTAssertEqual(settings.claudePath, "/usr/local/bin/claude")
    }

    func testSharedDetailAndHubExposePLENAndVoiceOverInSmallAndDefaultLayouts() async throws {
        for (lang, expectedCatalogTitle, expectedCatalogSubtitle, expectedBackTitle, expectedSaveLabel) in [
            (
                InterfaceLanguage.polish,
                "Dodaj dostawcę",
                L10n.tr("provider.center.add_provider.subtitle", language: .polish),
                "Wstecz",
                "Zapisz i używaj"
            ),
            (
                InterfaceLanguage.english,
                "Add provider",
                L10n.tr("provider.center.add_provider.subtitle", language: .english),
                "Back",
                "Save & use"
            ),
        ] {
            let defaults = makeDefaults(label: "a11y-\(lang.rawValue)")
            let settings = AppSettings(defaults: defaults, preferredLanguages: ["en-US"])
            settings.interfaceLanguage = lang
            settings.activateAI(model: "openai/gpt-5.4-mini")
            let keys = makeIsolatedKeyStore(settings: settings)
            XCTAssertEqual(
                keys.save("sk-synthetic", for: "openai", address: settings.keyAddress(for: .openai)),
                .done
            )

            let claude = UIClaudeStatusModel {
                ClaudeStatus(cliPath: "/usr/local/bin/claude", version: "2.1.0", loggedIn: true)
            }
            let center = AIProviderCenterState(
                liveSettings: settings,
                keys: keys,
                claude: claude,
                codexStatusProvider: { nil },
                codexInstalledProvider: { false }
            )
            center.isCatalogExpanded = true

            for width in [SettingsWindowController.minimumContentSize.width, SettingsWindowController.defaultContentSize.width] {
                let nav = SettingsNavigationModel(initialSection: .ai)
                let permissions = UIPermissionMonitor(permissions: AIProviderTestPermissions())
                let view = SettingsView(
                    settings: settings,
                    permissions: permissions,
                    claude: claude,
                    audioDevices: AudioInputDeviceCatalog(),
                    shortcuts: ShortcutCenter(settings: settings, registrar: AIProviderTestRegistrar()),
                    loginItem: LoginItemController(service: InertLoginItemService()),
                    navigation: nav,
                    aiCenter: center
                )
                .environment(\.colorScheme, .dark)

                let host = NSHostingView(rootView: view)
                let size = NSSize(width: width, height: 540)
                host.frame = NSRect(origin: .zero, size: size)
                let window = NSWindow(
                    contentRect: host.frame,
                    styleMask: [.titled],
                    backing: .buffered,
                    defer: false
                )
                window.alphaValue = 0
                window.ignoresMouseEvents = true
                window.isReleasedWhenClosed = false
                window.contentView = host
                defer {
                    window.close()
                    AccessibleTexts.enable(false)
                }

                AccessibleTexts.enable(true)
                host.layoutSubtreeIfNeeded()
                _ = AccessibleTexts.all(in: window)
                try await Task.sleep(for: .milliseconds(50))

                let hubTexts = AccessibleTexts.all(in: window)
                let combinedCatalogTitle = "\(expectedCatalogTitle), \(expectedCatalogSubtitle)"
                XCTAssertTrue(
                    hubTexts.contains(expectedCatalogTitle) || hubTexts.contains(combinedCatalogTitle),
                    "Missing '\(expectedCatalogTitle)' or '\(combinedCatalogTitle)' in \(hubTexts)"
                )
                XCTAssertTrue(hubTexts.contains { $0.contains("OpenAI") }, "Missing OpenAI in \(hubTexts)")

                // Open shared detail panel on active OpenAI provider and verify required labels & actions.
                center.inspectProvider("openai")
                host.layoutSubtreeIfNeeded()
                _ = AccessibleTexts.all(in: window)
                try await Task.sleep(for: .milliseconds(50))
                let detailTexts = AccessibleTexts.all(in: window)
                XCTAssertTrue(detailTexts.contains(expectedBackTitle), "Missing '\(expectedBackTitle)' in \(detailTexts)")
                XCTAssertTrue(detailTexts.contains(expectedSaveLabel), "Missing '\(expectedSaveLabel)' in \(detailTexts)")
                XCTAssertTrue(detailTexts.contains("gpt-5.4-mini"), "Missing model label in \(detailTexts)")

                center.requestBackToHub()
            }
        }
    }

    func testCommandPanelAddProviderTargetsCatalogInClassicAndHybridBars() {
        for hybrid in [false, true] {
            let defaults = makeDefaults(label: "bar-add-provider-\(hybrid)")
            let settings = AppSettings(defaults: defaults, preferredLanguages: ["en-US"])
            settings.hybridBar = hybrid
            settings.activateAI(model: "sonnet")
            let keys = makeIsolatedKeyStore(settings: settings)
            let panel = CommandPanelController(settings: settings, offscreen: true, keys: keys)
            let delegate = SpyCatalogPanelDelegate(settings: settings)
            panel.delegate = delegate
            defer { panel.hide() }

            panel.model.onOpenAISetupTarget(.catalog)
            XCTAssertEqual(delegate.requestedTargets, [.catalog])
        }
    }
}
