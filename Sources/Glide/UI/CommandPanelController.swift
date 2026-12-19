import AppKit
import Combine
import SwiftUI
import GlideCore

/// The floating command bar: a non-activating panel that takes typing without making
/// Glide the active app, so the user's frontmost app stays frontmost. Also the agent
/// loop's `AgentUI`.
@MainActor
final class CommandPanelController: PanelPresenting {
    weak var delegate: PanelDelegate?

    /// Internal so tests can check what the bar shows; only the controller changes it.
    let model: CommandPanelModel
    /// Where the bar reads and writes the reasoning level (the model goes through the delegate).
    private let settings: AppSettings
    private let studioMode: GlideStudioMode
    private let keys: APIKeyStore
    private let meter = CommandPanelVoiceMeter()
    private let pointer = CommandBarPointer()
    private let panel: CommandPanelWindow
    private let host: CommandPanelHostingView
    private var subscriptions: Set<AnyCancellable> = []
    /// `--panel-snapshot` (and tests): never read or write the saved anchor, never visible on the desktop,
    /// never takes the keyboard.
    private let isSnapshotMode: Bool

    /// Content height reported by SwiftUI; the panel's top edge stays put as it changes.
    private var contentHeight: CGFloat = CommandPanelView.restingSize.height
    private var layoutScheduled = false
    private var shrinkTask: Task<Void, Never>?
    /// The screen the bar is laid out on while visible (picked by show() and by a drag).
    private var layoutScreen: NSScreen?
    /// The panel is fading out; it is ordered out when the fade ends unless shown again.
    private var isHiding = false
    private var presentationGeneration = 0
    /// The user is dragging the bar (a synchronous drag loop): layout waits so the bar isn't yanked back.
    private var isDragging = false

    private var confirmContinuation: CheckedContinuation<Bool, Never>?
    private var confirmToken: UUID?
    private var wasKeyBeforeConfirm = false
    private var confirmShownUptime: TimeInterval = 0
    private var escapeArming = CommandBarEscapeArming()
    private var escapeDisarmTask: Task<Void, Never>?
    /// Ends the click-through that lets the agent's clicks reach the app under the panel.
    private var clickThroughTask: Task<Void, Never>?
    /// Hover is ignored until then (the agent's pointer is moving).
    private var hoverSuppressedUntil: TimeInterval = 0

    private var pendingActivity: String?
    private var activityTask: Task<Void, Never>?
    private var lastActivityUptime: TimeInterval = 0
    private var collapseTask: Task<Void, Never>?
    private var settleTask: Task<Void, Never>?
    private var newThreadNoticeTask: Task<Void, Never>?
    /// Set when a submitted prompt is blocked and preserved while opening AI setup, so `handleReturn`
    /// does not immediately yield focus back to the previous app.
    private var skipNextReturnResign = false

    /// A Return this soon after the confirm card appears was already on its way: it doesn't approve.
    private static let confirmReturnDelay: TimeInterval = 0.4
    /// How long the panel stays click-through after the agent's pointer arrives under it.
    private static let clickThroughSlack: TimeInterval = 0.6

    private var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    init(settings: AppSettings, offscreen: Bool = CommandLine.arguments.contains("--panel-snapshot"),
         voiceModel: VoiceModelStore? = nil, keys: APIKeyStore? = nil,
         studioMode: GlideStudioMode? = nil) {
        isSnapshotMode = offscreen
        self.settings = settings
        let resolvedStudio = studioMode ?? .shared
        self.studioMode = resolvedStudio
        let resolvedKeys: APIKeyStore
        if let keys {
            resolvedKeys = keys
        } else if offscreen {
            let isolated = APIKeyStore(
                allowsEnvironment: false,
                environment: { [:] },
                address: { [weak settings] in settings?.keyAddress(for: $0) }
            )
            isolated.usesKeychain = false
            resolvedKeys = isolated
        } else {
            resolvedKeys = .shared
        }
        self.keys = resolvedKeys
        model = CommandPanelModel(modelID: settings.barModelID)
        let saved = offscreen ? nil
            : UserDefaults.standard.string(forKey: CommandBarAnchor.defaultsKey).flatMap(CommandBarAnchor.init(rawValue:))
        model.anchor = saved ?? .center
        model.hotKeyName = settings.hotKey.displayName
        model.pushToTalk = settings.pushToTalk
        model.hybridBar = settings.hybridBar
        let size = CommandPanelView.restingSize
        panel = CommandPanelWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered,
            defer: true)
        host = CommandPanelHostingView(rootView: CommandPanelView(model: model, meter: meter, pointer: pointer))
        configurePanel()
        wireModel()

        settings.$model
            .combineLatest(settings.$aiActivationState)
            .sink { [weak self] id, activationState in
                guard let self else { return }
                let effective = activationState == .activated ? id : AppSettings.unselectedModelID
                self.setModel(effective)
            }
            .store(in: &subscriptions)

        settings.$hotKey
            .map(\.displayName)
            .removeDuplicates()
            .sink { [weak self] name in self?.model.hotKeyName = name }
            .store(in: &subscriptions)

        settings.$pushToTalk
            .removeDuplicates()
            .sink { [weak self] enabled in self?.model.pushToTalk = enabled }
            .store(in: &subscriptions)

        // The quiet after which words really go out: automatic silence needs a ready model for the language.
        settings.$voiceCommitMode.combineLatest(settings.$voiceCommitPause)
            .combineLatest(settings.$voiceLocale.combineLatest(settings.$voiceAccuracy),
                           (voiceModel ?? .shared).$state)
            .map { commit, voice, state -> Double in
                let locale = voice.0.isEmpty ? Locale.current.identifier : voice.0
                let covered = VoiceModelLanguages.language(forLocaleIdentifier: locale, model: voice.1) != nil
                return commit.0 == .auto && covered && state == .ready ? UtteranceEnd.silence : commit.1
            }
            .removeDuplicates()
            .sink { [weak self] pause in self?.model.voicePause = pause }
            .store(in: &subscriptions)

        settings.$hybridBar.removeDuplicates().dropFirst().sink { [weak self] enabled in
            guard let self else { return }
            self.model.historyExpanded = false
            self.model.showsEffortDial = false
            self.model.hybridBar = enabled
            self.applyCaptureVisibility(allowed: self.studioMode.showCommandBarInCapture)
            self.scheduleLayout()
        }.store(in: &subscriptions)

        resolvedStudio.$showCommandBarInCapture
            .removeDuplicates()
            .sink { [weak self] allowed in
                self?.applyCaptureVisibility(allowed: allowed)
            }
            .store(in: &subscriptions)

        // The model menu lists the providers that are usable: rebuild it when the model, a key or a
        // base URL changes. @Published fires before the value is stored, so read it on the next tick.
        model.modelSections = settings.modelMenuSections(keys: resolvedKeys)
        Publishers.MergeMany(
            settings.$model.map { _ in () }.eraseToAnyPublisher(),
            settings.$aiActivationState.map { _ in () }.eraseToAnyPublisher(),
            settings.$providerBaseURLs.map { _ in () }.eraseToAnyPublisher(),
            resolvedKeys.$revision.map { _ in () }.eraseToAnyPublisher()
        )
        .receive(on: DispatchQueue.main)
        .sink { [weak self, weak settings] in
            guard let self, let settings else { return }
            let sections = settings.modelMenuSections(keys: self.keys)
            if self.model.modelSections != sections { self.model.modelSections = sections }
        }
        .store(in: &subscriptions)

        // The level pill follows the model and the level, wherever they change (the bar, Settings).
        refreshEffort()
        settings.modelAndEffortChanges
            .sink { [weak self] in self?.refreshEffort() }
            .store(in: &subscriptions)

        // The layout pass reads the latest surface and its measured height.
        model.$surface
            .removeDuplicates()
            .sink { [weak self] _ in self?.scheduleLayout() }
            .store(in: &subscriptions)

        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            NotificationCenter.default.publisher(for: name, object: panel)
                .sink { [weak self] _ in
                    MainActor.assumeIsolated {
                        // While fading out the bar keeps its look (the keyboard already went back).
                        guard let self, !self.isHiding, self.model.panelIsKey != self.panel.isKeyWindow else { return }
                        self.model.panelIsKey = self.panel.isKeyWindow
                    }
                }
                .store(in: &subscriptions)
        }

        NotificationCenter.default.publisher(for: UIAgentPointer.willMoveNotification)
            .sink { [weak self] note in
                guard let move = UIAgentPointer.move(from: note) else { return }
                MainActor.assumeIsolated { self?.agentPointerWillMove(to: move.point, duration: move.duration) }
            }
            .store(in: &subscriptions)

        // A display was added, removed or rearranged, or the menu bar / Dock moved: put the bar back at its
        // anchor on a screen that still exists (it could otherwise stay off screen or under the menu bar).
        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .sink { [weak self] _ in
                MainActor.assumeIsolated { self?.screensChanged() }
            }
            .store(in: &subscriptions)

        UIActivation.startTracking()
    }

    var panelSharingTypeForTesting: NSWindow.SharingType { panel.sharingType }

    func setPresentationMode(_ active: Bool) {
        applyCaptureVisibility(allowed: studioMode.showCommandBarInCapture)
    }

    private func applyCaptureVisibility(allowed: Bool) {
        let target: NSWindow.SharingType = allowed ? .readOnly : .none
        if panel.sharingType != target {
            panel.sharingType = target
        }
    }

    private func configurePanel() {
        applyCaptureVisibility(allowed: studioMode.showCommandBarInCapture)
        panel.becomesKeyOnlyIfNeeded = false
        panel.hidesOnDeactivate = false
        panel.level = .statusBar
        // Drags are handled by the bar's empty areas (so a click without a drag can focus the field).
        panel.isMovableByWindowBackground = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.worksWhenModal = true
        panel.acceptsMouseMovedEvents = true

        host.sizingOptions = []
        host.autoresizingMask = [.width, .height]
        host.frame = NSRect(origin: .zero, size: CommandPanelView.restingSize)
        host.onHoverChange = { [weak self] hovered in self?.setHovered(hovered) }
        host.onPointerMove = { [weak self] location in
            guard let self, self.pointer.location != location else { return }
            self.pointer.location = location
        }
        host.hoverAllowed = { [weak self] in self?.hoverAllowed ?? false }
        panel.contentView = host

        panel.onEscape = { [weak self] in self?.handleEscape() }
        panel.onReturn = { [weak self] in self?.handleReturn() }
        panel.onToggleVoice = { [weak self] in self?.toggleVoiceFromKeyboard() }
        panel.onNewConversation = { [weak self] in self?.requestNewConversation() }
        panel.onSettings = { [weak self] in self?.model.onSettings() }
    }

    private func wireModel() {
        model.onReturn = { [weak self] in self?.handleReturn() }
        model.onEscape = { [weak self] in self?.handleEscape() }
        model.onStop = { [weak self] in
            guard let self else { return }
            // Stopping answers a pending confirmation with no (the task ends either way).
            self.resolveConfirmation(false, restoreFocus: false)
            self.delegate?.panelRequestedStop()
        }
        model.onToggleVoice = { [weak self] in self?.delegate?.panelToggledVoice() }
        // Cancelling a clip goes the way Esc does: the app ends whatever voice or clip is under way.
        model.onCancelClip = { [weak self] in self?.delegate?.panelCancelledVoice() }
        model.onNewConversation = { [weak self] in self?.requestNewConversation() }
        model.onSettings = { [weak self] in self?.delegate?.panelRequestedSettings() }
        model.onOpenAISetup = { [weak self] in self?.delegate?.panelRequestedAISetup() }
        model.onOpenAISetupTarget = { [weak self] target in self?.delegate?.panelRequestedAISetup(target: target) }
        model.onRetry = { [weak self] in
            guard let self, let instruction = self.model.retryInstruction else { return }
            self.model.errorDismissed = true
            self.delegate?.panelSubmitted(instruction)
            self.resignKeyFocus()
        }
        model.onSelectModel = { [weak self] id in
            guard let self else { return }
            self.delegate?.panelSelectedModel(id)
            self.setModel(self.settings.barModelID)
            self.refocusAfterMenu()
        }
        model.onSelectEffort = { [weak self] level in
            guard let self else { return }
            // Stored at once: a task sent right after reads this level, with no debounce in between.
            self.settings.setReasoningEffort(level, for: self.model.modelID)
            self.refreshEffort()
            self.refocusAfterMenu()
        }
        model.onConfirm = { [weak self] approved in self?.resolveConfirmation(approved) }
        model.onContentHeightChange = { [weak self] height in self?.contentHeightChanged(height) }
        // The X only hides the bar: a running task keeps going.
        model.onMinimize = { [weak self] in self?.hide() }
        model.onRowClicked = { [weak self] in
            guard let self else { return }
            self.endDrag()
            self.focusInput()
        }
        model.onDragStarted = { [weak self] in self?.isDragging = true }
        model.onDragEnded = { [weak self] in
            guard let self else { return }
            self.isDragging = false
            self.snapToAnchor()
        }
        // The field is created with the row that holds it (often just after focusInput asked for it).
        model.onFieldCreated = { [weak self] in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.panel.isKeyWindow else { return }
                    self.focusField()
                }
            }
        }
        model.onTextEdited = { [weak self] in
            guard let self, self.model.surface == .error, !self.model.input.isEmpty else { return }
            self.model.errorDismissed = true
        }
    }

    // MARK: - PanelPresenting

    var isVisible: Bool { panel.isVisible && !isHiding }

    /// A confirmation is waiting for an answer (the shortcut then focuses the bar instead of hiding it).
    var hasPendingConfirmation: Bool { confirmContinuation != nil }

    func show() {
        if isVisible { return }
        presentationGeneration += 1
        let wasOnScreen = panel.isVisible
        isHiding = false
        // Shown again mid-fade: the key state was frozen for the fade.
        if !isSnapshotMode, model.panelIsKey != panel.isKeyWindow { model.panelIsKey = panel.isKeyWindow }
        if !wasOnScreen {
            layoutScreen = Self.screenWithMouse()
            applyFrame(targetFrame())
            panel.alphaValue = 0
        }
        panel.orderFrontRegardless()
        if !model.isOnScreen { model.isOnScreen = true }
        if isSnapshotMode {
            // Rendered with cacheDisplay: never visible on the desktop, never in the way of a click.
            panel.alphaValue = 0
            panel.ignoresMouseEvents = true
            return
        }
        // Clicks were off while fading out; keep them off only while the agent's pointer is passing through.
        panel.ignoresMouseEvents = clickThroughTask != nil
        let reduce = reduceMotion
        if !reduce && !wasOnScreen { model.presentScale = 0.97 }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = reduce ? 0.1 : 0.16
            context.timingFunction = CAMediaTimingFunction(name: reduce ? .linear : .easeOut)
            panel.animator().alphaValue = 1
        } completionHandler: { [weak self] in
            // The shadow was taken from the content at 97% scale: take it again at full size.
            MainActor.assumeIsolated { self?.panel.invalidateShadow() }
        }
        if reduce {
            model.presentScale = 1
        } else {
            withAnimation(.easeOut(duration: 0.16)) { model.presentScale = 1 }
        }
    }

    func hide() {
        model.historyExpanded = false
        model.showsEffortDial = false
        clearNewThreadNotice()
        resolveConfirmation(false, restoreFocus: false)
        // Hiding ends listening and a clip being recorded; a clip already sent keeps going and its
        // description brings the bar back.
        if model.isListening || model.clipStatus?.isCapturing == true {
            delegate?.panelCancelledVoice()
        }
        guard panel.isVisible, !isHiding else { return }
        isHiding = true
        if isSnapshotMode {
            model.panelIsKey = false
        } else if panel.isKeyWindow {
            // Give the keyboard back now, not after the fade: keys typed meanwhile belong to the user's
            // app, never to the fading field (a Return there would submit the draft).
            panel.orderOut(nil)
            panel.orderFrontRegardless()
        }
        model.autoShown = false
        model.isHovered = false
        pointer.location = nil
        meter.reset()
        // A click on the fading bar would make it key again (and take the keyboard) just before it goes.
        if !isSnapshotMode { panel.ignoresMouseEvents = true }
        presentationGeneration += 1
        let generation = presentationGeneration
        let reduce = reduceMotion
        if !reduce { withAnimation(.easeIn(duration: 0.12)) { model.presentScale = 0.98 } }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = reduce ? 0.1 : 0.12
            context.timingFunction = CAMediaTimingFunction(name: reduce ? .linear : .easeIn)
            panel.animator().alphaValue = 0
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.presentationGeneration == generation else { return }
                self.isHiding = false
                self.panel.orderOut(nil)
                self.panel.alphaValue = 1
                self.model.presentScale = 1
                if self.model.panelIsKey { self.model.panelIsKey = false }
                if self.model.isOnScreen { self.model.isOnScreen = false }
            }
        }
    }

    /// Hides the panel if it has keyboard focus; otherwise shows it (if needed) and focuses it. A pending
    /// confirmation is never hidden this way (hiding would decline it): the bar is focused instead.
    func toggle() {
        if confirmContinuation == nil && isVisible && isKey { hide() } else { focusInput() }
    }

    /// Whether the bar has the keyboard (simulated in snapshot mode, which never takes it).
    private var isKey: Bool { isSnapshotMode ? model.panelIsKey : panel.isKeyWindow }

    func focusInput() {
        show()
        // The user opened it: it no longer hides by itself when Finished collapses.
        model.autoShown = false
        if isSnapshotMode {
            // Never take the keyboard while rendering snapshots: keys meant for another app would land here.
            model.panelIsKey = true
            return
        }
        // makeKeyAndOrderFront on a non-activating panel takes keyboard focus without activating Glide.
        panel.makeKeyAndOrderFront(nil)
        // The SwiftUI text field is created on first layout; force it, and retry once if still absent.
        panel.contentView?.layoutSubtreeIfNeeded()
        if !focusField() {
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated { _ = self?.focusField() }
            }
        }
    }

    /// Puts the caret at the end of the text field. Returns false if the field doesn't exist yet.
    @discardableResult
    private func focusField() -> Bool {
        guard let field = model.textField, field.window === panel, panel.isVisible else { return false }
        if panel.firstResponder !== field.currentEditor() {
            panel.makeFirstResponder(field)
        }
        if let editor = field.currentEditor() {
            editor.selectedRange = NSRange(location: (field.stringValue as NSString).length, length: 0)
        }
        return true
    }

    /// Gives keyboard focus back to the frontmost app without hiding the panel, before the agent
    /// acts there: synthetic keystrokes go to whichever window is key. Also hands activation back
    /// if Glide itself is active (after Settings, onboarding or launch).
    func resignKeyFocus() {
        if isSnapshotMode {
            model.panelIsKey = false
            return
        }
        if panel.isKeyWindow, panel.isVisible {
            panel.orderOut(nil)
            panel.orderFrontRegardless()
        }
        UIActivation.yieldToPreviousApp()
    }

    func setListening(_ listening: Bool) {
        setListening(listening, pushToTalk: false)
    }

    func setListening(_ listening: Bool, pushToTalk: Bool) {
        let compact = listening && pushToTalk
        if model.isPushToTalkSession != compact {
            model.isPushToTalkSession = compact
            scheduleLayout()
        }
        if listening { model.showsEffortDial = false }
        if model.isListening != listening { model.isListening = listening }
        if !listening { meter.reset() }
    }

    func setVoiceLevel(_ level: Float) {
        // ~20 updates a second: none while the bar is minimized (nothing would show them).
        guard model.isListening, isVisible else { return }
        meter.update(level)
    }

    func setLiveTranscript(_ text: String?) {
        let value = text.flatMap { $0.isEmpty ? nil : $0 }
        if model.liveTranscript != value { model.liveTranscript = value }
        if value != nil { clearSettlingTranscript() }
    }

    func setModel(_ modelID: String) {
        if model.modelID != modelID { model.modelID = modelID }
        refreshEffort()
    }

    /// The level pill's options and value for the model the bar shows.
    private func refreshEffort() {
        guard !model.modelID.isEmpty else {
            if !model.effortOptions.isEmpty { model.effortOptions = [] }
            if !model.effort.isEmpty { model.effort = "" }
            return
        }
        let options = settings.effortOptions(for: model.modelID)
        let level = settings.reasoningEffort(for: model.modelID)
        if model.effortOptions != options { model.effortOptions = options }
        if model.effort != level { model.effort = level }
    }

    /// After a pick from the model or level menu the caret goes back to the end of the draft (never a
    /// selection that the next key would replace), if the bar still has the keyboard.
    private func refocusAfterMenu() {
        guard !isSnapshotMode else { return }
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.panel.isKeyWindow else { return }
                _ = self.focusField()
            }
        }
    }

    func setSetupHint(_ text: String?) {
        setSetupHint(text, actionTitle: nil, action: nil)
    }

    /// An action that opens the AI settings.
    func setSetupHint(_ text: String?, actionTitle: String?, action: (() -> Void)?) {
        setSetupHint(text, actionTitle: actionTitle, actionHintKey: Self.opensAISettingsHintKey, action: action)
    }

    nonisolated static let opensAISettingsHintKey = "bar.hint.choose_ai.a11y_hint"

    /// - Parameter actionHintKey: localization key of what the action does, for VoiceOver.
    func setSetupHint(_ text: String?, actionTitle: String?, actionHintKey: String, action: (() -> Void)?) {
        let value = text.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        let title = value == nil ? nil : actionTitle.flatMap {
            $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0
        }
        if model.setupHint != value { model.setupHint = value }
        if model.setupHintActionTitle != title { model.setupHintActionTitle = title }
        let hintKey = title == nil ? nil : actionHintKey
        if model.setupHintActionHintKey != hintKey { model.setupHintActionHintKey = hintKey }
        model.onSetupHintAction = title == nil ? nil : action
    }

    func preserveDraftIfEmpty(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        skipNextReturnResign = true
        if model.input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            model.input = trimmed
        }
    }

    /// Words the recognizer committed. Idle: they show dimmed until the task starts. Busy: they steer the
    /// task, so they join the conversation as a follow-up.
    func voiceCommitted(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if model.phase.isBusy {
            model.append(.user, trimmed, isSteer: true)
            return
        }
        beginVoiceTranscribing(preview: trimmed)
    }

    func beginVoiceTranscribing(preview: String) {
        let trimmed = preview.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.phase.isBusy else { return }
        model.settlingTranscript = trimmed
        settleTask?.cancel()
        settleTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(CommandBarTiming.settleTimeout)) } catch { return }
            self?.model.settlingTranscript = nil
        }
    }

    func clearVoiceTranscribing() {
        clearSettlingTranscript()
    }

    // MARK: - Astra clips

    /// The clip row while a clip is prepared, recorded or analyzed (nil once it ends). It stays until the
    /// clip ends, however long the analysis takes, and never touches the microphone's state.
    func setClipStatus(_ status: CommandBarClipStatus?) {
        if model.clipStatus != status { model.clipStatus = status }
        if status != nil { clearSettlingTranscript() }
    }

    /// Shows an Astra clip's description like a finished task's reply: on the Finished surface (or in the
    /// conversation while the bar is focused), with time to read it before it collapses. `autoShown`: the
    /// clip opened the bar, so it hides again once the description collapses. Display only: the text is
    /// never put in the field, sent to the agent or offered as an instruction to run again.
    func showClipResult(_ text: String, autoShown: Bool) {
        showResult(text, outcome: .described, autoShown: autoShown)
    }

    func showLocalFeedback(_ text: String, error: Bool) {
        clearSettlingTranscript()
        // A successful Hide or Start must not bring the dismissed bar back.
        guard !text.isEmpty, (isVisible || error), !hasPendingConfirmation else { return }
        if model.phase.isBusy {
            agentActivity(text)
        } else if error {
            show()
            agentError(text)
        } else {
            showResult(text, outcome: .local, autoShown: false)
        }
    }

    private func showResult(_ text: String, outcome: CommandBarOutcome, autoShown: Bool) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !model.phase.isBusy else { return }
        if model.clipStatus != nil { model.clipStatus = nil }
        clearSettlingTranscript()
        model.append(.agent, trimmed, source: outcome)
        model.outcome = outcome
        let wasVisible = isVisible
        show()
        if !wasVisible || autoShown { model.autoShown = true }
        startCollapseTimer()
    }

    /// The user asked to stop the running task: it ends as Stopped rather than Done.
    func noteStopRequested() {
        model.stopRequested = true
    }

    private func clearSettlingTranscript() {
        settleTask?.cancel()
        settleTask = nil
        if model.settlingTranscript != nil { model.settlingTranscript = nil }
    }

    // MARK: - AgentUI

    func agentPhaseChanged(_ phase: AgentPhase) {
        let wasBusy = model.phase.isBusy
        if case .error = phase, model.phase != phase {
            // The agent reports the error message just before switching to `.error`: that message ended the task.
            model.taskErrorID = model.messages.last.flatMap { $0.role == .error ? $0.id : nil }
        }
        if model.phase != phase { model.phase = phase }
        if phase.isBusy {
            clearSettlingTranscript()
        } else {
            activityTask?.cancel()
            activityTask = nil
            pendingActivity = nil
            if model.activity != nil { model.activity = nil }
            if model.stopRequested {
                // Stopped by a double Escape the app's monitor saw first: the panel's own second press is
                // still coming and must not hide the bar. The arming lapses within the second.
                if model.escapeArmed { model.escapeArmed = false }
            } else {
                disarmEscape()
            }
        }
        guard wasBusy, !phase.isBusy else { return }
        if case .error = phase {
            // A task-ending error comes back on screen by itself, then collapses again.
            if !isVisible {
                model.autoShown = true
                show()
                startCollapseTimer()
            }
            return
        }
        model.outcome = model.stopRequested ? .stopped : .done
        if !isVisible && model.latestReply != nil && !model.stopRequested {
            // The task's final reply comes back on screen by itself (never with the keyboard).
            model.autoShown = true
            show()
        }
        startCollapseTimer()
    }

    func agentActivity(_ text: String?) {
        // Headlines change at most every 0.25 s, so quick steps don't flicker.
        pendingActivity = text
        let now = ProcessInfo.processInfo.systemUptime
        let wait = lastActivityUptime + CommandBarTiming.headlineMinInterval - now
        if wait <= 0 {
            flushActivity()
        } else if activityTask == nil {
            activityTask = Task { @MainActor [weak self] in
                do { try await Task.sleep(for: .seconds(wait)) } catch { return }
                self?.flushActivity()
            }
        }
    }

    private func flushActivity() {
        activityTask = nil
        lastActivityUptime = ProcessInfo.processInfo.systemUptime
        if model.activity != pendingActivity { model.activity = pendingActivity }
    }

    func agentSaying(_ text: String?) {
        model.showReplyPreview(text, joinReply: model.phase.isBusy)
    }

    func agentSaid(_ text: String) {
        model.append(.agent, text, joinReply: model.phase.isBusy)
        // A reply that arrives after the task ended: show it if minimized.
        if !model.phase.isBusy, model.outcome != nil, !isVisible {
            model.autoShown = true
            show()
            startCollapseTimer()
        }
    }

    func agentError(_ text: String) {
        model.append(.error, text)
    }

    func agentConfirm(_ question: String) async -> Bool {
        // A newer confirmation supersedes (declines) any pending one and inherits its focus state.
        let wasKey = confirmContinuation != nil ? wasKeyBeforeConfirm : (isVisible && isKey)
        resolveConfirmation(false, restoreFocus: false)
        let token = UUID()
        confirmToken = token
        wasKeyBeforeConfirm = wasKey
        confirmShownUptime = ProcessInfo.processInfo.systemUptime
        model.confirmation = question
        // Never grab the keyboard to ask: keys the user meant for another app (a Return included)
        // would land on the card. It is answered with a click, or Return / Escape once the user
        // has focused the panel themselves.
        if wasKey { focusInput() } else { show() }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                confirmContinuation = continuation
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                guard let self, self.confirmToken == token else { return }
                self.resolveConfirmation(false)
            }
        }
    }

    func agentMetrics(_ metrics: TurnMetrics) {
        model.metrics = metrics
    }

    func clearConversation() {
        collapseTask?.cancel()
        model.resetConversation(instruction: nil)
        model.outcome = nil
        model.taskErrorID = nil
        model.metrics = nil
        clearSettlingTranscript()
        showNewThreadNotice()
        refocusAfterMenu()
    }

    private func requestNewConversation() {
        guard !hasPendingConfirmation else { return }
        guard !model.phase.isBusy else {
            agentActivity(LocalCommandRouter.Messages.busyNewConversation)
            return
        }
        delegate?.panelRequestedNewConversation()
    }

    private func showNewThreadNotice() {
        newThreadNoticeTask?.cancel()
        model.newThreadNotice = true
        newThreadNoticeTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(2.5)) } catch { return }
            guard let self else { return }
            self.newThreadNoticeTask = nil
            if self.model.newThreadNotice { self.model.newThreadNotice = false }
        }
    }

    private func clearNewThreadNotice() {
        newThreadNoticeTask?.cancel()
        newThreadNoticeTask = nil
        if model.newThreadNotice { model.newThreadNotice = false }
    }

    func agentTaskStarted(_ instruction: String) {
        clearNewThreadNotice()
        if !model.phase.isBusy { model.taskDragged = false }
        model.historyExpanded = false
        model.showsEffortDial = false
        // A failed instant command retries through the model while the same task is still active.
        if !model.phase.isBusy || model.messages.last?.role != .user || model.messages.last?.text != instruction {
            model.append(.user, instruction)
        }
        activityTask?.cancel()
        activityTask = nil
        pendingActivity = nil
        model.activity = nil
        model.metrics = nil
        model.outcome = nil
        model.stopRequested = false
        model.errorDismissed = false
        disarmEscape()
        clearSettlingTranscript()
        model.taskStartedAt = Date()
        // A bar that is on screen when a task starts is the user's (it came back for the last task, then
        // they used it): it must not hide itself when this task's Finished state collapses.
        model.autoShown = false
        collapseTask?.cancel()
        collapseTask = nil
        // Typed or spoken, the task acts in the user's app: the keyboard must not stay in the panel.
        resignKeyFocus()
    }

    // MARK: - Finished

    /// Collapses Finished after max(8 s, words / 3.5 s), at most 30 s, counting only while the bar is
    /// neither hovered nor focused. A bar that came back by itself hides again.
    private func startCollapseTimer() {
        collapseTask?.cancel()
        collapseTask = Task { @MainActor [weak self] in
            var elapsed: TimeInterval = 0
            let tick: TimeInterval = 0.25
            while true {
                do { try await Task.sleep(for: .seconds(tick)) } catch { return }
                guard let self else { return }
                if self.model.isListening || self.model.historyExpanded || self.model.showsEffortDial { elapsed = 0 }
                else if !(self.model.isHovered || self.model.panelIsKey) { elapsed += tick }
                // Reading time for what is on show: the error's message, otherwise the final reply.
                let shown = self.model.surface == .error ? self.model.newestError?.text : self.model.latestReply?.text
                let words = CommandBarTiming.wordCount(shown)
                if elapsed >= CommandBarTiming.collapseDelay(words: words) { break }
            }
            guard let self else { return }
            self.collapseTask = nil
            if self.model.outcome != nil { self.model.outcome = nil }
            if self.model.autoShown {
                self.model.autoShown = false
                self.hide()
            }
        }
    }

    // MARK: - Keys

    private func handleReturn() {
        let text = model.input.trimmingCharacters(in: .whitespacesAndNewlines)
        if confirmContinuation != nil {
            guard text.isEmpty else {
                // Typed words answer the card as a steer, never as a yes: decline it, then send them.
                model.input = ""
                resolveConfirmation(false, restoreFocus: false)
                if model.phase.isBusy { model.append(.user, text, isSteer: true) }
                delegate?.panelSubmitted(text)
                resignKeyFocus()
                return
            }
            // Only an empty field approves (whitespace is just cleared), and not with a Return
            // that was already on its way when the card appeared.
            guard model.input.isEmpty else {
                model.input = ""
                return
            }
            guard ProcessInfo.processInfo.systemUptime - confirmShownUptime >= Self.confirmReturnDelay else { return }
            resolveConfirmation(true)
            return
        }
        guard !text.isEmpty else { return }
        skipNextReturnResign = false
        model.input = ""
        // A steer joins the conversation right away (the agent reads it at its next step).
        if model.phase.isBusy { model.append(.user, text, isSteer: true) }
        model.errorDismissed = true
        delegate?.panelSubmitted(text)
        // The agent acts in the user's app next (a steer included): hand the keyboard back unless AI setup opened.
        if skipNextReturnResign {
            skipNextReturnResign = false
        } else {
            resignKeyFocus()
        }
    }

    /// Escape (see `CommandBarEscapeArming.handlePress`): declines a pending confirmation; two presses within
    /// 1 s stop a busy task (the first shows "Esc again to stop"); clears the field; dismisses an error; on an
    /// idle bar, hides it.
    private func handleEscape() {
        if model.showsEffortDial && !hasPendingConfirmation {
            model.showsEffortDial = false
            refocusAfterMenu()
            return
        }
        if confirmContinuation == nil, model.isListening || model.clipStatus != nil {
            delegate?.panelCancelledVoice()
            return
        }
        if model.usesHybridCard && model.historyExpanded {
            model.historyExpanded = false
            return
        }
        let result = escapeArming.handlePress(at: ProcessInfo.processInfo.systemUptime,
                                              confirming: confirmContinuation != nil,
                                              busy: model.phase.isBusy,
                                              hasInput: !model.input.isEmpty,
                                              showsError: model.surface == .error)
        if result.declineConfirmation {
            resolveConfirmation(false)
            return
        }
        if result.stopTask {
            disarmEscape()
            delegate?.panelRequestedStop()
            return
        }
        if result.consumedByStop {
            disarmEscape()
            return
        }
        if result.armStop {
            model.escapeArmed = true
            escapeDisarmTask?.cancel()
            escapeDisarmTask = Task { @MainActor [weak self] in
                do { try await Task.sleep(for: .seconds(CommandBarEscapeArming.window)) } catch { return }
                self?.disarmEscape()
            }
        }
        if result.clearInput {
            model.input = ""
        } else if result.dismissError {
            model.errorDismissed = true
        } else if result.hide {
            hide()
        }
    }

    private func disarmEscape() {
        escapeDisarmTask?.cancel()
        escapeDisarmTask = nil
        escapeArming.reset()
        if model.escapeArmed { model.escapeArmed = false }
    }

    /// ⌘D switches between voice and typing; the draft stays in the field either way.
    private func toggleVoiceFromKeyboard() {
        let wasListening = model.isListening
        model.onToggleVoice()
        guard wasListening else { return }
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { _ = self?.focusField() }
        }
    }

    /// The global shortcut: ⌘D from any app. The bar comes up without the keyboard, so typing in the user's
    /// app goes on. A question waiting for an answer covers the listening state, so nothing starts under it.
    func toggleConversation() {
        guard model.isListening || !hasPendingConfirmation else { return }
        show()
        toggleVoiceFromKeyboard()
    }

    /// Resumes the pending `agentConfirm`. With `restoreFocus`, hands the keyboard back to the
    /// frontmost app after an approval (the agent acts there next), or after a decline if the
    /// panel only became key to answer.
    private func resolveConfirmation(_ approved: Bool, restoreFocus: Bool = true) {
        guard let continuation = confirmContinuation else { return }
        confirmContinuation = nil
        confirmToken = nil
        model.confirmation = nil
        continuation.resume(returning: approved)
        if restoreFocus && (approved || !wasKeyBeforeConfirm) { resignKeyFocus() }
    }

    // MARK: - Hover

    private var hoverAllowed: Bool {
        isVisible && !panel.ignoresMouseEvents && ProcessInfo.processInfo.systemUptime >= hoverSuppressedUntil
    }

    private func setHovered(_ hovered: Bool) {
        let value = hovered && hoverAllowed
        if model.isHovered != value { model.isHovered = value }
    }

    // MARK: - Agent pointer

    /// The agent's pointer is heading for `point` (Quartz). Screenshots and the element list leave
    /// the panel out, so a target under it is fair game: let clicks fall through to the app below
    /// until shortly after the pointer gets there. Hover is suspended meanwhile.
    private func agentPointerWillMove(to point: CGPoint, duration: TimeInterval) {
        hoverSuppressedUntil = ProcessInfo.processInfo.systemUptime + CommandBarTiming.hoverSuppression
        host.cancelHover()
        if model.isHovered { model.isHovered = false }
        guard panel.isVisible,
              ScreenGeometry.quartzRect(fromCocoa: panel.frame).insetBy(dx: -4, dy: -4).contains(point) else { return }
        panel.ignoresMouseEvents = true
        clickThroughTask?.cancel()
        let hold = max(0, duration) + Self.clickThroughSlack
        clickThroughTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(hold)) } catch { return }
            guard let self else { return }
            self.clickThroughTask = nil
            if !self.isHiding { self.panel.ignoresMouseEvents = false }
        }
    }

    // MARK: - Geometry

    private func contentHeightChanged(_ height: CGFloat) {
        let rounded = max(CommandPanelView.minimumHeight(for: model.surface), ceil(height))
        guard abs(rounded - contentHeight) > 0.5 else { return }
        contentHeight = rounded
        scheduleLayout()
    }

    /// Lays the window out after the current SwiftUI pass (and after @Published values are stored).
    private func scheduleLayout() {
        guard !layoutScheduled else { return }
        layoutScheduled = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.layoutScheduled = false
                self.layoutWindow()
            }
        }
    }

    /// Grows the window at once (the content animates inside it); shrinks it once the content has settled.
    private func layoutWindow() {
        // Mid-drag the frame belongs to the user; the drop lays the bar out (snapToAnchor or endDrag).
        guard panel.isVisible, !isDragging else { return }
        let target = targetFrame()
        shrinkTask?.cancel()
        shrinkTask = nil
        if reduceMotion {
            applyFrame(target)
        } else {
            let visible = layoutVisibleFrame()
            let plan = CommandBarLayout.plan(current: panel.frame.size, target: target.size)
            let immediate = model.displayAnchor.frame(size: plan.immediate, in: visible)
            if !immediate.equalTo(panel.frame) { applyFrame(immediate) }
        }
        // Once the content has settled: the exact frame (a shrink waits until now), then the shadow. The
        // window shadow follows the content's shape only when invalidated, so a grow (applied before the
        // content animates into it) needs this second pass too, or the shadow keeps the old, smaller shape.
        let settle = reduceMotion ? 0.05 : CommandBarTiming.shrinkDelay
        shrinkTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(settle)) } catch { return }
            guard let self, self.panel.isVisible, !self.isDragging else { return }
            self.shrinkTask = nil
            let settled = self.targetFrame()
            if settled.equalTo(self.panel.frame) {
                self.panel.invalidateShadow()
            } else {
                self.applyFrame(settled)
            }
        }
    }

    /// The bar's frame for the current surface and content height at the anchor.
    private func targetFrame() -> NSRect {
        let visible = layoutVisibleFrame()
        // A click on Stop must not first focus and move the floating task back to the typing position.
        panel.becomesKeyOnlyIfNeeded = model.compactTask || (model.usesHybridCard && model.surface == .finished)
        let maxWidth = max(CommandPanelView.restingSize.width, visible.width - 2 * CommandBarAnchor.sideInset)
        if model.maxWidth != maxWidth { model.maxWidth = maxWidth }
        let width = model.width
        let maxHeight = (visible.height * CommandPanelView.maxHeightFraction).rounded(.down)
        if model.maxCardHeight != maxHeight { model.maxCardHeight = maxHeight }
        let minimum = model.voiceSize?.height ?? CommandPanelView.minimumHeight(for: model.surface)
        let height = min(max(contentHeight, minimum), maxHeight)
        return model.displayAnchor.frame(size: CGSize(width: width, height: height), in: visible)
    }

    private func layoutVisibleFrame() -> NSRect {
        let screen = layoutScreen.flatMap { screen in NSScreen.screens.contains(screen) ? screen : nil }
            ?? Self.screenWithMouse()
        return screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
    }

    private static func screenWithMouse() -> NSScreen? {
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main ?? NSScreen.screens.first
    }

    private func applyFrame(_ frame: NSRect) {
        panel.setFrame(frame, display: true)
        panel.invalidateShadow()
    }

    /// A press on the bar that didn't move it: lay out whatever changed while the button was down.
    private func endDrag() {
        guard isDragging else { return }
        isDragging = false
        scheduleLayout()
    }

    /// The screen configuration changed: re-anchor on the bar's screen, or on the pointer's if it is gone.
    private func screensChanged() {
        guard panel.isVisible, !isSnapshotMode else { return }
        if let screen = layoutScreen, !NSScreen.screens.contains(screen) { layoutScreen = nil }
        if layoutScreen == nil {
            let center = NSPoint(x: panel.frame.midX, y: panel.frame.midY)
            layoutScreen = NSScreen.screens.first { $0.frame.contains(center) } ?? Self.screenWithMouse()
        }
        shrinkTask?.cancel()
        shrinkTask = nil
        guard !isDragging else { return }
        applyFrame(targetFrame())
    }

    /// After a drag: the screen under the bar's center, and the third of it the bar was dropped in.
    private func snapToAnchor() {
        let center = NSPoint(x: panel.frame.midX, y: panel.frame.midY)
        let screen = NSScreen.screens.first { $0.frame.contains(center) } ?? panel.screen ?? Self.screenWithMouse()
        guard let screen else { return }
        layoutScreen = screen
        if model.compactTask { model.taskDragged = true }
        model.anchor = CommandBarAnchor.nearest(midX: center.x, in: screen.visibleFrame)
        shrinkTask?.cancel()
        shrinkTask = nil
        let target = targetFrame()
        if reduceMotion {
            applyFrame(target)
        } else {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.28
                context.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.25, 1)
                panel.animator().setFrame(target, display: true)
            } completionHandler: { [weak self] in
                MainActor.assumeIsolated { self?.panel.invalidateShadow() }
            }
        }
        if !isSnapshotMode {
            UserDefaults.standard.set(model.anchor.rawValue, forKey: CommandBarAnchor.defaultsKey)
        }
    }

    // MARK: - Debug (`--panel-snapshot`)

    /// Renders the panel's content over a backdrop to a PNG and describes its geometry.
    func debugSnapshot(to url: URL) -> String {
        guard let view = panel.contentView else { return "no content view" }
        view.layoutSubtreeIfNeeded()
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return "no bitmap" }
        view.cacheDisplay(in: view.bounds, to: rep)
        let size = view.bounds.size
        let dark = NSApp.effectiveAppearance.uiIsDark
        let colors = dark
            ? [NSColor(srgbRed: 0.10, green: 0.11, blue: 0.14, alpha: 1), NSColor(srgbRed: 0.22, green: 0.18, blue: 0.20, alpha: 1)]
            : [NSColor(srgbRed: 0.36, green: 0.42, blue: 0.52, alpha: 1), NSColor(srgbRed: 0.80, green: 0.70, blue: 0.62, alpha: 1)]
        let image = NSImage(size: size)
        image.lockFocus()
        NSGradient(colors: colors)?.draw(in: NSRect(origin: .zero, size: size), angle: -60)
        rep.draw(in: NSRect(origin: .zero, size: size), from: .zero, operation: .sourceOver,
                 fraction: 1, respectFlipped: false, hints: nil)
        image.unlockFocus()
        guard let tiff = image.tiffRepresentation, let flattened = NSBitmapImageRep(data: tiff),
              let png = flattened.representation(using: .png, properties: [:]), (try? png.write(to: url)) != nil else {
            return "could not write \(url.path)"
        }
        return "window \(panel.frame) visible \(layoutVisibleFrame()) surface \(model.surface) contentHeight \(contentHeight) sheet \(model.hasDetails) key \(model.panelIsKey)"
    }

    func debugSetHovered(_ hovered: Bool) {
        model.isHovered = hovered
    }

    /// Moves the bar to an anchor without saving it.
    func debugSetAnchor(_ anchor: CommandBarAnchor) {
        model.anchor = anchor
        layoutScreen = panel.screen ?? layoutScreen
        applyFrame(targetFrame())
    }

    func debugDeclineConfirmation() {
        resolveConfirmation(false)
    }

    func debugKeyEquivalent(_ event: NSEvent) -> Bool {
        panel.performKeyEquivalent(with: event)
    }

    func debugSetInput(_ text: String) {
        model.input = text
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { _ = self?.focusField() }
        }
    }

    /// Back to a fresh, idle, resting bar.
    func debugReset() {
        resolveConfirmation(false, restoreFocus: false)
        collapseTask?.cancel()
        collapseTask = nil
        clearSettlingTranscript()
        disarmEscape()
        setListening(false)
        setLiveTranscript(nil)
        setSetupHint(nil)
        model.input = ""
        model.phase = .idle
        model.activity = nil
        pendingActivity = nil
        model.metrics = nil
        model.resetConversation(instruction: nil)
        clearNewThreadNotice()
        model.taskErrorID = nil
        model.outcome = nil
        model.stopRequested = false
        model.errorDismissed = false
        model.isHovered = false
        model.autoShown = false
        model.taskStartedAt = nil
        model.taskDragged = false
        model.anchor = .center
    }
}

/// Buttons (Stop, Continue, Cancel…) act on the first click even while the panel isn't key, which is
/// most of the time while the agent works. Tracks the pointer itself (active always, so it works while
/// the panel isn't key and Glide isn't active) for hover: the minimize X and control highlights.
private final class CommandPanelHostingView: NSHostingView<CommandPanelView> {
    var onHoverChange: ((Bool) -> Void)?
    var onPointerMove: ((CGPoint?) -> Void)?
    var hoverAllowed: () -> Bool = { true }
    private var hoverArea: NSTrackingArea?
    private var dwellTask: Task<Void, Never>?
    private var isInside = false

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        guard !Self.isSynthetic(event) else { return }
        isInside = true
        pointerMoved(event)
        beginDwell()
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        guard !Self.isSynthetic(event) else { return }
        if !isInside {
            isInside = true
            beginDwell()
        }
        pointerMoved(event)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        isInside = false
        cancelHover()
    }

    /// Clears hover now (the pointer left, or the agent's pointer is about to move).
    func cancelHover() {
        dwellTask?.cancel()
        dwellTask = nil
        onPointerMove?(nil)
        onHoverChange?(false)
        isInside = false
    }

    private func beginDwell() {
        dwellTask?.cancel()
        dwellTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(CommandBarTiming.hoverDwell)) } catch { return }
            guard let self, self.isInside else { return }
            self.dwellTask = nil
            self.onHoverChange?(self.hoverAllowed())
        }
    }

    private func pointerMoved(_ event: NSEvent) {
        guard hoverAllowed() else {
            onPointerMove?(nil)
            return
        }
        let local = convert(event.locationInWindow, from: nil)
        onPointerMove?(CGPoint(x: local.x, y: isFlipped ? local.y : bounds.height - local.y))
    }

    /// Events Glide posted itself (the agent's pointer) never count as hover.
    private static func isSynthetic(_ event: NSEvent) -> Bool {
        event.cgEvent?.getIntegerValueField(.eventSourceUserData) == SyntheticInput.eventTag
    }
}

/// Borderless, non-activating, key-capable panel.
private final class CommandPanelWindow: NSPanel {
    var onEscape: (() -> Void)?
    var onReturn: (() -> Void)?
    var onToggleVoice: (() -> Void)?
    var onNewConversation: (() -> Void)?
    var onSettings: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// The field editor draws Glide's caret and selection (not the system accent).
    private lazy var accentFieldEditor: NSTextView = {
        let editor = NSTextView()
        editor.isFieldEditor = true
        editor.insertionPointColor = Brand.accent
        editor.selectedTextAttributes = [.backgroundColor: Brand.accent.withAlphaComponent(0.28)]
        return editor
    }()

    override func fieldEditor(_ createFlag: Bool, for object: Any?) -> NSText? {
        if object is NSTextField { return accentFieldEditor }
        return super.fieldEditor(createFlag, for: object)
    }

    /// The agent's own keystrokes and clicks never reach the panel (they could otherwise type an
    /// instruction into it, submit it as a steer, stop the task or answer a confirmation).
    override func sendEvent(_ event: NSEvent) {
        if UISyntheticInputFilter.isSynthetic(event) { return }
        super.sendEvent(event)
    }

    /// Escape when the text field isn't first responder (NSPanel would otherwise close).
    override func cancelOperation(_ sender: Any?) {
        onEscape?()
    }

    override func keyDown(with event: NSEvent) {
        // Return / keypad Enter when the text field isn't first responder.
        if event.keyCode == 36 || event.keyCode == 76 {
            onReturn?()
        } else {
            super.keyDown(with: event)
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if UISyntheticInputFilter.isSynthetic(event) { return true }
        if event.type == .keyDown,
           event.modifierFlags.intersection([.command, .control, .option, .shift]) == .command,
           event.charactersIgnoringModifiers == "," {
            if !event.isARepeat { onSettings?() }
            return true
        }
        // ⌘D: voice ⇄ typing.
        if event.type == .keyDown,
           event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           event.charactersIgnoringModifiers == "d" {
            if !event.isARepeat { onToggleVoice?() }
            return true
        }
        // ⌘K: new thread.
        if event.type == .keyDown,
           event.modifierFlags.intersection([.command, .control, .option, .shift]) == .command,
           event.charactersIgnoringModifiers?.lowercased() == "k" {
            if !event.isARepeat { onNewConversation?() }
            return true
        }
        if super.performKeyEquivalent(with: event) { return true }
        return UIEditingShortcuts.perform(event)
    }
}
