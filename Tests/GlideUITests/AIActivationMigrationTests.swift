import AppKit
import Combine
import Foundation
import SwiftUI
import XCTest
@testable import GlideCore
@testable import Glide

@MainActor
final class AIActivationMigrationTests: XCTestCase {
    private var suites: [String] = []
    private var previousUsesKeychain = true
    private var previousSharedLocalization = (selection: InterfaceLanguage.system, language: ResolvedInterfaceLanguage.english)
    private var previousL10nLocalization = (selection: InterfaceLanguage.system, language: ResolvedInterfaceLanguage.english)

    override func setUp() async throws {
        previousUsesKeychain = APIKeyStore.shared.usesKeychain
        previousSharedLocalization = (AppLocalization.shared.selection, AppLocalization.shared.language)
        previousL10nLocalization = (L10n.currentSelection, L10n.currentLanguage)
        APIKeyStore.shared.usesKeychain = false
    }

    override func tearDown() async throws {
        for suite in suites {
            UserDefaults().removePersistentDomain(forName: suite)
        }
        suites = []
        AppLocalization.shared.setSelection(
            previousSharedLocalization.selection,
            preferredLanguages: [previousSharedLocalization.language.rawValue]
        )
        L10n.setSelection(
            previousL10nLocalization.selection,
            preferredLanguages: [previousL10nLocalization.language.rawValue]
        )
        APIKeyStore.shared.usesKeychain = previousUsesKeychain
    }

    private func makeDefaults(label: String = "ai-activation") -> (name: String, defaults: UserDefaults) {
        let name = "app.hyperglide.tests.\(label).\(UUID().uuidString)"
        suites.append(name)
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return (name, defaults)
    }

    private func makeStubProviderState() -> UIProviderSetupState {
        UIProviderSetupState(
            testConnection: { _ in ModelConnectionTest(ok: true, firstTokenMs: 1, totalMs: 2, message: "stub") },
            listProviderModels: { _, _ in ["llama3", "qwen3.5"] }
        )
    }

    // MARK: - 0.5.1 Migration & Restart Persistence

    func testOneTimeMigrationDistinguishesAllFiveProfilesWithoutConfirmingSession() {
        // 1. Clean profile: default "sonnet" does NOT activate AI.
        let (_, cleanDefaults) = makeDefaults(label: "clean")
        XCTAssertEqual(AppSettings.migrateAIActivationIfNeeded(defaults: cleanDefaults), .unconfigured)
        let clean = AppSettings(defaults: cleanDefaults)
        XCTAssertEqual(clean.aiActivationState, .unconfigured)
        XCTAssertFalse(clean.isAIActivated)
        XCTAssertFalse(clean.isAISkipped)
        XCTAssertFalse(clean.usesClaudeCode)
        XCTAssertTrue(clean.needsSetup(missingRequiredPermissions: false))
        XCTAssertFalse(clean.agentSettings.aiActivated)

        // 2. Interrupted onboarding (0.5.1 closed before completion, no stored model).
        let (_, interruptedDefaults) = makeDefaults(label: "interrupted")
        interruptedDefaults.set(false, forKey: "hasCompletedOnboarding")
        XCTAssertEqual(AppSettings.migrateAIActivationIfNeeded(defaults: interruptedDefaults), .unconfigured)
        let interrupted = AppSettings(defaults: interruptedDefaults)
        XCTAssertEqual(interrupted.aiActivationState, .unconfigured)
        XCTAssertFalse(interrupted.isAIActivated)
        XCTAssertTrue(interrupted.needsSetup(missingRequiredPermissions: false))

        // 3. Explicit skip takes precedence even if model and onboarding completion exist.
        let (_, skippedDefaults) = makeDefaults(label: "skipped")
        skippedDefaults.set("sonnet", forKey: "model")
        skippedDefaults.set(true, forKey: "hasCompletedOnboarding")
        skippedDefaults.set(AIActivationState.skipped.rawValue, forKey: "aiActivationState")
        XCTAssertEqual(AppSettings.migrateAIActivationIfNeeded(defaults: skippedDefaults), .skipped)
        let skipped = AppSettings(defaults: skippedDefaults)
        XCTAssertEqual(skipped.aiActivationState, .skipped)
        XCTAssertFalse(skipped.isAIActivated)
        XCTAssertTrue(skipped.isAISkipped)
        XCTAssertFalse(skipped.usesClaudeCode)
        XCTAssertFalse(skipped.needsSetup(missingRequiredPermissions: false))

        // 4. Completed 0.5.1 onboarding without stored "model" key preserves default Sonnet as activated choice.
        let (_, completedNoModelDefaults) = makeDefaults(label: "completed-no-model")
        completedNoModelDefaults.set(true, forKey: "hasCompletedOnboarding")
        XCTAssertEqual(AppSettings.migrateAIActivationIfNeeded(defaults: completedNoModelDefaults), .activated)
        let completedNoModel = AppSettings(defaults: completedNoModelDefaults)
        XCTAssertEqual(completedNoModel.aiActivationState, .activated)
        XCTAssertTrue(completedNoModel.isAIActivated)
        XCTAssertEqual(completedNoModel.model, "sonnet")
        XCTAssertTrue(completedNoModel.usesClaudeCode)

        // 5. Saved 0.5.1 model preserves exact selection (also without confirming session on its own).
        let (_, savedModelDefaults) = makeDefaults(label: "saved-model")
        savedModelDefaults.set("codex/gpt-6.3-astra", forKey: "model")
        savedModelDefaults.set(true, forKey: "hasCompletedOnboarding")
        XCTAssertEqual(AppSettings.migrateAIActivationIfNeeded(defaults: savedModelDefaults), .activated)
        let savedModel = AppSettings(defaults: savedModelDefaults)
        XCTAssertEqual(savedModel.aiActivationState, .activated)
        XCTAssertEqual(savedModel.model, "codex/gpt-6.3-astra")
        XCTAssertFalse(CodexAccountDisplay.notChecked.isReady, "A migrated selection must not confirm Codex session")
    }

    func testSkipAndRevokedPermissionsSurviveRestartWithoutReMigrationOrReset() {
        let (_, defaults) = makeDefaults(label: "restart-no-reset")
        defaults.set(true, forKey: "hasCompletedOnboarding")
        defaults.set("sonnet", forKey: "model")

        // First 0.6.0 migration activates existing 0.5.1 choice.
        XCTAssertEqual(AppSettings.migrateAIActivationIfNeeded(defaults: defaults), .activated)

        // User explicitly skips AI later.
        let settings = AppSettings(defaults: defaults)
        settings.skipAI()
        XCTAssertEqual(settings.aiActivationState, .skipped)

        // Restart: migration runs again as a no-op and never resets `.skipped` back to `.activated`.
        XCTAssertEqual(AppSettings.migrateAIActivationIfNeeded(defaults: defaults), .skipped)
        let restarted = AppSettings(defaults: defaults)
        XCTAssertEqual(restarted.aiActivationState, .skipped)
        XCTAssertFalse(restarted.isAIActivated)
        XCTAssertTrue(restarted.isAISkipped)
        XCTAssertFalse(restarted.needsSetup(missingRequiredPermissions: false))

        // Revoked macOS permissions reopen onboarding for permissions only without resetting skip/AI state.
        XCTAssertTrue(restarted.needsSetup(missingRequiredPermissions: true))
        XCTAssertTrue(restarted.onboardingReturnsForPermissionsOnly(missingRequiredPermissions: true))
        XCTAssertEqual(restarted.aiActivationState, .skipped)
    }

    func testLegacyDataMigrationPlusActivationMigrationPreservesOldChoice() {
        let oldDomain = makeDefaults(label: "old-051")
        let newDomain = makeDefaults(label: "new-060")
        oldDomain.defaults.set(true, forKey: "hasCompletedOnboarding")
        oldDomain.defaults.set("haiku", forKey: "model")

        LegacyDataMigration.runIfNeeded(
            context: LegacyDataMigration.Context(
                bundleIdentifier: "app.hyperglide.mac",
                defaults: newDomain.defaults,
                newDefaultsDomain: newDomain.name,
                sources: [
                    RenameMigration.Source(
                        defaultsDomain: oldDomain.name,
                        keychainService: "app.glide.mac",
                        supportFolder: "Glide",
                        cachesFolder: "Glide"
                    ),
                ],
                targetKeychainService: "app.hyperglide.mac",
                supportDirectory: nil,
                cachesDirectory: nil,
                keychain: InertKeychainMigrator()
            ),
            touchKeychain: false
        )

        XCTAssertEqual(AppSettings.migrateAIActivationIfNeeded(defaults: newDomain.defaults), .activated)
        let migrated = AppSettings(defaults: newDomain.defaults)
        XCTAssertEqual(migrated.model, "haiku")
        XCTAssertTrue(migrated.isAIActivated)
    }

    // MARK: - Both Command Bars & Draft Preservation

    func testBothCommandBarsShowChooseAIWithoutEffortAndShowActionInConversation() {
        let keys = APIKeyStore(allowsEnvironment: false, environment: { [:] })
        keys.usesKeychain = false

        for hybrid in [false, true] {
            for (lang, expectedLabel) in [(InterfaceLanguage.polish, "Wybierz AI"), (.english, "Choose AI")] {
                let (_, defaults) = makeDefaults(label: "bar-\(hybrid)-\(lang.rawValue)")
                let settings = AppSettings(defaults: defaults, preferredLanguages: ["en-US"])
                settings.interfaceLanguage = lang
                settings.hybridBar = hybrid
                settings.skipAI()

                let panel = CommandPanelController(settings: settings, offscreen: true, keys: keys)
                let delegate = SpyPanelDelegate(settings: settings)
                panel.delegate = delegate
                panel.setSetupHint(L10n.tr("app.hint.choose_ai"), actionTitle: L10n.tr("bar.hint.choose_ai")) {
                    delegate.panelRequestedAISetup()
                }
                defer { panel.hide() }

                XCTAssertEqual(panel.model.modelID, AppSettings.unselectedModelID)
                XCTAssertEqual(CommandBarComposer.modelLabel(for: panel.model.modelID), expectedLabel)
                XCTAssertEqual(panel.model.effortOptions, [], "Inactive AI must not expose reasoning levels")
                XCTAssertEqual(panel.model.effort, "")
                XCTAssertEqual(panel.model.setupHintActionTitle, expectedLabel)

                // Open the bar for typing: both bars show Choose AI without effort and keep the setup hint visible.
                panel.focusInput()
                XCTAssertTrue(panel.isVisible)
                XCTAssertEqual(panel.model.surface, .typing)
                XCTAssertTrue(panel.model.showsComposerToolbar)
                XCTAssertTrue(panel.model.sheetIsVisible)
                XCTAssertFalse(panel.model.usesHybridCard)
                XCTAssertEqual(panel.model.setupHintActionTitle, expectedLabel)

                // Also in conversation (e.g. after running a local command while visible), both bars keep the action visible.
                panel.showLocalFeedback("Zapisano notatkę.", error: false)
                XCTAssertEqual(panel.model.surface, .conversation)
                XCTAssertTrue(panel.model.sheetIsVisible)
                XCTAssertEqual(panel.model.usesHybridCard, hybrid)
                XCTAssertEqual(panel.model.showsHistory, !hybrid)
                XCTAssertEqual(panel.model.latestReply?.text, "Zapisano notatkę.")
                XCTAssertTrue(panel.model.showsComposerToolbar)
                XCTAssertEqual(panel.model.setupHintActionTitle, expectedLabel)

                // Resigning key focus and receiving another local result moves through finished back to conversation.
                panel.resignKeyFocus()
                panel.showLocalFeedback("Dodano wpis.", error: false)
                XCTAssertEqual(panel.model.surface, .finished)
                XCTAssertTrue(panel.model.sheetIsVisible)
                XCTAssertEqual(panel.model.usesHybridCard, hybrid)
                panel.focusInput()
                XCTAssertEqual(panel.model.surface, .conversation)
                XCTAssertTrue(panel.model.sheetIsVisible)
                XCTAssertEqual(panel.model.usesHybridCard, hybrid)
                XCTAssertEqual(panel.model.setupHintActionTitle, expectedLabel)

                panel.model.onSetupHintAction?()
                XCTAssertEqual(delegate.aiSetupRequests, 1)
                panel.model.onOpenAISetup()
                XCTAssertEqual(delegate.aiSetupRequests, 2)

                // Selecting a model activates AI and restores effort options without restart.
                panel.model.onSelectModel("sonnet")
                XCTAssertTrue(settings.isAIActivated)
                XCTAssertEqual(panel.model.modelID, "sonnet")
                XCTAssertEqual(panel.model.effortOptions, ["low", "medium", "high"])
            }
        }
    }

    func testPreserveDraftIfEmptyKeepsTextAndTranscriptWithoutOverwritingNewerDraft() {
        let (_, defaults) = makeDefaults(label: "draft-preserve")
        let settings = AppSettings(defaults: defaults, preferredLanguages: ["pl-PL"])
        settings.skipAI()

        let panel = CommandPanelController(settings: settings, offscreen: true)
        let delegate = SpyPanelDelegate(settings: settings)
        panel.delegate = delegate
        panel.show()
        defer { panel.hide() }

        // Blocked submit restores draft when field is empty.
        panel.focusInput()
        panel.debugSetInput("Przygotuj podsumowanie")
        panel.model.onReturn()
        XCTAssertEqual(delegate.submitted, ["Przygotuj podsumowanie"])
        panel.preserveDraftIfEmpty("Przygotuj podsumowanie")
        XCTAssertEqual(panel.model.input, "Przygotuj podsumowanie")

        // If user already started typing a newer draft, preserveDraftIfEmpty must NOT overwrite it.
        panel.debugSetInput("Nowszy szkic użytkownika")
        panel.preserveDraftIfEmpty("Stary transkrypt głosowy")
        XCTAssertEqual(panel.model.input, "Nowszy szkic użytkownika")

        // Blocked retry forwards instruction without auto-sending or losing it.
        panel.debugSetInput("")
        panel.agentTaskStarted("Ponów to zadanie")
        panel.agentPhaseChanged(.acting)
        panel.agentError("Brak połączenia")
        panel.agentPhaseChanged(.error("Brak połączenia"))
        panel.model.onRetry()
        XCTAssertEqual(delegate.submitted.last, "Ponów to zadanie")
        panel.preserveDraftIfEmpty("Ponów to zadanie")
        XCTAssertEqual(panel.model.input, "Ponów to zadanie")
    }

    // MARK: - Local Commands When AI Is Skipped

    func testLocalCommandsRunWhenAISkippedAndEffortChangeIsRefused() async {
        let (_, defaults) = makeDefaults(label: "local-skipped")
        let settings = AppSettings(defaults: defaults, preferredLanguages: ["pl-PL"])
        settings.skipAI()

        var events: [String] = []
        var feedbacks: [(String, Bool)] = []
        let perf = PerfTrace(file: FileManager.default.temporaryDirectory.appendingPathComponent("perf-\(UUID().uuidString).jsonl"),
                             isEnabled: { false })
        let router = LocalCommandRouter(
            settings: settings,
            confirm: { _ in true },
            hideBar: { events.append("hideBar") },
            openSettings: { events.append("settings") },
            clearDrawings: { events.append("clearDrawings") },
            newConversation: { events.append("newConversation") },
            setRecording: { _ in },
            setConversation: { _ in },
            feedback: { text, isError in feedbacks.append((text, isError)) },
            actions: LocalCommandActions(
                openT3: { _ in "Otwarto T3 Code." },
                screenStudio: { _ in "ok" },
                note: { _ in "zapisano" }
            ),
            perf: perf
        )

        XCTAssertTrue(router.handle("Pokaż notatki", agentBusy: false))
        await router.currentTask?.value
        XCTAssertTrue(router.handle("Otwórz ustawienia Hyperglide", agentBusy: false))
        XCTAssertTrue(router.handle("Ukryj pasek", agentBusy: false))
        XCTAssertEqual(events, ["settings", "hideBar"])

        // Effort change must be refused cleanly while AI is skipped.
        XCTAssertTrue(router.handle("Ustaw effort na wysoki", agentBusy: false))
        XCTAssertEqual(feedbacks.last?.1, true)
        XCTAssertFalse(settings.isAIActivated)
        XCTAssertTrue(settings.isAISkipped)
    }

    // MARK: - Onboarding Skip & Codex Readiness Separation

    func testOnboardingSkipAndCodexReadinessAreSeparatedInPLAndEN() async throws {
        let keys = APIKeyStore()
        keys.usesKeychain = false

        for lang in [InterfaceLanguage.polish, .english] {
            let (_, defaults) = makeDefaults(label: "onboarding-\(lang.rawValue)")
            let settings = AppSettings(defaults: defaults, preferredLanguages: ["en-US"])
            settings.interfaceLanguage = lang
            let perms = MockOnboardingPermissions()

            let codexStatus = TestBox<CodexAccountStatus?>(nil)
            let claudeStatusCalls = TestBox(0)
            let controller = OnboardingWindowController(
                settings: settings,
                claudeStatus: {
                    claudeStatusCalls.value += 1
                    return ClaudeStatus()
                },
                permissions: perms,
                hotKeyName: "⌥Space",
                keys: keys,
                codexStatusProvider: { codexStatus.value },
                makeProviderState: { self.makeStubProviderState() }
            )

            let window = controller.windowForTesting
            let flow = controller.flowForTesting
            XCTAssertEqual(window.frame.width, 560, accuracy: 1)

            // Clean profile does not run Claude status check in background on prepare/appear.
            flow.onAppear()
            try await Task.sleep(for: .milliseconds(20))
            XCTAssertEqual(claudeStatusCalls.value, 0)

            window.contentView?.layoutSubtreeIfNeeded()
            AccessibleTexts.enable(true)
            defer {
                AccessibleTexts.enable(false)
                window.close()
            }
            window.contentView?.layoutSubtreeIfNeeded()
            _ = AccessibleTexts.all(in: window)
            try await Task.sleep(for: .milliseconds(30))
            let texts = AccessibleTexts.all(in: window)
            let expectedSkipTitle = L10n.tr("onboarding.ai.skip", language: lang.resolved())
            XCTAssertTrue(texts.contains(expectedSkipTitle), "Expected skip button '\(expectedSkipTitle)' in \(texts)")
            XCTAssertTrue(texts.contains { $0.contains(L10n.tr("onboarding.ai.choose_placeholder", language: lang.resolved())) })

            // Codex without confirmed ChatGPT session is never ready even though apiSetupProblem == nil.
            flow.selectProvider("codex")
            XCTAssertNil(controller.draftSettingsForTesting.apiSetupProblem(keys: keys))
            XCTAssertFalse(CodexAccountDisplay.notChecked.isReady)
            XCTAssertFalse(CodexAccountDisplay.status(.signedOut).isReady)
            XCTAssertTrue(CodexAccountDisplay.status(.chatGPT).isReady)
            XCTAssertFalse(flow.aiReady)
            XCTAssertEqual(flow.aiState, .denied)

            codexStatus.value = .chatGPT
            flow.refreshCodexStatus()
            XCTAssertTrue(flow.aiReady)
            XCTAssertEqual(flow.aiState, .granted)

            // Explicit skip separates skip state from AI readiness and survives window close.
            flow.skipAI()
            XCTAssertTrue(settings.isAISkipped)
            XCTAssertFalse(settings.isAIActivated)
            XCTAssertEqual(flow.selectedProviderTag, "")
            XCTAssertEqual(flow.aiState, .notDetermined)
        }
    }

    // MARK: - Audit Cases: No Momentary Activation, Navigation Isolation & Permissions Parity

    func testAssigningModelOrSelectingProviderAfterSkipNeverActivatesAI() {
        let (_, defaults) = makeDefaults(label: "skip-no-auto-activate")
        let keys = APIKeyStore()
        keys.usesKeychain = false
        let settings = AppSettings(defaults: defaults, preferredLanguages: ["en-US"])
        settings.skipAI()

        var observedStates: [AIActivationState] = []
        let cancellable = settings.$aiActivationState.sink { observedStates.append($0) }
        defer { cancellable.cancel() }

        settings.model = "codex/gpt-6.3-astra"
        settings.selectProvider("openai")
        settings.model = "ollama/qwen3.5"

        XCTAssertFalse(observedStates.contains(.activated), "Assigning model after skip must never activate AI, even momentarily")
        XCTAssertEqual(settings.aiActivationState, .skipped)
        XCTAssertFalse(settings.isAIActivated)
        XCTAssertTrue(settings.isAISkipped)
        XCTAssertNil(settings.selectedAPIConfig(keys: keys))

        let restarted = AppSettings(defaults: defaults, preferredLanguages: ["en-US"])
        XCTAssertEqual(restarted.aiActivationState, .skipped)
        XCTAssertFalse(restarted.isAIActivated)
    }

    func testOnboardingSkipBrowseUnreadyCodexCancelAndRestartPreservesSkipAndModel() {
        let (_, defaults) = makeDefaults(label: "browse-codex-cancel")
        let keys = APIKeyStore()
        keys.usesKeychain = false
        let settings = AppSettings(defaults: defaults, preferredLanguages: ["pl-PL"])
        settings.skipAI()
        XCTAssertEqual(settings.model, "sonnet")

        var observedStates: [AIActivationState] = []
        var observedModels: [String] = []
        let c1 = settings.$aiActivationState.dropFirst().sink { observedStates.append($0) }
        let c2 = settings.$model.dropFirst().sink { observedModels.append($0) }
        defer { c1.cancel(); c2.cancel() }

        let perms = MockOnboardingPermissions()
        let controller = OnboardingWindowController(
            settings: settings,
            claudeStatus: { ClaudeStatus() },
            permissions: perms,
            hotKeyName: "⌥Space",
            keys: keys,
            codexStatusProvider: { .signedOut },
            makeProviderState: { self.makeStubProviderState() }
        )

        let draftSettings = controller.draftSettingsForTesting
        let flow = controller.flowForTesting
        let window = controller.windowForTesting
        flow.onAppear()

        // Simulate browsing unready Codex in onboarding, then cancelling (closing without confirmation).
        flow.selectProvider("codex")
        XCTAssertEqual(draftSettings.model, "codex/gpt-6.3-astra")
        XCTAssertFalse(flow.aiReady)
        window.close()

        XCTAssertTrue(observedStates.isEmpty, "Browsing another provider must not change or momentarily activate AI")
        XCTAssertTrue(observedModels.isEmpty, "Browsing another provider must not mutate the active model")
        XCTAssertEqual(settings.aiActivationState, .skipped)
        XCTAssertEqual(settings.model, "sonnet")

        let restarted = AppSettings(defaults: defaults, preferredLanguages: ["pl-PL"])
        XCTAssertEqual(restarted.aiActivationState, .skipped)
        XCTAssertEqual(restarted.model, "sonnet")
        XCTAssertFalse(restarted.isAIActivated)
    }

    func testExplicitReturnFromSkipToDefaultSonnetWorksThroughBarAndVoiceAndExplicitAction() {
        // 1. Command bar menu pick back to default "sonnet"
        let (_, d1) = makeDefaults(label: "return-sonnet-bar")
        let s1 = AppSettings(defaults: d1, preferredLanguages: ["pl-PL"])
        s1.skipAI()
        XCTAssertEqual(s1.model, "sonnet")

        let panel = CommandPanelController(settings: s1, offscreen: true)
        let delegate = SpyPanelDelegate(settings: s1)
        panel.delegate = delegate
        defer { panel.hide() }
        XCTAssertEqual(panel.model.modelID, AppSettings.unselectedModelID)
        panel.model.onSelectModel("sonnet")
        XCTAssertTrue(s1.isAIActivated)
        XCTAssertEqual(s1.model, "sonnet")
        XCTAssertEqual(panel.model.modelID, "sonnet")
        XCTAssertEqual(panel.model.effortOptions, ["low", "medium", "high"])

        // 2. Voice command ("Wróć do Sonneta") back to default "sonnet"
        let (_, d2) = makeDefaults(label: "return-sonnet-voice")
        let s2 = AppSettings(defaults: d2, preferredLanguages: ["pl-PL"])
        s2.skipAI()
        var feedbacks: [(String, Bool)] = []
        let perf = PerfTrace(file: FileManager.default.temporaryDirectory.appendingPathComponent("perf-\(UUID().uuidString).jsonl"),
                             isEnabled: { false })
        let router = LocalCommandRouter(
            settings: s2,
            confirm: { _ in true },
            hideBar: {},
            openSettings: {},
            clearDrawings: {},
            setRecording: { _ in },
            setConversation: { _ in },
            feedback: { text, isError in feedbacks.append((text, isError)) },
            actions: LocalCommandActions(openT3: { _ in "" }, screenStudio: { _ in "" }, note: { _ in "" }),
            perf: perf
        )
        XCTAssertTrue(router.handle("Wróć do Sonneta", agentBusy: false))
        XCTAssertTrue(s2.isAIActivated)
        XCTAssertEqual(s2.model, "sonnet")
        XCTAssertEqual(feedbacks.last?.1, false)

        // 3. Explicit Settings action (`activateAI(model:)`) back to default "sonnet"
        let (_, d3) = makeDefaults(label: "return-sonnet-settings")
        let s3 = AppSettings(defaults: d3, preferredLanguages: ["pl-PL"])
        s3.skipAI()
        s3.activateAI(model: s3.model)
        XCTAssertTrue(s3.isAIActivated)
        XCTAssertEqual(s3.model, "sonnet")
    }

    func testOnboardingContinueAnywayAndStartRequirePermissionsWhenSkipped() async {
        let (_, defaults) = makeDefaults(label: "onboarding-permissions-gate")
        let keys = APIKeyStore()
        keys.usesKeychain = false
        let settings = AppSettings(defaults: defaults, preferredLanguages: ["en-US"])
        settings.interfaceLanguage = .english
        let perms = MockOnboardingPermissions()
        perms.states[.screenRecording] = .denied
        perms.states[.accessibility] = .granted

        let finishedCount = TestBox(0)
        let controller = OnboardingWindowController(
            settings: settings,
            claudeStatus: { ClaudeStatus() },
            permissions: perms,
            hotKeyName: "⌥Space",
            keys: keys,
            codexStatusProvider: { nil },
            makeProviderState: { self.makeStubProviderState() }
        )
        controller.onFinish = { finishedCount.value += 1 }
        let window = controller.windowForTesting
        let flow = controller.flowForTesting
        flow.onAppear()
        window.contentView?.layoutSubtreeIfNeeded()

        AccessibleTexts.enable(true)
        defer {
            AccessibleTexts.enable(false)
            window.close()
        }
        _ = AccessibleTexts.all(in: window)
        try? await Task.sleep(for: .milliseconds(30))
        let texts = AccessibleTexts.all(in: window)
        XCTAssertTrue(texts.contains("Continue anyway"), "Expected Continue anyway button in \(texts)")
        XCTAssertTrue(texts.contains("Skip for now"), "Expected Skip button in \(texts)")
        XCTAssertTrue(texts.contains("Start"), "Expected Start button in \(texts)")

        // While Screen Recording is missing, neither Continue anyway nor Start may complete onboarding.
        XCTAssertFalse(flow.canContinueAnyway)
        XCTAssertFalse(flow.canStart)
        flow.continueAnyway()
        flow.start()
        XCTAssertEqual(finishedCount.value, 0)
        XCTAssertFalse(settings.hasCompletedOnboarding)
        XCTAssertEqual(settings.aiActivationState, .unconfigured)

        // Skipping AI still keeps Start disabled while Screen Recording is denied.
        flow.skipAI()
        XCTAssertTrue(settings.isAISkipped)
        XCTAssertFalse(flow.canStart)
        flow.start()
        XCTAssertEqual(finishedCount.value, 0)
        XCTAssertFalse(settings.hasCompletedOnboarding)

        // Once required permissions are granted, Start succeeds with AI still skipped.
        perms.states[.screenRecording] = .granted
        controller.refreshPermissionsForTesting()
        XCTAssertTrue(flow.canStart)
        flow.start()

        XCTAssertEqual(finishedCount.value, 1)
        XCTAssertTrue(settings.hasCompletedOnboarding)
        XCTAssertTrue(settings.isAISkipped)
        XCTAssertFalse(settings.isAIActivated)
    }

    func testInMemoryDraftNeverTouchesDiskOrLiveProfile() {
        let (_, defaults) = makeDefaults(label: "in-memory-draft")
        let settings = AppSettings(defaults: defaults, preferredLanguages: ["en-US"])
        settings.skipAI()
        settings.setBaseURL("http://192.168.1.50:11434", for: .ollama)
        settings.setImageMode(.always, for: .ollama)

        let draft = AppSettings.makeInMemoryDraft(copying: settings)
        XCTAssertEqual(draft.providerBaseURLs["ollama"], "http://192.168.1.50:11434")
        XCTAssertEqual(draft.imageMode(for: .ollama), .always)

        draft.setBaseURL("", for: .ollama)
        draft.setImageMode(.never, for: .ollama)
        draft.selectProvider("codex")
        draft.model = "codex/gpt-6.3-astra"

        XCTAssertNil(draft.providerBaseURLs["ollama"])
        XCTAssertEqual(settings.providerBaseURLs["ollama"], "http://192.168.1.50:11434")
        XCTAssertEqual(settings.imageMode(for: .ollama), .always)
        XCTAssertEqual(settings.model, "sonnet")
        XCTAssertEqual(settings.aiActivationState, .skipped)
    }

    func testOnboardingCommitRejectsInUseConnectionPreservesDraftAndRestoresDefaultOnNilURL() async {
        let keys = APIKeyStore()
        keys.usesKeychain = false

        for lang in [InterfaceLanguage.polish, .english] {
            let (_, defaults) = makeDefaults(label: "onboarding-in-use-\(lang.rawValue)")
            let settings = AppSettings(defaults: defaults, preferredLanguages: ["en-US"])
            settings.interfaceLanguage = lang
            settings.setBaseURL("http://192.168.1.50:11434", for: .ollama)
            settings.setImageMode(.always, for: .ollama)
            settings.activateAI(model: "ollama/llama3")

            let busy = TestBox(true)
            settings.isConnectionInUse = { $0 == "ollama" && busy.value }

            let finishedCount = TestBox(0)
            let controller = OnboardingWindowController(
                settings: settings,
                claudeStatus: { ClaudeStatus() },
                permissions: MockOnboardingPermissions(),
                hotKeyName: "⌥Space",
                keys: keys,
                codexStatusProvider: { nil },
                makeProviderState: { self.makeStubProviderState() }
            )
            controller.onFinish = { finishedCount.value += 1 }

            let draft = controller.draftSettingsForTesting
            let flow = controller.flowForTesting
            let window = controller.windowForTesting
            flow.onAppear()

            // Edit draft: remove custom base URL (restoring default), change image mode and model.
            XCTAssertTrue(draft.setBaseURL("", for: .ollama))
            draft.setImageMode(.never, for: .ollama)
            draft.model = "ollama/qwen3.5"
            XCTAssertEqual(flow.providerState.baseURLDraft, "")

            AccessibleTexts.enable(true)
            defer {
                AccessibleTexts.enable(false)
                window.close()
            }
            window.contentView?.layoutSubtreeIfNeeded()
            _ = AccessibleTexts.all(in: window)
            try? await Task.sleep(for: .milliseconds(30))
            let initialTexts = AccessibleTexts.all(in: window)
            let startTitle = L10n.tr("onboarding.footer.start", language: lang.resolved())
            XCTAssertTrue(initialTexts.contains(startTitle), "Missing '\(startTitle)' in \(initialTexts)")
            XCTAssertTrue(flow.canStart)

            flow.start()

            // While connection is busy: nothing committed, onboarding not finished, draft kept, error shown.
            XCTAssertEqual(finishedCount.value, 0)
            XCTAssertFalse(settings.hasCompletedOnboarding)
            XCTAssertEqual(settings.providerBaseURLs["ollama"], "http://192.168.1.50:11434")
            XCTAssertEqual(settings.imageMode(for: .ollama), .always)
            XCTAssertEqual(settings.model, "ollama/llama3")
            XCTAssertNil(draft.providerBaseURLs["ollama"])
            XCTAssertEqual(flow.providerState.baseURLDraft, "")
            XCTAssertEqual(draft.imageMode(for: .ollama), .never)
            XCTAssertEqual(draft.model, "ollama/qwen3.5")

            let expectedError = L10n.tr("provider.key.in_use", language: lang.resolved())
            XCTAssertEqual(flow.saveError, expectedError)
            try? await Task.sleep(for: .milliseconds(20))
            window.contentView?.layoutSubtreeIfNeeded()
            let errorTexts = AccessibleTexts.all(in: window)
            XCTAssertTrue(errorTexts.contains(expectedError), "Missing '\(expectedError)' in \(errorTexts)")

            // Once no longer busy: Start commits nil URL (restores default), image mode, model, and finishes.
            busy.value = false
            flow.start()

            XCTAssertEqual(finishedCount.value, 1)
            XCTAssertTrue(settings.hasCompletedOnboarding)
            XCTAssertNil(settings.providerBaseURLs["ollama"], "Cleared custom URL must restore default")
            XCTAssertEqual(settings.baseURL(for: .ollama), ModelPreset.ollama.baseURL)
            XCTAssertEqual(settings.imageMode(for: .ollama), .never)
            XCTAssertEqual(settings.model, "ollama/qwen3.5")
            XCTAssertTrue(settings.isAIActivated)
        }
    }

    func testOnboardingOnAppearPreservesEditedDraftAcrossReappearWithoutExternalSettingsChange() {
        let keys = APIKeyStore()
        keys.usesKeychain = false
        let (_, defaults) = makeDefaults(label: "onboarding-draft-reappear")
        let settings = AppSettings(defaults: defaults, preferredLanguages: ["en-US"])
        settings.setBaseURL("http://192.168.1.50:11434", for: .ollama)
        settings.setImageMode(.always, for: .ollama)
        settings.activateAI(model: "ollama/llama3")

        let controller = OnboardingWindowController(
            settings: settings,
            claudeStatus: { ClaudeStatus() },
            permissions: MockOnboardingPermissions(),
            hotKeyName: "⌥Space",
            keys: keys,
            codexStatusProvider: { nil },
            makeProviderState: { self.makeStubProviderState() }
        )
        let draft = controller.draftSettingsForTesting
        let flow = controller.flowForTesting
        flow.onAppear()

        XCTAssertTrue(draft.setBaseURL("", for: .ollama))
        draft.setImageMode(.never, for: .ollama)
        draft.model = "ollama/qwen3.5"

        // Re-running onAppear when settings did not change externally must preserve the draft and providerState.
        flow.onAppear()
        XCTAssertNil(draft.providerBaseURLs["ollama"])
        XCTAssertEqual(flow.providerState.baseURLDraft, "")
        XCTAssertEqual(draft.imageMode(for: .ollama), .never)
        XCTAssertEqual(draft.model, "ollama/qwen3.5")
        XCTAssertEqual(flow.selectedProviderTag, "ollama")
    }

    func testSettingsAISectionRequiresConfirmedClaudeToReturnToDefaultSonnet() async {
        let keys = APIKeyStore()
        keys.usesKeychain = false
        let useTitle = L10n.tr("onboarding.ai.use_model", language: .english)

        // 1. Unconfirmed/signed-out Claude must NOT expose explicit activation or silently activate.
        let (_, d1) = makeDefaults(label: "settings-claude-unready")
        let s1 = AppSettings(defaults: d1, preferredLanguages: ["en-US"])
        s1.interfaceLanguage = .english
        s1.skipAI()
        let unreadyClaude = UIClaudeStatusModel(fetch: {
            ClaudeStatus(cliPath: "/usr/local/bin/claude", version: "2.1.0", loggedIn: false)
        })
        let unreadyWindow = hostSettingsAI(settings: s1, keys: keys, claude: unreadyClaude)
        AccessibleTexts.enable(true)
        _ = AccessibleTexts.all(in: unreadyWindow)
        unreadyClaude.recheck()
        try? await Task.sleep(for: .milliseconds(40))
        unreadyWindow.contentView?.layoutSubtreeIfNeeded()
        let unreadyTexts = AccessibleTexts.all(in: unreadyWindow)
        XCTAssertFalse(unreadyTexts.contains(useTitle), "Unready Claude must not expose '\(useTitle)' in \(unreadyTexts)")
        XCTAssertFalse(SettingsAISectionView.canExplicitlyActivate(settings: s1, keys: keys, claudeReady: unreadyClaude.isReady, codexStatus: nil))
        XCTAssertFalse(SettingsAISectionView.explicitlyActivateIfAllowed(settings: s1, keys: keys, claudeReady: unreadyClaude.isReady, codexStatus: nil))
        XCTAssertFalse(s1.isAIActivated)
        XCTAssertTrue(s1.isAISkipped)
        AccessibleTexts.enable(false)
        unreadyWindow.close()

        // 2. Confirmed Claude allows explicit return to default Sonnet without silent activation beforehand.
        let (_, d2) = makeDefaults(label: "settings-claude-ready")
        let s2 = AppSettings(defaults: d2, preferredLanguages: ["en-US"])
        s2.interfaceLanguage = .english
        s2.skipAI()
        let readyClaude = UIClaudeStatusModel(fetch: {
            ClaudeStatus(cliPath: "/usr/local/bin/claude", version: "2.1.0", loggedIn: true, authMethod: "claude.ai")
        })
        let readyWindow = hostSettingsAI(settings: s2, keys: keys, claude: readyClaude)
        AccessibleTexts.enable(true)
        defer {
            AccessibleTexts.enable(false)
            readyWindow.close()
        }
        _ = AccessibleTexts.all(in: readyWindow)
        readyClaude.recheck()
        try? await Task.sleep(for: .milliseconds(40))
        XCTAssertFalse(s2.isAIActivated, "Status check must not silently activate AI")
        XCTAssertTrue(s2.isAISkipped)

        readyWindow.contentView?.layoutSubtreeIfNeeded()
        let readyTexts = AccessibleTexts.all(in: readyWindow)
        XCTAssertTrue(readyTexts.contains(useTitle), "Confirmed Claude must expose '\(useTitle)' in \(readyTexts)")
        XCTAssertTrue(SettingsAISectionView.canExplicitlyActivate(settings: s2, keys: keys, claudeReady: readyClaude.isReady, codexStatus: nil))
        XCTAssertTrue(SettingsAISectionView.explicitlyActivateIfAllowed(settings: s2, keys: keys, claudeReady: readyClaude.isReady, codexStatus: nil))

        XCTAssertTrue(s2.isAIActivated)
        XCTAssertEqual(s2.model, "sonnet")
    }

    func testCommandPanelOffscreenIsolatesDefaultKeyStoreAndObservesInjectedStore() async {
        let (_, defaults) = makeDefaults(label: "panel-keystore-isolation")
        let settings = AppSettings(defaults: defaults, preferredLanguages: ["en-US"])
        settings.skipAI()

        // Default offscreen panel ignores shared Keychain/environment and isolates model menu lookup.
        let offscreenPanel = CommandPanelController(settings: settings, offscreen: true)
        defer { offscreenPanel.hide() }
        XCTAssertFalse(offscreenPanel.model.modelSections.contains { $0.id == ModelPreset.openai.id })

        // Injected stub store drives both initial modelMenuSections and revision-triggered rebuilds.
        let storage = StubAPIKeyStorage()
        let stubKeys = APIKeyStore(
            storage: storage,
            allowsEnvironment: false,
            environment: { [:] },
            address: { [weak settings] in settings?.keyAddress(for: $0) }
        )
        let injectedPanel = CommandPanelController(settings: settings, offscreen: true, keys: stubKeys)
        defer { injectedPanel.hide() }

        XCTAssertFalse(injectedPanel.model.modelSections.contains { $0.id == ModelPreset.openai.id })
        let change = stubKeys.save("stub-test-key", for: ModelPreset.openai.id, address: settings.keyAddress(for: .openai))
        XCTAssertEqual(change, .done)

        try? await Task.sleep(for: .milliseconds(30))
        XCTAssertTrue(injectedPanel.model.modelSections.contains { $0.id == ModelPreset.openai.id })
        XCTAssertFalse(offscreenPanel.model.modelSections.contains { $0.id == ModelPreset.openai.id })
    }

    private func hostSettingsAI(settings: AppSettings, keys: APIKeyStore, claude: UIClaudeStatusModel) -> NSWindow {
        let state = makeStubProviderState()
        let view = SettingsAISectionView(settings: settings, claude: claude, keys: keys, providerState: state)
            .environment(\.colorScheme, .dark)
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(x: 0, y: 0, width: 640, height: 520)
        let window = NSWindow(
            contentRect: host.frame,
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.alphaValue = 0
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        return window
    }
}

@MainActor
private final class TestBox<Value> {
    var value: Value
    init(_ value: Value) { self.value = value }
}

private final class StubAPIKeyStorage: APIKeyStorage {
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
private final class SpyPanelDelegate: PanelDelegate {
    let settings: AppSettings
    var submitted: [String] = []
    var settingsRequests = 0
    var aiSetupRequests = 0

    init(settings: AppSettings) { self.settings = settings }

    func panelSubmitted(_ text: String) { submitted.append(text) }
    func panelRequestedStop() {}
    func panelToggledVoice() {}
    func panelCancelledVoice() {}
    func panelRequestedNewConversation() {}
    func panelRequestedSettings() { settingsRequests += 1 }
    func panelRequestedAISetup() { aiSetupRequests += 1 }
    func panelSelectedModel(_ modelID: String) { settings.activateAI(model: modelID) }
}

private struct InertKeychainMigrator: KeychainMigrating {
    func listAccounts(service: String) -> Result<[String], RenameMigration.KeychainOutcome> { .failure(.finished) }
    func exists(service: String, account: String) -> Bool { false }
    func readValue(service: String, account: String) -> Result<Data?, RenameMigration.KeychainOutcome> { .success(nil) }
    func add(_ value: Data, service: String, account: String) -> Bool { true }
}

@MainActor
private final class MockOnboardingPermissions: PermissionsProviding {
    var states: [PermissionKind: PermissionState] = [
        .screenRecording: .granted,
        .accessibility: .granted,
        .microphone: .notDetermined,
        .speechRecognition: .notDetermined,
    ]

    func state(_ kind: PermissionKind) -> PermissionState { states[kind] ?? .notDetermined }
    func request(_ kind: PermissionKind) async -> PermissionState { state(kind) }
    func openSystemSettings(_ kind: PermissionKind) {}
}
