import AppKit
import AVFoundation
import Combine
import GlideCore
import os

/// Wires the components together. Owns every long-lived object.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let log = Logger(subsystem: "app.hyperglide", category: "app")
    private let settings = AppSettings.shared

    private var permissions: PermissionsManager!
    private var perception: PerceptionEngine!
    private var overlay: OverlayController!
    private var executor: ActionExecutor!
    private var panel: CommandPanelController!
    private var speaker: ReplySpeaker!
    private var uiFanout: AgentUIFanout!
    private var session: ModelSessionRouter!
    private let apiKeys = APIKeyStore.shared
    private var agent: AgentController!
    private var speech: SpeechListener!
    private var activity: UserActivityMonitor!
    private var shortcuts: ShortcutCenter!
    /// Held-shortcut clips for GPT-6.3 Astra (screen frames + system sound, sent on release).
    private var astraClip: AstraClipController?
    /// The capture of the clip being recorded; a new one per clip.
    private var astraCapture: AstraCapture?
    /// The panel was hidden when the clip started: hide it again if the clip is cancelled.
    private var astraClipOpenedPanel = false
    /// When the clip being recorded started recording (the clip row counts the seconds).
    private var astraClipRecordingStartedAt: Date?
    private var statusItem: StatusItemController!
    private var loginItem: LoginItemController!
    private var localCommands: LocalCommandRouter!
    private lazy var notes = NoteShelf(settings: settings, screenCapture: perception.capture)
    private let studio = GlideStudioMode.shared
    private let cue = ZergCue()
    private var settingsWindow: SettingsWindowController!
    private var onboarding: OnboardingWindowController?
    private var licensesWindow: LicensesWindowController?

    private var cancellables = Set<AnyCancellable>()
    nonisolated(unsafe) private var sleepObserver: NSObjectProtocol?

    private var ptt = PushToTalkStateMachine()
    private var pttHoldTimer: Task<Void, Never>?
    private var pttOpenedPanel = false
    private var pttSessionStartTask: Task<Void, Never>?
    /// Every voice start and explicit stop claims it, so a start that finishes late never stops a newer session.
    private let voiceGate = VoiceStartGate()
    private var manualVoiceStarting = false
    private var activeTranscribingHideIfEmpty = false

    /// Coordinates `claude` binary discovery (cheap `stat` first, single background lookup fallback)
    /// and ensures prewarm starts as soon as the binary is found.
    private var claudeStartup: ClaudeStartupCoordinator!

    /// The API model the HTTP backend's conversation started with (and its provider), so a model picked
    /// in the middle of a task applies to the next task instead of the rest of this one.
    private let launchedAPI = APIConnectionPin()
    /// Whether the panel shows a setup hint, and when it was last re-checked because the panel opened
    /// or a task ended.
    private var showsSetupHint = false
    private var lastHintRefresh: ContinuousClock.Instant?

    // MARK: Launch

    /// The user's own app notes: ~/Library/Application Support/Hyperglide/AppNotes.json, `{"bundle.id": "note"}`.
    private static func loadAppNotes() {
        guard let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return }
        let url = support.appendingPathComponent("Hyperglide/AppNotes.json")
        guard let data = try? Data(contentsOf: url) else { return }
        AppNotes.custom = AppNotes.parse(data)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let arguments = CommandLine.arguments
        Self.loadAppNotes()
        // Before anything can edit an address.
        apiKeys.recordStartupAddresses(settings.legacyKeyAddresses)
        // Only the bundled app: `swift run` has preferences of its own,
        // which say nothing about where the app's keys were used.
        if Bundle.main.bundleIdentifier != nil { apiKeys.recordLegacyAddresses(settings.legacyKeyAddresses) }

        #if !DEBUG
        // The debug modes act with the app's own Accessibility and Screen Recording permissions and use the
        // saved keys, so a release build never runs them: any process could otherwise launch the app with
        // flags to read the screen, operate the Mac or send a key elsewhere. Build with `swift run` to use them.
        if let flag = DebugOptions.modeFlags.first(where: arguments.contains) {
            FileHandle.standardError.write(Data("\(flag) is only available in debug builds: swift run Glide \(flag) …\n".utf8))
            exit(2)
        }
        #endif

        if arguments.contains("--bench") {
            Task { [settings] in
                let code = await LatencyBench.run(arguments: arguments, settings: settings)
                exit(code)
            }
            return
        }
        if arguments.contains("--transcribe-bench") {
            Task { exit(await TranscribeBench.run(arguments: arguments)) }
            return
        }
        if arguments.contains("--list-models") {
            Task { [settings] in exit(await ModelListing.run(arguments: arguments, settings: settings)) }
            return
        }
        // The snapshot must never touch the Keychain (it could show a password prompt nobody answers).
        if arguments.contains("--panel-snapshot") { apiKeys.usesKeychain = false }

        permissions = PermissionsManager()
        perception = PerceptionEngine(settings: settings)
        overlay = OverlayController()
        executor = ActionExecutor(resolver: perception, overlay: overlay, settings: settings)

        // Debug modes that run the agent without the panel (so they never read other providers' keys).
        if arguments.contains("--dry-run") {
            let task = DebugOptions.value(after: "--dry-run", in: arguments) ?? "What's on my screen?"
            let options = DebugOptions(arguments: arguments)
            perception.start()
            Task { [settings, perception] in
                try? await Task.sleep(nanoseconds: 300_000_000)
                guard let perception else { exit(1) }
                exit(await DryRun.run(task: task, options: options, settings: settings, perception: perception))
            }
            return
        }
        if arguments.contains("--run-task") {
            perception.start()
            Task { [settings, perception, executor, permissions] in
                try? await Task.sleep(nanoseconds: 300_000_000)
                guard let perception, let executor, let permissions else { exit(1) }
                exit(await TaskRunner.run(arguments: arguments, settings: settings, perception: perception,
                                          executor: executor, permissions: permissions))
            }
            return
        }

        panel = CommandPanelController(settings: settings, studioMode: studio)
        speaker = ReplySpeaker(settings: settings)
        speech = SpeechListener(settings: settings, voiceModel: VoiceModelStore.shared)
        uiFanout = AgentUIFanout(panel: panel, speaker: speaker) { [weak self] in
            // Don't speak into the microphone, nor into the system sound of an Astra clip.
            guard let self else { return false }
            return self.isVoiceCaptureActive || self.isAstraClipCapturing || self.studio.isActive
        }

        let settings = self.settings
        // Runs on the main actor at launch and on every hotkey press, so it must never block.
        session = ModelSessionRouter(
            wantsAPI: { settings.apiPreset != nil },
            makeClaude: { [weak self] in ClaudeSession(configProvider: { [weak self] in self?.claudeLaunchConfig() }) },
            makeHTTP: { [weak self] in HTTPModelSession(configProvider: { [weak self] in try self?.httpSessionConfig() }) },
            wantsOpenCode: { settings.apiPreset?.backend == .openCode },
            makeOpenCode: { [weak self] in OpenCodeSession(configProvider: { [weak self] in try? self?.httpSessionConfig() }) })
        agent = AgentController(session: session, perception: perception, executor: executor, ui: uiFanout,
                                settings: { [apiKeys] in settings.agentSettings(keys: apiKeys) })
        // The key and address of the connection a task runs on stay as they are until it ends.
        let isInUse: @MainActor (String) -> Bool = { [weak self] in self?.agent?.connectionInUse?.provider == $0 }
        apiKeys.isInUse = isInUse
        settings.isConnectionInUse = isInUse
        // Instant shortcuts go to the app in front. When that is Glide itself (after Settings), the
        // keys would land here: nil sends the request to the model, which hands activation back first.
        agent.frontmostBundleID = {
            guard let app = NSWorkspace.shared.frontmostApplication,
                  app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return nil }
            return app.bundleIdentifier
        }
        // nil above also means "unknown", which still lets global shortcuts run: tell Glide apart.
        agent.frontmostIsSelf = {
            NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier
        }

        agent.effectiveEffort = { settings.selectedEffort }

        perception.start()

        if arguments.contains("--dump-screen") {
            dumpScreenAndExit()
            return
        }
        if let base = DebugOptions.value(after: "--panel-snapshot", in: arguments) {
            Task { await self.runSnapshots(base: base) }
            return
        }
        claudeStartup = ClaudeStartupCoordinator(prewarm: { [weak self] in self?.agent.prewarm() })
        settings.persistMigratedAIActivationIfNeeded()
        // Check cached/well-known paths via `stat` first; only fall back to a background login shell if needed.
        claudeStartup.prepare(usesClaudeCode: settings.usesClaudeCode, override: settings.claudePath)

        panel.delegate = self
        panel.setModel(settings.barModelID)

        agent.onPhaseChange = { [weak self] phase in self?.agentPhaseChanged(phase) }
        uiFanout.onTaskStarted = { [weak self] in self?.taskStarted() }
        uiFanout.onNeedsAISetup = { [weak self] instruction in self?.handleAISetupRequired(for: instruction) }

        wireLocalCommands()
        wireSpeech()
        setUpAstraClip()
        prepareVoiceModelIfVoiceIsUsed()
        wireActivityMonitor()
        setUpShortcuts()
        observeSettings()

        sleepObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.resetVoiceForSleep() }
        }

        loginItem = LoginItemController(service: SystemLoginItemService())

        let openLicenses: () -> Void = { [weak self] in self?.showLicenses() }

        statusItem = StatusItemController(
            settings: settings,
            hotKeyName: settings.hotKey.displayName,
            onShowNotes: panel.model.onOpenNotes,
            onShowPanel: { [weak self] in self?.showPanel() },
            onStopTask: { [weak self] in self?.stopTask() },
            onNewConversation: { [weak self] in self?.newConversation() },
            onSettings: { [weak self] in self?.settingsWindow.show() },
            onSetup: { [weak self] in self?.showOnboarding() },
            onLicenses: openLicenses,
            onQuit: { NSApp.terminate(nil) },
            studioMode: .shared,
            loginItem: loginItem,
            onLoginItemNeedsAttention: { [weak self] in self?.openLoginItemSettings() }
        )

        settingsWindow = SettingsWindowController(
            settings: settings,
            claudeStatus: { await ClaudeCLI.status(override: settings.claudePath) },
            permissions: permissions,
            shortcuts: shortcuts,
            loginItem: loginItem,
            onLicenses: openLicenses
        )

        let missingRequiredPermissions = PermissionKind.allCases.contains {
            $0.isRequired && permissions.state($0) != .granted
        }
        let needsSetup = settings.needsSetup(missingRequiredPermissions: missingRequiredPermissions)
        switch AppLaunchContext.initialPresentation(
            needsSetup: needsSetup,
            launchedAsLoginItem: AppLaunchContext.isLaunchedAsLoginItem()
        ) {
        case .none:
            break
        case .onboarding:
            showOnboarding()
        case .panel:
            showPanel()
        }

        // Spawn the Claude Code process now so the first instruction doesn't pay its startup cost
        // (or as soon as the background lookup finds the binary). Status checks run afterward so
        // they never block prewarm.
        prewarmAgentIfReady()

        Task { await refreshClaudeStatus() }
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let sleepObserver { NSWorkspace.shared.notificationCenter.removeObserver(sleepObserver) }
        sleepObserver = nil
        localCommands?.cancel()
        cue.stop()
        handlePTTEffects(ptt.resetAll())
        cancelAstraClip(reset: true)
        voiceGate.claim()
        manualVoiceStarting = false
        speech?.cancelPendingDeliveries()
        speech?.stop()
        speaker?.stop()
        activity?.stop()
        perception?.stop()
        session?.shutdown()
        shortcuts?.releaseAll()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showPanel()
        return true
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        loginItem?.refresh()
    }

    private func openLoginItemSettings() {
        settingsWindow.selectSection(.behavior)
        settingsWindow.show()
    }

    // MARK: Panel

    private func showPanel() {
        panel.focusInput()
        prewarmAgentIfReady()
        if settings.isAIActivated { session.warmUp() }
        refreshSetupHintIfStale()
    }

    private func prewarmAgentIfReady() {
        guard settings.isAIActivated else { return }
        claudeStartup.prewarmIfReady(usesClaudeCode: settings.usesClaudeCode)
    }

    /// The global shortcut. Hides the panel only when it already has the keyboard; when it is on
    /// screen but unfocused (the agent or the user clicked into another app), the user wants to type.
    /// A pending confirmation is never hidden this way (hiding declines it): the bar is focused instead.
    private func togglePanel() {
        if panel.isVisible && panelIsKey && !panel.hasPendingConfirmation {
            panel.hide()
        } else {
            showPanel()
        }
    }

    /// Every stop (the bar's Stop, Esc twice anywhere, the menu's Stop Task) goes through here. The bar stays open.
    private func stopTask() {
        if localCommands.isBusy && !agent.phase.isBusy {
            localCommands.cancel()
            return
        }
        panel.noteStopRequested()
        agent.stop()
    }

    /// Whether the command panel is the key window. CommandPanelController keeps its window private;
    /// it is the app's only non-activating panel.
    private var panelIsKey: Bool {
        NSApp.windows.contains { $0.isKeyWindow && $0.styleMask.contains(.nonactivatingPanel) }
    }

    private func newConversation() {
        guard !agent.phase.isBusy, !panel.hasPendingConfirmation else {
            if agent.phase.isBusy {
                panel.showLocalFeedback(LocalCommandRouter.Messages.busyNewConversation, error: true)
            }
            return
        }
        if localCommands.isBusy {
            panel.showLocalFeedback(LocalCommandRouter.Messages.busy, error: true)
            return
        }
        speaker.stop()
        if !isAstraClipCapturing { supersedeAstraClip() }
        agent.newConversation()
        panel.clearConversation()
        overlay.clearAnnotations()
        overlay.hideAgentCursor()
        panel.setLiveTranscript(nil)
    }

    private func showOnboarding() {
        let controller = OnboardingWindowController(
            settings: settings,
            claudeStatus: { [settings] in await ClaudeCLI.status(override: settings.claudePath) },
            permissions: permissions,
            hotKeyName: settings.hotKey.displayName
        )
        controller.onFinish = { [weak self] in
            guard let self else { return }
            self.onboarding = nil
            // Screen Recording may have just been granted: restart capture.
            self.perception.stop()
            self.perception.start()
            Task { await self.refreshClaudeStatus() }
            self.showPanel()
        }
        onboarding = controller
        controller.show()
    }

    private func showLicenses() {
        let controller = licensesWindow ?? LicensesWindowController()
        licensesWindow = controller
        controller.show()
    }

    private func refreshClaudeStatus() async {
        guard settings.isAIActivated else {
            setSetupHint(
                L10n.tr("app.hint.choose_ai"),
                actionTitle: L10n.tr("bar.hint.choose_ai"),
                action: { [weak self] in self?.openAISetup() }
            )
            return
        }
        if let preset = settings.apiPreset {
            if let problem = settings.apiSetupProblem(keys: apiKeys, menubarHint: true) {
                let repair = settings.apiKeyRepair(keys: apiKeys)
                setSetupHint(problem, actionTitle: repair?.title,
                             actionHintKey: repair?.hintKey ?? CommandPanelController.opensAISettingsHintKey,
                             action: repair.map { repair in { [weak self] in self?.repairAPIKey(repair) } })
                return
            }
            setSetupHint(nil)
            if preset.backend == .openCode {
                let model = settings.model
                if await OpenCodeCLI.resolve() == nil, settings.model == model {
                    setSetupHint(L10n.tr("app.hint.opencode_missing"))
                } else if settings.model == model {
                    session.warmUp() // Start OpenCode now: its first launch takes a moment.
                }
                return
            }
            if preset.isLocal { await checkLocalServer(preset) }
            return
        }
        let model = settings.model
        await claudeStartup.waitForLookup()
        let status = await ClaudeCLI.status(override: settings.claudePath)
        // The lookup can take seconds; a provider picked meanwhile has its own hint.
        guard settings.model == model else { return }
        if !status.isInstalled {
            setSetupHint(L10n.tr("app.hint.claude_missing"))
        } else if !status.loggedIn {
            setSetupHint(L10n.tr("app.hint.claude_signed_out"))
        } else {
            setSetupHint(nil)
        }
    }

    private func setSetupHint(_ hint: String?, actionTitle: String? = nil,
                              actionHintKey: String = CommandPanelController.opensAISettingsHintKey,
                              action: (() -> Void)? = nil) {
        showsSetupHint = hint != nil
        panel.setSetupHint(hint, actionTitle: actionTitle, actionHintKey: actionHintKey, action: action)
    }

    private func repairAPIKey(_ repair: APIKeyRepair) {
        switch repair {
        case .enterKey:
            let target: SettingsAITarget = settings.apiPreset.map { .provider($0.id) } ?? .overview
            openAISetup(target: target)
        case .retryRead:
            guard let presetID = settings.apiPreset?.id else { return }
            apiKeys.retry(presetID)
            Task { await refreshClaudeStatus() } // Gone, the same again, or "enter key" when there is none.
        }
    }

    private func openAISetup(target: SettingsAITarget = .overview) {
        settingsWindow.openAI(target)
    }

    /// Blocks AI prompts when AI is not activated yet without losing typed text, voice transcripts, or newer drafts.
    private func handleAISetupRequired(for instruction: String) {
        cancelVoiceForBlockedAI()
        panel.clearVoiceTranscribing()
        panel.preserveDraftIfEmpty(instruction)
        setSetupHint(
            L10n.tr("app.hint.choose_ai"),
            actionTitle: L10n.tr("bar.hint.choose_ai"),
            action: { [weak self] in self?.openAISetup() }
        )
        openAISetup()
    }

    private func cancelVoiceForBlockedAI() {
        pttOpenedPanel = false
        activeTranscribingHideIfEmpty = false
        if isVoiceCaptureActive {
            cancelVoice()
        } else {
            speech.cancelPendingDeliveries()
            panel.setListening(false)
            panel.setLiveTranscript(nil)
            panel.clearVoiceTranscribing()
        }
    }

    /// While a setup hint is shown, re-checks it (at most every few seconds) when the panel opens or a task
    /// ends, so a hint like "Ollama isn't reachable" goes away once the server runs, without waiting for a
    /// settings change.
    private func refreshSetupHintIfStale() {
        guard showsSetupHint else { return }
        let now = ContinuousClock.now
        if let last = lastHintRefresh, last.duration(to: now) < .seconds(5) { return }
        lastHintRefresh = now
        Task { await refreshClaudeStatus() }
    }

    // MARK: API models

    /// Configuration for the selected API model (any provider preset, with the user's base URL and
    /// screenshot choice), or nil when a Claude Code model is selected. The key comes from the Keychain
    /// (cached in memory).
    private func apiModelConfig() -> HTTPModelConfig? {
        settings.selectedAPIConfig(keys: apiKeys)
    }

    /// The HTTP backend's configuration. A new conversation (the router starting or restarting the backend)
    /// takes the selected model. Turns of a running task keep the provider, server and model the conversation
    /// started with, even if others were picked meanwhile (`APIConnectionPin`): AgentController switches only
    /// between tasks, and the history (screenshots included) belongs to the old connection. Throws when the
    /// key doesn't belong to the address.
    private func httpSessionConfig() throws -> HTTPModelConfig? {
        try launchedAPI.config(settings: settings, keys: apiKeys, isLaunching: session.isLaunchingAPI,
                               isBusy: agent.phase.isBusy)
    }

    /// A local server (Ollama, LM Studio) that isn't running gets a hint now rather than an error on the
    /// first task. Only asks this Mac (or the user's own server); the hint is dropped if the model changed.
    private func checkLocalServer(_ preset: ModelPreset) async {
        guard let config = apiModelConfig() else { return }
        let model = settings.model
        do {
            _ = try await HTTPModelSession.listModels(config)
        } catch {
            guard settings.model == model else { return }
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            setSetupHint(L10n.format("app.hint.local_unreachable", preset.localizedTitle, message))
        }
    }

    // MARK: Claude binary

    /// The session's launch configuration. Never blocks: it uses the path override, cache, or a
    /// well-known install (`stat` only). Otherwise it starts a background lookup and returns nil;
    /// the lookup pre-warms the agent once it finds Claude Code.
    private func claudeLaunchConfig() -> ClaudeLaunchConfig? {
        var agentSettings = settings.agentSettings
        guard let path = claudeStartup.knownPath(override: agentSettings.claudePath) else {
            claudeStartup.locateInBackground(override: agentSettings.claudePath)
            return nil
        }
        // An executable override makes ClaudeCLI skip auto-detection.
        agentSettings.claudePath = path
        return ClaudeCLI.makeLaunchConfig(settings: agentSettings)
    }

    private func wireLocalCommands() {
        panel.model.onOpenNotes = { [weak self] in
            guard let self else { return }
            _ = self.localCommands.handle("Pokaż notatki", agentBusy: self.agent.phase.isBusy)
        }
        studio.onClearDrawings = { [weak self] in self?.overlay.clearAnnotations() }
        studio.isActivePublisher.sink { [weak self] active in
            self?.panel.setPresentationMode(active)
            if active {
                self?.speaker.stop()
                self?.cue.stop()
            }
        }.store(in: &cancellables)
        let control = ScreenStudioControl()
        control.onRecordingStatus = { [weak self] in self?.studio.isRecording = $0 }
        localCommands = LocalCommandRouter(settings: settings,
            confirm: { [weak self] question in
                guard let self else { return false }
                return await self.panel.agentConfirm(question)
            },
            hideBar: { [weak self] in self?.panel.hide() },
            openSettings: { [weak self] in
                // A typed command returns focus to the previous app at the end of the current event.
                DispatchQueue.main.async { self?.settingsWindow.show() }
            },
            clearDrawings: { [weak self] in self?.overlay.clearAnnotations() },
            newConversation: { [weak self] in self?.newConversation() },
            setRecording: { [weak self] in self?.studio.isRecording = $0 },
            setConversation: { [weak self] in self?.setConversation($0) },
            feedback: { [weak self] text, error in self?.panel.showLocalFeedback(text, error: error) },
            actions: .live(screenStudio: control, notes: notes),
            modelSwitchBlocker: { [weak self] modelID in
                guard let self else { return nil }
                if let problem = self.settings.setupProblem(forModel: modelID, keys: self.apiKeys) {
                    self.openAISetup()
                    return problem
                }
                return nil
            },
            shouldHideBarOnRecordingStart: { [weak self] in
                !(self?.studio.showCommandBarInCapture ?? false)
            })
    }

    /// Sends an instruction to the agent. If Claude Code is still being located (just after launch)
    /// and is needed to start, waits for that first so the task doesn't fail with "not found".
    private func submitToAgent(_ input: String, source: InputSource) {
        PerfTrace.shared.submitted(voice: source == .voice, characters: input.count)
        supersedeAstraClip()
        let text = settings.expandedCommand(input)
        if localCommands.handle(text, agentBusy: agent.phase.isBusy) {
            panel.clearVoiceTranscribing()
            return
        }
        if source == .voice { panel.voiceCommitted(text) }
        guard settings.usesClaudeCode, claudeStartup.isLookingUp, !session.isRunning,
              claudeStartup.knownPath(override: settings.claudePath) == nil
        else {
            agent.submit(text, source: source)
            return
        }
        Task { [weak self] in
            await self?.claudeStartup.waitForLookup()
            self?.agent.submit(text, source: source)
        }
    }

    // MARK: Agent state

    private func agentPhaseChanged(_ phase: AgentPhase) {
        // A task acts on the screen (it must not end up in a clip being recorded) and takes the bar: a clip
        // still being recorded or analyzed ends without a word, so its late description can't cover the task.
        if phase.isBusy { supersedeAstraClip() }
        perception.updateCapture(phase: phase, policy: settings.screenshotPolicy)
        activity.agentActive = phase.isBusy
        statusItem?.setBusy(phase.isBusy)
        overlay.setWorking(phase.isBusy && phase != .paused)
        switch phase {
        case .idle:
            overlay.hideAgentCursor()
            overlay.setExpiry(enabled: !settings.keepAnnotations)
            refreshSetupHintIfStale()
        case .error:
            overlay.hideAgentCursor()
            overlay.setExpiry(enabled: !settings.keepAnnotations)
            Task { await refreshClaudeStatus() }
        default:
            overlay.setExpiry(enabled: false)
        }
    }

    private func taskStarted() {
        overlay.clearAnnotations()
    }

    // MARK: Voice

    private var isVoiceCaptureActive: Bool {
        speech.isListening || manualVoiceStarting || ptt.isListeningOrStarting
    }

    private func wireSpeech() {
        speech.onPartial = { [weak self] text in
            self?.panel.setLiveTranscript(text.isEmpty ? nil : text)
        }
        speech.onUtterance = { [weak self] text in
            guard let self else { return }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            self.activeTranscribingHideIfEmpty = false
            self.panel.setLiveTranscript(nil)
            self.submitToAgent(trimmed, source: .voice)
        }
        speech.onCommitEmpty = { [weak self] in
            guard let self else { return }
            self.panel.clearVoiceTranscribing()
            let shouldHide = self.activeTranscribingHideIfEmpty
            self.activeTranscribingHideIfEmpty = false
            if shouldHide && !self.agent.phase.isBusy && !self.panelIsKey && !self.panel.hasPendingConfirmation {
                self.panel.hide()
            }
        }
        speech.onLevel = { [weak self] level in self?.panel.setVoiceLevel(level) }
        speech.onError = { [weak self] message in
            guard let self else { return }
            self.voiceGate.claim()
            self.manualVoiceStarting = false
            self.pttOpenedPanel = false
            self.activeTranscribingHideIfEmpty = false
            self.handlePTTEffects(self.ptt.cancel())
            self.panel.setListening(false)
            self.panel.setLiveTranscript(nil)
            self.panel.clearVoiceTranscribing()
            self.panel.agentError(message)
        }
    }

    /// Warm a previously installed model without starting a download at launch. Never blocks.
    private func prepareVoiceModelIfVoiceIsUsed() {
        VoiceModelStore.shared.select(settings.voiceAccuracy)
        guard settings.voiceModelLanguage != nil,
              AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else { return }
        VoiceModelStore.shared.prepare()
    }

    private func toggleVoice() {
        if isAstraClipCapturing {
            // The panel shows the clip as listening: its mic button stops the clip.
            cancelAstraClip(reset: false)
            return
        }
        if ptt.isSessionActive {
            handlePTTEffects(ptt.manualVoiceStoppedOrCommitted())
            return
        }
        if manualVoiceStarting {
            voiceGate.claim()
            manualVoiceStarting = false
            speech.stop()
            panel.setListening(false)
            panel.setLiveTranscript(nil)
            return
        }
        if speech.isListening {
            // Send what was heard but not yet committed (the user may click off right after speaking).
            let result = speech.stopAndCommit()
            if result == .empty { PerfTrace.shared.discardCapture() }
            panel.setListening(false)
            panel.setLiveTranscript(nil)
            if case .transcribing(let preview) = result, !agent.phase.isBusy {
                panel.beginVoiceTranscribing(preview: preview)
            }
        } else {
            PerfTrace.shared.beginCapture(.conversation)
            // Dictation takes the bar: a clip still being analyzed ends quietly.
            supersedeAstraClip()
            speaker.stop()
            let token = voiceGate.claim()
            manualVoiceStarting = true
            activeTranscribingHideIfEmpty = false
            panel.clearVoiceTranscribing()
            panel.setListening(true)
            Task { [weak self] in
                guard let self else { return }
                do {
                    // A start superseded meanwhile (by push-to-talk, a second click, Esc) must not stop
                    // the recognizer: it may already belong to the newer session.
                    let speech = self.speech!
                    guard try await self.voiceGate.run(token, start: { try await speech.start(mode: .continuous) },
                                                       isListening: { speech.isListening },
                                                       stop: { speech.stop() }) else { return }
                    // Still ours, but a push-to-talk press is under way: it takes the microphone.
                    guard !self.ptt.isSessionActive else {
                        speech.stop()
                        return
                    }
                    self.manualVoiceStarting = false
                    self.panel.setListening(true)
                    if self.settings.isAIActivated {
                        self.agent.prewarm()
                        self.session.warmUp() // The session may already be running: still open the API connection.
                    }
                } catch {
                    guard self.voiceGate.owns(token) else { return }
                    PerfTrace.shared.discardCapture()
                    self.manualVoiceStarting = false
                    self.panel.setListening(false)
                    self.panel.agentError(error.localizedDescription)
                }
            }
        }
    }

    private func cancelVoice() {
        if let astraClip, astraClip.status != .idle {
            cancelAstraClip(reset: false)
            return
        }
        if ptt.isSessionActive {
            handlePTTEffects(ptt.cancel())
            return
        }
        if manualVoiceStarting || speech.isListening {
            PerfTrace.shared.discardCapture()
            voiceGate.claim()
            manualVoiceStarting = false
            speech.cancelPendingDeliveries()
            speech.stop()
            panel.setListening(false)
            panel.setLiveTranscript(nil)
            panel.clearVoiceTranscribing()
        }
    }

    private func cancelVoiceForModelChange() {
        MicrophoneCheck.shared.cancel()
        if isVoiceCaptureActive { cancelVoice() }
        speech.cancelPendingDeliveries()
        panel.clearVoiceTranscribing()
    }

    private func resetVoiceForSleep() {
        MicrophoneCheck.shared.cancel()
        localCommands.cancel()
        cue.stop()
        handlePTTEffects(ptt.resetAll())
        cancelAstraClip(reset: true)
        voiceGate.claim()
        manualVoiceStarting = false
        speech.cancelPendingDeliveries()
        speech.stop()
        panel.setListening(false)
        panel.setLiveTranscript(nil)
        panel.clearVoiceTranscribing()
    }

    private func hotKeyPressed() {
        // A clip is taking the screen and sound: push-to-talk would record into it.
        guard !isAstraClipCapturing else { return }
        if panel.hasPendingConfirmation { panel.focusInput(); return }
        handlePTTEffects(ptt.hotkeyPressed(pttEnabled: settings.pushToTalk))
    }

    /// ⌘D from any app.
    private func conversationShortcutPressed() {
        // A clip is taking the screen and sound, or a hold of the main shortcut has the microphone.
        guard !isAstraClipCapturing, !ptt.isSessionActive else { return }
        panel.toggleConversation()
    }

    /// „Włącz rozmowę” and „zakończ rozmowę”. On the next turn: the words arrive while the utterance they
    /// came in is still being finished (a released hold sets the bar to not listening after it).
    private func setConversation(_ on: Bool) {
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.isAstraClipCapturing, !self.ptt.isSessionActive,
                  (self.manualVoiceStarting || self.speech.isListening) != on else { return }
            if on {
                self.panel.show()
                self.toggleVoice()
            } else {
                self.cancelVoice() // The command was the last thing to say.
            }
        }
    }

    private func hotKeyReleased() {
        handlePTTEffects(ptt.hotkeyReleased())
    }

    private func handlePTTEffects(_ effects: [PushToTalkEffect]) {
        for effect in effects {
            switch effect {
            case .scheduleHoldTimer(let sessionID):
                PerfTrace.shared.beginCapture(.ptt)
                PerfTrace.mark(.hotkeyDown)
                // A ⌘D start under way has the microphone; a reply being read aloud would be recorded.
                speech.preRoll(for: effect, allowed: !manualVoiceStarting && !speaker.isSpeaking)
                pttHoldTimer?.cancel()
                pttHoldTimer = Task { @MainActor [weak self] in
                    do { try await Task.sleep(for: PushToTalkTuning.holdThreshold) } catch { return }
                    guard let self else { return }
                    self.pttHoldTimer = nil
                    self.handlePTTEffects(self.ptt.holdThresholdElapsed(sessionID: sessionID))
                }
            case .cancelHoldTimer:
                PerfTrace.shared.discardCapture() // A tap.
                speech.preRoll(for: effect, allowed: false)
                pttHoldTimer?.cancel()
                pttHoldTimer = nil
            case .togglePanel:
                togglePanel()
            case .beginListening(let sessionID):
                PerfTrace.mark(.holdElapsed)
                beginPTTListening(sessionID: sessionID)
            case .cancelListening:
                PerfTrace.shared.discardCapture()
                cancelPTTListening()
            case .commitListening:
                PerfTrace.mark(.hotkeyUp)
                commitPTTListening()
            }
        }
    }

    private func beginPTTListening(sessionID: UInt64) {
        // PTT takes priority over any active or starting continuous listening session.
        let token = voiceGate.claim()
        manualVoiceStarting = false
        if speech.isListening {
            speech.stop()
        }
        pttSessionStartTask?.cancel()
        pttSessionStartTask = nil
        activeTranscribingHideIfEmpty = false

        speaker.stop()
        // A clip being analyzed ends quietly (push-to-talk takes the bar); if it opened the bar, push-to-talk
        // now owns that and hides it again when nothing is said.
        pttOpenedPanel = !panel.isVisible || astraClipOpenedPanel
        supersedeAstraClip()
        panel.clearVoiceTranscribing()
        panel.setLiveTranscript(nil)
        panel.setListening(true, pushToTalk: true)
        panel.show()
        if settings.isAIActivated {
            agent.prewarm()
            session.warmUp()
        }

        pttSessionStartTask = Task { [weak self] in
            guard let self else { return }
            do {
                // A start cancelled and superseded by the next hold must not stop the newer session's listening.
                let speech = self.speech!
                guard try await self.voiceGate.run(token, start: { try await speech.start(mode: .pushToTalk) },
                                                   isListening: { speech.isListening },
                                                   stop: { speech.stop() }) else { return }
                self.handlePTTEffects(self.ptt.listeningStarted(sessionID: sessionID))
                if self.ptt.state == .recording(sessionID: sessionID), self.studio.shouldPlayCues {
                    self.cue.play(.start)
                }
            } catch {
                guard !Task.isCancelled, self.voiceGate.owns(token) else { return }
                PerfTrace.shared.discardCapture()
                _ = self.ptt.listeningFailed(sessionID: sessionID)
                self.pttOpenedPanel = false
                self.panel.setListening(false)
                self.panel.setLiveTranscript(nil)
                self.panel.agentError(error.localizedDescription)
            }
        }
    }

    private func cancelPTTListening() {
        cue.stop()
        pttSessionStartTask?.cancel()
        pttSessionStartTask = nil
        voiceGate.claim()
        speech.cancelPendingDeliveries()
        speech.stop()
        let shouldHide = pttOpenedPanel
        pttOpenedPanel = false
        activeTranscribingHideIfEmpty = false
        panel.setListening(false)
        panel.setLiveTranscript(nil)
        panel.clearVoiceTranscribing()
        if shouldHide && !agent.phase.isBusy && !panelIsKey && !panel.hasPendingConfirmation {
            panel.hide()
        }
    }

    private func commitPTTListening() {
        pttSessionStartTask?.cancel()
        pttSessionStartTask = nil
        voiceGate.claim()
        let shouldHideIfEmpty = pttOpenedPanel
        pttOpenedPanel = false

        let result = speech.stopAndCommit()
        if studio.shouldPlayCues { cue.play(.end) }
        panel.setListening(false)
        panel.setLiveTranscript(nil)

        switch result {
        case .empty:
            PerfTrace.shared.discardCapture()
            activeTranscribingHideIfEmpty = false
            panel.clearVoiceTranscribing()
            if shouldHideIfEmpty && !agent.phase.isBusy && !panelIsKey && !panel.hasPendingConfirmation {
                panel.hide()
            }
        case .committedSynchronously:
            activeTranscribingHideIfEmpty = false
        case .transcribing(let preview):
            activeTranscribingHideIfEmpty = shouldHideIfEmpty
            if !agent.phase.isBusy {
                panel.beginVoiceTranscribing(preview: preview)
            }
        }
    }

    // MARK: Astra clips

    private var isAstraClipCapturing: Bool {
        astraClip.map { AstraClipPolicy.isCapturing($0.status) } ?? false
    }

    /// Clips are recorded only while the shortcut is held (at most 10 s, enforced by the controller and by
    /// AstraCapture), sent on release, and the description goes to the panel and Speak replies: never to the
    /// agent, so nothing in it is ever run.
    private func setUpAstraClip() {
        astraClip = AstraClipController(
            isEnabled: settings.astraClipBlocker == nil,
            prompt: AstraClipPolicy.prompt,
            startCapture: { [weak self] in
                guard let self else { throw CancellationError() }
                let capture = AstraCapture()
                self.astraCapture = capture
                try await capture.start()
            },
            finishCapture: { [weak self] in
                guard let capture = self?.astraCapture else { throw AstraCaptureError.notStarted }
                let clip = try await capture.finish()
                if self?.astraCapture === capture { self?.astraCapture = nil }
                return clip
            },
            cancelCapture: { [weak self] in
                self?.astraCapture?.cancel()
                self?.astraCapture = nil
            },
            // Checked again at the moment of sending: consent, model, Screenshots or Codex's Image input may
            // have changed while the key was held, and the change is only seen on the next main-queue turn.
            analyze: AstraClipPolicy.guardedAnalyze(
                settings: settings,
                analyze: { [settings] prompt, frames, audioWAV in
                    // The level picked for Astra in the bar, read when the clip is sent.
                    let effort = settings.reasoningEffort(for: AppSettings.astraClipModelID)
                    return try await CodexMedia.analyze(prompt: prompt, frames: frames, audioWAV: audioWAV, effort: effort)
                }),
            onStatus: { [weak self] status in self?.astraClipStatusChanged(status) },
            onResult: { [weak self] text in self?.astraClipDescribed(text) },
            onError: { [weak self] error in self?.astraClipFailed(error) })
    }

    private func astraClipShortcutPressed() {
        guard let astraClip else { return }
        let refusal = AstraClipPolicy.refusal(settingsBlocker: settings.astraClipBlocker,
                                              agentBusy: agent.phase.isBusy,
                                              voiceActive: isVoiceCaptureActive || ptt.isSessionActive)
        if let refusal {
            panel.show()
            panel.agentError(refusal)
            return
        }
        speaker.stop() // The reply being read would end up in the clip's sound.
        astraClip.isEnabled = true
        astraClip.shortcutPressed()
    }

    private func astraClipShortcutReleased() {
        astraClip?.shortcutReleased()
    }

    /// The clip row follows the clip from the press to the description (however long the analysis takes);
    /// it never touches the microphone's listening or transcribing state, which may belong to dictation.
    private func astraClipStatusChanged(_ status: AstraClipController.Status) {
        if status == .recording { astraClipRecordingStartedAt = Date() }
        if status == .idle { astraClipRecordingStartedAt = nil }
        let shortcut = settings.astraClipHotKey?.displayName ?? L10n.tr("astra.shortcut_fallback")
        panel.setClipStatus(AstraClipPolicy.panelStatus(status, shortcut: shortcut,
                                                        recordingStartedAt: astraClipRecordingStartedAt))
        switch status {
        case .starting, .recording:
            if !panel.isVisible {
                astraClipOpenedPanel = true
                panel.show()
            }
        case .analyzing:
            break
        case .idle:
            // A description or an error follows at once and keeps the panel; a quick tap or a cancel
            // hides it again if the clip opened it.
            DispatchQueue.main.async { [weak self] in self?.hidePanelOpenedForClip() }
        }
    }

    private func hidePanelOpenedForClip() {
        guard astraClipOpenedPanel, astraClip?.status == .idle else { return }
        astraClipOpenedPanel = false
        if !agent.phase.isBusy && !isVoiceCaptureActive && !ptt.isSessionActive && !panelIsKey
            && !panel.hasPendingConfirmation {
            panel.hide()
        }
    }

    /// A task or dictation owns the bar now (they end the clip first; this is the backstop).
    private var astraClipWasSuperseded: Bool {
        agent.phase.isBusy || isVoiceCaptureActive || ptt.isSessionActive
    }

    /// The description, shown like a finished reply (with time to read it) and read aloud: text only,
    /// never put in the field or sent to the agent.
    private func astraClipDescribed(_ description: String) {
        let openedPanel = astraClipOpenedPanel
        astraClipOpenedPanel = false
        guard !astraClipWasSuperseded else {
            log.info("Astra clip description dropped: a task or dictation started meanwhile")
            return
        }
        let text = AstraClipPolicy.plainText(description)
        guard !text.isEmpty else {
            panel.show()
            panel.agentError(L10n.tr("astra.error.empty_description"))
            return
        }
        panel.showClipResult(AstraClipPolicy.displayText(text), autoShown: openedPanel)
        if !studio.isActive { speaker.speak(text) }
    }

    private func astraClipFailed(_ error: Error) {
        astraClipOpenedPanel = false
        guard !astraClipWasSuperseded else { return }
        panel.show()
        panel.agentError(AstraClipPolicy.errorText(error))
    }

    /// Another task or dictation takes the bar: the clip ends (nothing more is sent, a late description is
    /// dropped) without hiding the bar or clearing anything on it, which now belongs to them.
    private func supersedeAstraClip() {
        guard let astraClip, astraClip.status != .idle else { return }
        astraClipOpenedPanel = false
        astraClip.cancel()
        astraCapture?.cancel()
        astraCapture = nil
    }

    /// Esc, the mic button, a model or consent change, sleep, quit, a replaced shortcut: nothing is sent and a
    /// late description is dropped. `reset` also forgets a held key (its release may never come).
    private func cancelAstraClip(reset: Bool) {
        guard let astraClip else { return }
        let wasActive = astraClip.status != .idle
        if reset { astraClip.reset() } else { astraClip.cancel() }
        astraCapture?.cancel()
        astraCapture = nil
        guard wasActive else { return }
        let shouldHide = astraClipOpenedPanel
        astraClipOpenedPanel = false
        if shouldHide && !agent.phase.isBusy && !panelIsKey && !panel.hasPendingConfirmation {
            panel.hide()
        }
    }

    // MARK: User activity

    private func wireActivityMonitor() {
        activity = UserActivityMonitor()
        activity.onUserTakeover = { [weak self] in
            guard let self, self.settings.pauseOnUserInput else { return }
            self.agent.userTookOver()
        }
        activity.onUserIdle = { [weak self] in
            guard let self, self.agent.phase == .paused else { return }
            self.agent.userResumed()
        }
        activity.onEscape = { [weak self] in
            guard let self else { return }
            if self.localCommands.isBusy && self.panel.hasPendingConfirmation {
                self.localCommands.cancel()
                return
            }
            if let clip = self.astraClip, clip.status != .idle {
                self.cancelAstraClip(reset: false)
                return
            }
            // The focused bar handles its own Esc, including dismissing a confirmation.
            guard self.ptt.isSessionActive || (!self.panelIsKey && !self.panel.hasPendingConfirmation &&
                  (self.manualVoiceStarting || self.speech.isListening)) else { return }
            self.cancelVoice()
        }
        activity.onDoubleEscape = { [weak self] in
            guard let self, self.agent.phase.isBusy else { return }
            self.stopTask()
        }
        activity.start()
    }

    // MARK: Hotkey & settings

    private func setUpShortcuts() {
        shortcuts = ShortcutCenter(settings: settings, registrar: CarbonHotKeyRegistrar())
        shortcuts.setHandlers(for: .glide,
                              press: { [weak self] in self?.hotKeyPressed() },
                              release: { [weak self] in self?.hotKeyReleased() })
        shortcuts.setHandlers(for: .conversation,
                              press: { [weak self] in self?.conversationShortcutPressed() },
                              release: {})
        shortcuts.setHandlers(for: .astraClip,
                              press: { [weak self] in self?.astraClipShortcutPressed() },
                              release: { [weak self] in self?.astraClipShortcutReleased() })
        // The clip shortcut is taken from other apps only while it can work: the user agreed and picked Astra.
        shortcuts.astraClipWanted = { [weak self] in self?.settings.holdsAstraClipShortcut ?? false }
        shortcuts.onRegistrationChanged = { [weak self] role in self?.shortcutRegistrationChanged(role) }
        reportShortcutFailures(shortcuts.refresh())
    }

    /// A press in progress on a released or replaced shortcut can't be released any more: end it.
    private func shortcutRegistrationChanged(_ role: ShortcutRole) {
        switch role {
        case .glide:
            handlePTTEffects(ptt.resetAll())
            statusItem?.updateHotKeyName(settings.hotKey.displayName)
        case .conversation:
            break // A press acts at once: nothing is held.
        case .astraClip:
            cancelAstraClip(reset: true)
        }
    }

    private func reportShortcutFailures(_ failed: [ShortcutRole]) {
        for role in failed {
            let message = shortcuts.problems[role] ?? L10n.format("app.shortcut.register_failed", role.displayName)
            log.error("Could not register the \(role.rawValue, privacy: .public) shortcut: \(message, privacy: .public)")
            panel.agentError(message)
        }
    }

    private func observeSettings() {
        settings.$keepAnnotations.dropFirst().removeDuplicates().sink { [weak self] keep in
            guard let self else { return }
            self.overlay.setExpiry(enabled: !keep && !self.agent.phase.isBusy)
        }.store(in: &cancellables)
        settings.$dismissOnMouseMove.removeDuplicates().sink { [weak self] enabled in
            self?.overlay.dismissOnMouseMove = enabled
        }.store(in: &cancellables)
        settings.$screenshotPolicy.removeDuplicates().sink { [weak self] policy in
            guard let self else { return }
            self.perception.updateCapture(phase: self.agent.phase, policy: policy)
        }.store(in: &cancellables)

        // Anything that changes how the Claude process is launched restarts it (between tasks).
        // API models read their configuration (base URL, screenshots) at the start of every turn; a provider
        // or model switch restarts the session so the next task uses the new backend.
        Publishers.MergeMany(
            settings.$model.map { _ in () }.eraseToAnyPublisher(),
            settings.$aiActivationState.map { _ in () }.eraseToAnyPublisher(),
            settings.$effort.map { _ in () }.eraseToAnyPublisher(),
            settings.$customInstructions.map { _ in () }.eraseToAnyPublisher(),
            settings.$claudePath.map { _ in () }.eraseToAnyPublisher(),
            settings.$providerBaseURLs.map { _ in () }.eraseToAnyPublisher(),
            settings.$providerImageModes.map { _ in () }.eraseToAnyPublisher()
        )
        .dropFirst(7)
        .debounce(for: .milliseconds(600), scheduler: RunLoop.main)
        .sink { [weak self] in
            guard let self else { return }
            self.panel.setModel(self.settings.barModelID)
            self.agent.settingsChanged()
            if !self.settings.isAIActivated && !self.agent.phase.isBusy {
                self.session.shutdown()
            }
            Task { await self.refreshClaudeStatus() }
        }
        .store(in: &cancellables)

        settings.$aiActivationState
            .dropFirst()
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] state in
                guard let self else { return }
                self.panel.setModel(self.settings.barModelID)
                if state != .activated && !self.agent.phase.isBusy {
                    self.session.shutdown()
                }
                Task { await self.refreshClaudeStatus() }
            }
            .store(in: &cancellables)

        // A saved or removed API key changes the setup hint (each request reads the key itself).
        apiKeys.$revision
            .dropFirst()
            .sink { [weak self] _ in
                guard let self else { return }
                DispatchQueue.main.async { Task { await self.refreshClaudeStatus() } }
            }
            .store(in: &cancellables)

        // Shortcuts normally change through ShortcutCenter (Settings), which registers them itself; this
        // catches every other change, and holds or releases the clip shortcut as consent, model, Screenshots
        // and Codex's Image input change (a clip being recorded or analyzed is cancelled at once).
        settings.shortcutAndClipSettingsChanges
            .sink { [weak self] in
                guard let self else { return }
                let clipsAllowed = self.settings.astraClipBlocker == nil
                if !clipsAllowed { self.cancelAstraClip(reset: true) }
                self.astraClip?.isEnabled = clipsAllowed
                self.reportShortcutFailures(self.shortcuts.refresh())
                self.statusItem?.updateHotKeyName(self.settings.hotKey.displayName)
            }
        .store(in: &cancellables)

        settings.$voiceAccuracy.combineLatest(settings.$voiceLocale, settings.$localPushToTalk)
            .dropFirst()
            .sink { [weak self] kind, _, _ in
                guard let self else { return }
                self.cancelVoiceForModelChange()
                VoiceModelStore.shared.select(kind)
                DispatchQueue.main.async {
                    guard self.settings.voiceModelLanguage != nil else { return }
                    VoiceModelStore.shared.prepare()
                }
            }
            .store(in: &cancellables)

        settings.$pushToTalk
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] enabled in
                DispatchQueue.main.async {
                    guard let self, !enabled, self.ptt.isSessionActive else { return }
                    self.handlePTTEffects(self.ptt.cancel())
                }
            }
            .store(in: &cancellables)

        settings.$interfaceLanguage
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] _ in
                guard let self else { return }
                Task { await self.refreshClaudeStatus() }
            }
            .store(in: &cancellables)
    }

    // MARK: Debug

    /// `Glide --panel-snapshot <prefix>`: renders the command bar in every state, in light and dark
    /// appearance, to <prefix>-<state>-<light|dark>.png, then Settings and onboarding with API providers
    /// selected, to <prefix>-<state>.png, and quits. Settings and onboarding use a throwaway defaults domain
    /// (the user's settings are never changed) and no Keychain access. Nothing here reads the screen or
    /// calls the agent or speech: the panel is driven through its AgentUI methods, and the confirmation
    /// is always declined.
    private func runSnapshots(base: String) async {
        func pause(_ seconds: Double) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }
        func save(_ name: String, _ render: (URL) -> String) {
            print(name + ": " + render(URL(fileURLWithPath: base + "-" + name + ".png")))
        }
        setvbuf(stdout, nil, _IOLBF, 0)
        let settle = 0.7
        for (appearanceName, appearance) in [("light", NSAppearance.Name.aqua), ("dark", NSAppearance.Name.darkAqua)] {
            NSApp.appearance = NSAppearance(named: appearance)
            func shot(_ state: String) { save("\(state)-\(appearanceName)") { panel.debugSnapshot(to: $0) } }

            panel.debugReset()
            panel.setModel(settings.model)
            panel.show()
            panel.resignKeyFocus()
            await pause(settle)
            shot("resting")

            panel.focusInput()
            await pause(settle)
            shot("typing-empty")

            panel.debugSetInput("open my calendar and find a free hour")
            await pause(settle)
            shot("typing-draft")
            // A draft keeps the typing layout after focus leaves.
            panel.resignKeyFocus()
            await pause(settle)
            shot("typing-draft-unfocused")
            panel.focusInput()

            panel.debugSetInput("")
            panel.setSetupHint("Claude Code isn't signed in. Run `claude` in Terminal once and sign in there.")
            await pause(settle)
            shot("typing-hint")
            panel.setSetupHint(nil)

            panel.setListening(true)
            for index in 0..<20 { panel.setVoiceLevel(Float(0.2 + 0.6 * Double(index) / 19)) }
            panel.setLiveTranscript("open my calendar and")
            await pause(settle)
            shot("listening")
            panel.setListening(false)
            panel.setLiveTranscript(nil)

            panel.resignKeyFocus()
            panel.voiceCommitted("open my calendar and add lunch with Sam on Friday")
            await pause(settle)
            shot("transcribing")

            panel.agentTaskStarted("open Messages and tell Alex I'll be there at 6")
            panel.agentPhaseChanged(.acting)
            panel.agentActivity("Click #12 “Send”")
            await pause(settle)
            shot("working")

            panel.agentActivity(nil)
            panel.agentPhaseChanged(.thinking)
            await pause(settle)
            shot("working-thinking")

            panel.agentPhaseChanged(.acting)
            panel.agentActivity("Type #8 “See you at 6”")
            panel.focusInput()
            await pause(settle)
            shot("steering")
            panel.resignKeyFocus()

            panel.agentSaid("I found your conversation with Alex in Messages and I'm typing your reply now. I'll ask before sending it.")
            await pause(settle)
            shot("working-reply")

            panel.agentPhaseChanged(.paused)
            await pause(settle)
            shot("paused")

            panel.agentPhaseChanged(.confirming)
            let confirmation = Task { await self.panel.agentConfirm("Send “See you at 6” to Alex in Messages?") }
            await pause(settle)
            shot("confirm")
            panel.focusInput()
            await pause(settle)
            shot("confirm-key")
            panel.debugDeclineConfirmation()
            print("confirm answered: \(await confirmation.value)")
            panel.resignKeyFocus()

            // The state from a failed OpenCode task: the instruction, then an error that must be readable.
            panel.agentTaskStarted("open Safari and search for the weather")
            panel.setModel("opencode/deepseek-v4.1-flash-free")
            panel.agentError("OpenCode's free usage limit is reached for now. Try again later, pick another provider in Hyperglide Settings, or subscribe to OpenCode Go.")
            panel.agentPhaseChanged(.error("limit"))
            await pause(settle)
            shot("error")
            // Focused: the field takes the top row and the red glyph stays in the glyph column.
            panel.focusInput()
            await pause(settle)
            shot("error-key")
            panel.resignKeyFocus()

            panel.debugReset()
            panel.agentError("The shortcut ⌃⌥Space is used by another app. Pick another one in Settings.")
            await pause(settle)
            shot("error-idle")

            panel.debugReset()
            panel.agentTaskStarted("what's the weather in Lisbon this weekend?")
            panel.agentPhaseChanged(.thinking)
            panel.agentSaid("Sunny on Saturday, around 24°C. Sunday turns cloudy in the afternoon, with a chance of light rain in the evening.")
            panel.agentMetrics(TurnMetrics(firstTokenMs: 640, firstActionMs: 1240, turnMs: 3100))
            panel.agentPhaseChanged(.idle)
            await pause(settle)
            shot("finished")

            panel.agentTaskStarted("clean up my desktop")
            panel.agentPhaseChanged(.acting)
            panel.noteStopRequested()
            panel.agentPhaseChanged(.idle)
            await pause(settle)
            shot("stopped")

            // A long conversation: grows to its limit, then scrolls with the newest message visible.
            panel.agentTaskStarted("find the cheapest flight to Lisbon next Friday and show me the options")
            panel.agentPhaseChanged(.thinking)
            panel.agentSaid("Opening Google Flights and searching for flights to Lisbon on Friday.")
            panel.agentSaid("The cheapest is TAP at €142, leaving 07:05 with one stop in Porto.")
            panel.voiceCommitted("only direct flights please")
            panel.agentSaid("Filtering to nonstop flights now.")
            panel.agentSaid("Nonstop options: easyJet €168 at 09:40, TAP €189 at 13:15 and Ryanair €174 at 18:50.")
            panel.agentSaid("The easyJet flight is the cheapest nonstop. Its fare includes one small bag only.")
            panel.agentSaid("I left the results open in Safari, sorted by price.")
            panel.agentPhaseChanged(.idle)
            panel.focusInput()
            await pause(settle)
            shot("conversation")

            panel.debugReset()
            panel.resignKeyFocus()
            panel.agentTaskStarted("open Messages and tell Alex I'll be there at 6")
            panel.agentPhaseChanged(.acting)
            panel.agentActivity("Click #12 “Send”")
            await pause(0.3)
            panel.debugSetHovered(true)
            await pause(settle)
            shot("hover")
            panel.debugSetHovered(false)

            panel.debugReset()
            panel.resignKeyFocus()
            await pause(settle)
            panel.debugSetAnchor(.leading)
            await pause(settle)
            shot("anchored-leading")
            panel.debugSetAnchor(.trailing)
            await pause(settle)
            shot("anchored-trailing")
            panel.debugReset()
            panel.hide()
            await pause(0.3)

            // A note and a circle as the overlay draws them, rendered offscreen (nothing goes on screen).
            let note = ResolvedAnnotation(kind: .note, rect: CGRect(x: 420, y: 300, width: 120, height: 36), points: [],
                                          label: "This is the Send button. Click it when you're ready, or ask me to send it for you.",
                                          color: nil)
            let circle = ResolvedAnnotation(kind: .circle, rect: CGRect(x: 420, y: 300, width: 120, height: 36), points: [],
                                            label: nil, color: nil)
            save("overlay-note-\(appearanceName)") { url in
                OverlayDrawing.debugRender([note, circle], over: appearanceName == "dark" ? .darkGray : .lightGray, to: url)
            }
        }
        NSApp.appearance = nil

        let suite = "app.hyperglide.snapshot"
        guard let defaults = UserDefaults(suiteName: suite) else { exit(1) }
        defaults.removePersistentDomain(forName: suite)
        let scratch = AppSettings(defaults: defaults)
        let status: () async -> ClaudeStatus = { [settings] in await ClaudeCLI.status(override: settings.claudePath) }
        let cases: [(name: String, model: String, onboarding: Bool)] = [
            ("settings", "openrouter/deepseek/deepseek-v4.1-flash", false),
            ("settings-custom", "custom-openai/", false),
            ("settings-local", "lmstudio/", false),
            ("settings-claude", "haiku", false),
            ("settings-opencode", "opencode/deepseek-v4.1-flash-free", false),
            ("onboarding", "kimi/kimi-k2.7-code-highspeed", true),
        ]
        for item in cases {
            scratch.model = item.model
            // The command bar's menu for this state (providers with a key in the environment are listed).
            let menu = scratch.modelMenuSections(keys: apiKeys)
                .map { "\($0.title) [\($0.choices.map(\.menuTitle).joined(separator: ", "))]" }
            print("\(item.name) menu: " + menu.joined(separator: " | ") + "; pill: \(ModelChoice.named(scratch.model).name)")
            if item.onboarding {
                let window = OnboardingWindowController(settings: scratch, claudeStatus: status,
                                                        permissions: permissions, hotKeyName: scratch.hotKey.displayName)
                window.show()
                await pause(1.2)
                save(item.name) { window.debugSnapshot(to: $0) }
            } else {
                let window = SettingsWindowController(settings: scratch, claudeStatus: status, permissions: permissions,
                                                      autosavesFrame: false)
                window.show()
                await pause(1.2)
                save(item.name) { window.debugSnapshot(to: $0) }
                window.close()
            }
        }
        defaults.removePersistentDomain(forName: suite)
        exit(0)
    }

    /// `Glide --dump-screen`: print what the model would see for the frontmost app, then quit.
    private func dumpScreenAndExit() {
        Task {
            try? await Task.sleep(nanoseconds: 300_000_000)
            let text = await perception.debugDump()
            FileHandle.standardOutput.write(Data((text + "\n").utf8))
            exit(0)
        }
    }
}

// MARK: - PanelDelegate

extension AppDelegate: PanelDelegate {
    func panelSubmitted(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        submitToAgent(trimmed, source: .typed)
    }

    func panelRequestedStop() {
        stopTask()
    }

    func panelToggledVoice() {
        toggleVoice()
    }

    func panelCancelledVoice() {
        cancelVoice()
    }

    func panelRequestedNewConversation() {
        newConversation()
    }

    func panelRequestedSettings() {
        if !settings.isAIActivated {
            settingsWindow.selectSection(.ai)
        }
        settingsWindow.show()
    }

    func panelRequestedAISetup() {
        openAISetup(target: .catalog)
    }

    func panelRequestedAISetup(target: SettingsAITarget) {
        openAISetup(target: target)
    }

    func panelSelectedModel(_ modelID: String) {
        guard !agent.phase.isBusy else {
            panel.showLocalFeedback(L10n.tr("local_cmd.busy_task"), error: true)
            panel.setModel(settings.barModelID)
            return
        }
        guard modelID != AppSettings.unselectedModelID else {
            openAISetup()
            return
        }
        if let problem = settings.setupProblem(forModel: modelID, keys: apiKeys) {
            panel.setModel(settings.barModelID)
            setSetupHint(
                problem,
                actionTitle: L10n.tr("bar.hint.choose_ai"),
                action: { [weak self] in self?.openAISetup() }
            )
            openAISetup()
            return
        }
        settings.activateAI(model: modelID)
        panel.setModel(settings.barModelID)
    }
}

// MARK: - AgentUI fan-out

/// Forwards the agent's UI calls to the panel, speaks replies when enabled, and lets the
/// app react to new tasks.
@MainActor
final class AgentUIFanout: AgentUI {
    private let panel: CommandPanelController
    private let speaker: ReplySpeaker
    private let isVoiceCaptureActive: @MainActor () -> Bool
    var onTaskStarted: (() -> Void)?
    var onNeedsAISetup: ((String) -> Void)?

    init(panel: CommandPanelController, speaker: ReplySpeaker, isVoiceCaptureActive: @escaping @MainActor () -> Bool) {
        self.panel = panel
        self.speaker = speaker
        self.isVoiceCaptureActive = isVoiceCaptureActive
    }

    func agentPhaseChanged(_ phase: AgentPhase) { panel.agentPhaseChanged(phase) }
    func agentActivity(_ text: String?) { panel.agentActivity(text) }

    /// Only shown: the complete reply is read aloud once, from `agentSaid`.
    func agentSaying(_ text: String?) { panel.agentSaying(text) }

    func agentSaid(_ text: String) {
        panel.agentSaid(text)
        // Don't talk over the microphone: the recognizer would transcribe our own voice.
        if !isVoiceCaptureActive() { speaker.speak(text) }
    }

    func agentError(_ text: String) { panel.agentError(text) }
    func agentConfirm(_ question: String) async -> Bool { await panel.agentConfirm(question) }
    func agentMetrics(_ metrics: TurnMetrics) { panel.agentMetrics(metrics) }

    func agentTaskStarted(_ instruction: String) {
        speaker.stop()
        onTaskStarted?()
        panel.agentTaskStarted(instruction)
    }

    func agentNeedsAISetup(for instruction: String) {
        onNeedsAISetup?(instruction)
    }

    func agentInstructionNotSent(_ instruction: String) {
        // Back into the field for the user to send again, unless something newer is there.
        if panel.model.input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { panel.model.input = instruction }
    }
}
