import AppKit
import Combine
import SwiftUI
import GlideCore

/// First-run window: the AI model (Claude Code or an API provider) plus the permissions Glide needs, with live state.
@MainActor
final class OnboardingWindowController: NSObject, NSWindowDelegate {
    /// Called after the user presses Start or Continue anyway (the window is already closed).
    var onFinish: (() -> Void)?

    private let settings: AppSettings
    private let draftSettings: AppSettings
    private let keys: APIKeyStore
    private let codexStatusProvider: () -> CodexAccountStatus?
    private let window: UIEditableWindow
    private let permissionMonitor: UIPermissionMonitor
    private let claudeStatus: UIClaudeStatusModel
    private let flow: OnboardingFlowState
    private var localizationCancellable: AnyCancellable?

    init(settings: AppSettings, claudeStatus: @escaping () async -> ClaudeStatus,
         permissions: PermissionsProviding, hotKeyName: String,
         keys: APIKeyStore? = nil,
         codexStatusProvider: @escaping () -> CodexAccountStatus? = { CodexAccountTracker.shared.snapshot.status },
         makeProviderState: (@MainActor () -> UIProviderSetupState)? = nil) {
        self.settings = settings
        let draft = AppSettings.makeInMemoryDraft(copying: settings)
        self.draftSettings = draft
        let resolvedKeys = keys ?? .shared
        self.keys = resolvedKeys
        self.codexStatusProvider = codexStatusProvider
        let monitor = UIPermissionMonitor(permissions: permissions)
        permissionMonitor = monitor
        let claude = UIClaudeStatusModel(fetch: claudeStatus)
        self.claudeStatus = claude
        let providerState = (makeProviderState?()) ?? UIProviderSetupState()
        let flow = OnboardingFlowState(
            settings: settings,
            draftSettings: draft,
            keys: resolvedKeys,
            permissions: monitor,
            claude: claude,
            providerState: providerState,
            codexStatusProvider: codexStatusProvider)
        self.flow = flow
        window = UIEditableWindow(
            contentRect: NSRect(x: 0, y: 0, width: 560, height: 640),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: true)
        super.init()

        flow.onFinish = { [weak self] in self?.finish() }
        window.title = L10n.tr("onboarding.window_title")
        localizationCancellable = AppLocalization.shared.$revision.sink { [weak self] _ in
            self?.window.title = L10n.tr("onboarding.window_title")
        }
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = SettingsTheme.nsCanvas
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.isMovableByWindowBackground = true
        window.delegate = self
        let host = NSHostingView(rootView: OnboardingView(
            flow: flow,
            settings: settings,
            draftSettings: draft,
            keys: resolvedKeys,
            permissions: monitor,
            claude: claude,
            providerState: providerState,
            hotKeyName: hotKeyName,
            onHeightChange: { [weak self] height in self?.fitHeight(height) }))
        // The window follows the content's height (step 1 grows with an API provider's rows) instead.
        host.sizingOptions = []
        window.contentView = host
    }

    var windowForTesting: NSWindow { window }
    var draftSettingsForTesting: AppSettings { draftSettings }
    var flowForTesting: OnboardingFlowState { flow }
    func refreshPermissionsForTesting() { permissionMonitor.refresh() }

    /// Resizes the window to the content's ideal height, keeping its top edge (within the screen).
    private func fitHeight(_ height: CGFloat) {
        let target = ceil(height)
        guard target > 0, abs(window.frame.height - target) > 0.5 else { return }
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                var frame = self.window.frame
                let maxHeight = (self.window.screen ?? NSScreen.main)?.visibleFrame.height ?? target
                let newHeight = min(target, maxHeight)
                frame.origin.y += frame.height - newHeight
                frame.size.height = newHeight
                if let visible = (self.window.screen ?? NSScreen.main)?.visibleFrame, frame.minY < visible.minY {
                    frame.origin.y = visible.minY
                }
                self.window.setFrame(frame, display: true, animate: false)
            }
        }
    }

    func show() {
        NSApp.activate()
        if !window.isVisible { window.center() }
        window.makeKeyAndOrderFront(nil)
        permissionMonitor.setActive(true)
        if settings.usesClaudeCode, !claudeStatus.isChecking { claudeStatus.recheck() }
    }

    /// Debug (`--panel-snapshot`): renders the window's content to a PNG.
    func debugSnapshot(to url: URL) -> String {
        window.uiDebugSnapshot(to: url)
    }

    private func finish() {
        if settings.aiActivationState == .unconfigured {
            settings.skipAI()
        }
        settings.hasCompletedOnboarding = true
        window.close()
        onFinish?()
    }

    // MARK: - NSWindowDelegate

    func windowWillClose(_ notification: Notification) {
        permissionMonitor.setActive(false)
    }

    func windowDidChangeOcclusionState(_ notification: Notification) {
        permissionMonitor.setActive(window.isVisible && window.occlusionState.contains(.visible))
    }

    /// Coming back from Terminal (after `claude auth login`) re-checks automatically.
    func windowDidBecomeKey(_ notification: Notification) {
        if settings.usesClaudeCode, !claudeStatus.isReady && !claudeStatus.isChecking { claudeStatus.recheck() }
    }
}

// MARK: - Flow State

@MainActor
final class OnboardingFlowState: ObservableObject {
    let settings: AppSettings
    let draftSettings: AppSettings
    let keys: APIKeyStore
    let permissions: UIPermissionMonitor
    let claude: UIClaudeStatusModel
    let providerState: UIProviderSetupState
    private let codexStatusProvider: () -> CodexAccountStatus?
    var onFinish: (() -> Void)?

    @Published var selectedProviderTag: String
    @Published var editingAIAfterReturn = false
    @Published var codexStatus: CodexAccountStatus?
    @Published var saveError: String?

    private var lastSyncedActivationState: AIActivationState
    private var lastSyncedModel: String
    private var draftBaseURLSubscription: AnyCancellable?

    init(settings: AppSettings, draftSettings: AppSettings, keys: APIKeyStore,
         permissions: UIPermissionMonitor, claude: UIClaudeStatusModel,
         providerState: UIProviderSetupState,
         codexStatusProvider: @escaping () -> CodexAccountStatus?) {
        self.settings = settings
        self.draftSettings = draftSettings
        self.keys = keys
        self.permissions = permissions
        self.claude = claude
        self.providerState = providerState
        self.codexStatusProvider = codexStatusProvider
        self.selectedProviderTag = settings.isAIActivated ? settings.providerID : ""
        self.codexStatus = codexStatusProvider()
        self.lastSyncedActivationState = settings.aiActivationState
        self.lastSyncedModel = settings.model
        self.draftBaseURLSubscription = draftSettings.$providerBaseURLs
            .dropFirst()
            .sink { [weak self] newBaseURLs in
                self?.syncProviderBaseURLDraft(from: newBaseURLs)
            }
    }

    var missingRequiredPermissions: Bool {
        PermissionKind.allCases.contains { $0.isRequired && permissions.state($0) != .granted }
    }

    var isPermissionsOnlyReturn: Bool {
        settings.onboardingReturnsForPermissionsOnly(missingRequiredPermissions: missingRequiredPermissions)
    }

    var codexDisplay: CodexAccountDisplay {
        codexStatus.map(CodexAccountDisplay.status) ?? .notChecked
    }

    var claudeState: PermissionState {
        guard let status = claude.status else { return .notDetermined }
        return status.isInstalled && status.loggedIn ? .granted : .denied
    }

    var aiReady: Bool {
        guard !selectedProviderTag.isEmpty else { return false }
        if selectedProviderTag != AppSettings.claudeProviderID, let preset = draftSettings.apiPreset {
            guard draftSettings.apiSetupProblem(keys: keys) == nil else { return false }
            if preset.backend == .codex { return codexDisplay.isReady }
            return true
        }
        return claude.isReady
    }

    /// Step 1: skipped is separate from AI readiness; only an activated/ready AI provider satisfies AI readiness.
    var aiState: PermissionState {
        if settings.isAISkipped && selectedProviderTag.isEmpty { return .notDetermined }
        if isPermissionsOnlyReturn && !editingAIAfterReturn && settings.canCompleteOnboarding {
            return settings.isAISkipped ? .notDetermined : (aiReady ? .granted : .notDetermined)
        }
        if selectedProviderTag.isEmpty { return .notDetermined }
        if selectedProviderTag != AppSettings.claudeProviderID, draftSettings.apiPreset != nil {
            return aiReady ? .granted : .denied
        }
        return claudeState
    }

    var canContinueAnyway: Bool {
        !missingRequiredPermissions
    }

    /// When skipped (or returning only for revoked permissions), Start requires only the required macOS permissions;
    /// otherwise AI readiness plus required macOS permissions.
    var canStart: Bool {
        let permissionsGranted = !missingRequiredPermissions
        if settings.isAISkipped && selectedProviderTag.isEmpty { return permissionsGranted }
        if isPermissionsOnlyReturn && !editingAIAfterReturn && settings.canCompleteOnboarding { return permissionsGranted }
        return aiReady && permissionsGranted
    }

    func onAppear() {
        codexStatus = codexStatusProvider()
        if settings.aiActivationState != lastSyncedActivationState || settings.model != lastSyncedModel {
            syncFromSettings()
        } else {
            resetProviderState()
        }
    }

    func refreshCodexStatus() {
        codexStatus = codexStatusProvider()
    }

    func syncFromSettings() {
        lastSyncedActivationState = settings.aiActivationState
        lastSyncedModel = settings.model
        if settings.isAIActivated {
            if selectedProviderTag != settings.providerID {
                selectedProviderTag = settings.providerID
            }
            if draftSettings.model != settings.model {
                draftSettings.model = settings.model
            }
            for preset in ModelPreset.all where preset.allowsCustomBaseURL {
                let target = settings.providerBaseURLs[preset.id] ?? ""
                _ = draftSettings.setBaseURL(target, for: preset)
            }
            for preset in ModelPreset.all {
                let mode = settings.imageMode(for: preset)
                if draftSettings.imageMode(for: preset) != mode {
                    draftSettings.setImageMode(mode, for: preset)
                }
            }
        } else if settings.isAISkipped {
            selectedProviderTag = ""
        }
        resetProviderState()
    }

    private func syncProviderBaseURLDraft(from newBaseURLs: [String: String]) {
        let presetID = providerState.presetID
        guard !presetID.isEmpty else { return }
        let stored = newBaseURLs[presetID] ?? ""
        if providerState.baseURLDraft.trimmingCharacters(in: .whitespacesAndNewlines) != stored {
            providerState.baseURLDraft = stored
        }
    }

    func resetProviderState() {
        if selectedProviderTag != AppSettings.claudeProviderID,
           !selectedProviderTag.isEmpty,
           let preset = ModelPreset.preset(id: selectedProviderTag) ?? draftSettings.apiPreset,
           providerState.presetID != preset.id {
            providerState.reset(for: preset, settings: draftSettings)
        }
    }

    func selectProvider(_ tag: String) {
        selectedProviderTag = tag
        saveError = nil
        if tag.isEmpty {
            return
        }
        if tag == AppSettings.claudeProviderID {
            draftSettings.selectProvider(AppSettings.claudeProviderID)
            if !claude.isChecking { claude.recheck() }
        } else {
            draftSettings.selectProvider(tag)
            resetProviderState()
        }
    }

    func skipAI() {
        selectedProviderTag = ""
        editingAIAfterReturn = false
        saveError = nil
        settings.skipAI()
        lastSyncedActivationState = settings.aiActivationState
        lastSyncedModel = settings.model
    }

    func beginEditingAIAfterReturn() {
        editingAIAfterReturn = true
    }

    func chooseClaudeAfterSkip() {
        selectProvider(AppSettings.claudeProviderID)
    }

    @discardableResult
    func commitDraftAndActivateAI() -> Bool {
        if selectedProviderTag == AppSettings.claudeProviderID {
            guard !settings.isConnectionInUse(settings.providerID) else {
                saveError = L10n.tr("provider.key.in_use")
                return false
            }
            let claudeModel = draftSettings.apiPreset == nil
                ? draftSettings.model
                : (settings.providerModels[AppSettings.claudeProviderID] ?? "sonnet")
            settings.activateAI(model: claudeModel)
            lastSyncedActivationState = settings.aiActivationState
            lastSyncedModel = settings.model
            saveError = nil
            return true
        }
        if let preset = draftSettings.apiPreset {
            guard !settings.isConnectionInUse(settings.providerID),
                  !settings.isConnectionInUse(preset.id) else {
                saveError = L10n.tr("provider.key.in_use")
                return false
            }
            let draftURL = draftSettings.providerBaseURLs[preset.id] ?? ""
            guard settings.setBaseURL(draftURL, for: preset) else {
                saveError = L10n.tr("provider.key.in_use")
                return false
            }
            settings.setImageMode(draftSettings.imageMode(for: preset), for: preset)
            settings.activateAI(model: draftSettings.model)
            lastSyncedActivationState = settings.aiActivationState
            lastSyncedModel = settings.model
            saveError = nil
            return true
        }
        return false
    }

    func continueAnyway() {
        guard canContinueAnyway else { return }
        settings.skipAI()
        lastSyncedActivationState = settings.aiActivationState
        lastSyncedModel = settings.model
        onFinish?()
    }

    func start() {
        guard canStart else { return }
        if !selectedProviderTag.isEmpty && aiReady && !(isPermissionsOnlyReturn && !editingAIAfterReturn) {
            guard commitDraftAndActivateAI() else { return }
        }
        onFinish?()
    }
}

// MARK: - View

private struct OnboardingView: View {
    @ObservedObject var flow: OnboardingFlowState
    @ObservedObject var settings: AppSettings
    @ObservedObject var draftSettings: AppSettings
    @ObservedObject var keys: APIKeyStore
    @ObservedObject var permissions: UIPermissionMonitor
    @ObservedObject var claude: UIClaudeStatusModel
    @ObservedObject var providerState: UIProviderSetupState
    let hotKeyName: String
    let onHeightChange: (CGFloat) -> Void
    @ObservedObject private var l10n = AppLocalization.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    header
                        .padding(.top, 32)
                        .padding(.bottom, 22)
                    VStack(alignment: .leading, spacing: 0) {
                        OnboardingStep(number: 1, title: step1Title,
                                       state: flow.aiState, isBusy: flow.selectedProviderTag == AppSettings.claudeProviderID && claude.isChecking) {
                            aiStepContent
                        }
                        Divider().overlay(SettingsTheme.hairline).padding(.leading, 44)
                        permissionStep(number: 2, kinds: [.screenRecording], title: l10n.tr("onboarding.step2.title")) {
                            Text(l10n.tr("onboarding.step2.detail"))
                        }
                        Divider().overlay(SettingsTheme.hairline).padding(.leading, 44)
                        permissionStep(number: 3, kinds: [.accessibility], title: l10n.tr("onboarding.step3.title")) {
                            Text(PermissionKind.accessibility.purpose)
                        }
                        Divider().overlay(SettingsTheme.hairline).padding(.leading, 44)
                        permissionStep(number: 4, kinds: [.microphone, .speechRecognition],
                                       title: l10n.tr("onboarding.step4.title"), optional: true) {
                            Text(l10n.tr("onboarding.step4.detail"))
                        }
                    }
                    .padding(.horizontal, 4)
                    .background(SettingsCardBackground(cornerRadius: 12))
                }
                .padding(.bottom, 16)
            }
            .scrollIndicators(.automatic)

            Divider().overlay(SettingsTheme.hairline)
            footer
                .padding(.top, 14)
        }
        .padding(.horizontal, 32)
        .padding(.bottom, 22)
        .frame(width: 560)
        .frame(minHeight: 620)
        .background(SettingsTheme.canvas)
        .background(GeometryReader { proxy in
            Color.clear.preference(key: OnboardingHeightKey.self, value: proxy.size.height)
        })
        .onPreferenceChange(OnboardingHeightKey.self) { onHeightChange($0) }
        .frame(maxHeight: .infinity, alignment: .top)
        .onAppear { flow.onAppear() }
        .onChange(of: draftSettings.providerID) { _, _ in flow.resetProviderState() }
        .onChange(of: settings.aiActivationState) { _, _ in flow.syncFromSettings() }
        .onReceive(NotificationCenter.default.publisher(for: CodexAccountTracker.didChange).receive(on: DispatchQueue.main)) { _ in
            flow.refreshCodexStatus()
        }
    }

    private var step1Title: String {
        if flow.isPermissionsOnlyReturn && !flow.editingAIAfterReturn {
            if settings.isAISkipped { return l10n.tr("onboarding.step1.skipped_title") }
            return l10n.format("onboarding.step1.title", settings.apiPreset?.localizedTitle ?? "Claude Code")
        }
        if settings.isAISkipped && flow.selectedProviderTag.isEmpty {
            return l10n.tr("onboarding.step1.skipped_title")
        }
        if flow.selectedProviderTag.isEmpty {
            return l10n.tr("onboarding.step1.unselected_title")
        }
        let title = flow.selectedProviderTag == AppSettings.claudeProviderID
            ? "Claude Code"
            : (ModelPreset.preset(id: flow.selectedProviderTag)?.localizedTitle ?? "Claude Code")
        return l10n.format("onboarding.step1.title", title)
    }

    @ViewBuilder
    private var aiStepContent: some View {
        if flow.isPermissionsOnlyReturn && !flow.editingAIAfterReturn {
            VStack(alignment: .leading, spacing: 8) {
                let summary = settings.isAISkipped
                    ? l10n.tr("onboarding.ai.permissions_return_skipped")
                    : ModelChoice.displayName(for: settings.model)
                Text(l10n.format("onboarding.ai.permissions_return_detail", summary))
                    .foregroundStyle(SettingsTheme.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button(l10n.tr("onboarding.ai.change")) {
                    flow.beginEditingAIAfterReturn()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityHint(l10n.tr("bar.hint.choose_ai.a11y_hint"))
            }
        } else if settings.isAISkipped && flow.selectedProviderTag.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text(l10n.tr("onboarding.ai.skipped_detail"))
                    .foregroundStyle(SettingsTheme.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button(l10n.tr("onboarding.ai.change")) {
                    flow.chooseClaudeAfterSkip()
                }
                .buttonStyle(.borderedProminent)
                .tint(Color.uiAccent)
                .controlSize(.small)
                .accessibilityLabel(l10n.tr("onboarding.ai.change"))
                .accessibilityHint(l10n.tr("bar.hint.choose_ai.a11y_hint"))
            }
        } else {
            VStack(alignment: .leading, spacing: 10) {
                if flow.selectedProviderTag.isEmpty {
                    Text(l10n.tr("onboarding.ai.choose_prompt"))
                        .foregroundStyle(SettingsTheme.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 10) {
                    Picker(l10n.tr("settings.ai.model"), selection: Binding(
                        get: { flow.selectedProviderTag },
                        set: { flow.selectProvider($0) }
                    )) {
                        Text(l10n.tr("onboarding.ai.choose_placeholder")).tag("")
                        Divider()
                        Text(l10n.tr("settings.ai.claude_subscription")).tag(AppSettings.claudeProviderID)
                        Divider()
                        ForEach(ModelPreset.all) { Text($0.localizedTitle).tag($0.id) }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 280, alignment: .leading)
                    .accessibilityLabel(l10n.tr("voice.model.a11y"))

                    Button(l10n.tr("onboarding.ai.skip")) {
                        flow.skipAI()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
                    .accessibilityLabel(l10n.tr("onboarding.ai.skip"))
                }

                if flow.selectedProviderTag == AppSettings.claudeProviderID {
                    claudeDetail
                    if claude.isReady && !settings.isAIActivated {
                        Button(l10n.tr("onboarding.ai.use_model")) {
                            _ = flow.commitDraftAndActivateAI()
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(Color.uiAccent)
                        .controlSize(.small)
                    }
                } else if !flow.selectedProviderTag.isEmpty, let preset = draftSettings.apiPreset {
                    VStack(alignment: .leading, spacing: 8) {
                        UIProviderSetup(preset: preset, settings: draftSettings, keys: keys,
                                        state: providerState, compact: true)
                        Text(draftSettings.privacyNote(for: preset))
                            .font(.system(size: 11))
                            .foregroundStyle(.tertiary)
                            .fixedSize(horizontal: false, vertical: true)
                        if flow.aiReady && (!settings.isAIActivated || settings.model != draftSettings.model ||
                                       (settings.providerBaseURLs[preset.id] ?? "") != (draftSettings.providerBaseURLs[preset.id] ?? "") ||
                                       settings.imageMode(for: preset) != draftSettings.imageMode(for: preset)) {
                            Button(l10n.tr("onboarding.ai.use_model")) {
                                _ = flow.commitDraftAndActivateAI()
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(Color.uiAccent)
                            .controlSize(.small)
                        }
                    }
                }

                if let saveError = flow.saveError {
                    Text(saveError)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel(saveError)
                }
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            Image(systemName: "cursorarrow.rays")
                .font(.system(size: 30, weight: .regular))
                .foregroundStyle(Color.uiAccent)
                .accessibilityHidden(true)
            Text(l10n.tr("onboarding.window_title"))
                .font(.system(size: 24, weight: .semibold))
            Text(l10n.tr("onboarding.header_subtitle"))
                .font(.system(size: 13.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var claudeDetail: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let status = claude.status, !status.isInstalled {
                Text(l10n.tr("onboarding.claude.install"))
                UICommandSnippet(command: "curl -fsSL https://claude.ai/install.sh | bash")
            } else if claude.isReady, let status = claude.status {
                Text(status.version.map { l10n.format("onboarding.claude.ready_version", $0) } ?? l10n.tr("onboarding.claude.ready"))
            } else {
                Text(l10n.tr("onboarding.claude.signin_hint"))
            }
            HStack(spacing: 10) {
                if !claude.isReady {
                    UICommandSnippet(command: "claude")
                }
                Button(l10n.tr("onboarding.recheck")) { claude.recheck() }
                    .disabled(claude.isChecking)
            }
            if let detail = claude.status?.detail, !detail.isEmpty, !claude.isReady {
                Text(detail).font(.system(size: 11)).foregroundStyle(.tertiary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func permissionStep<Detail: View>(number: Int, kinds: [PermissionKind], title: String,
                                              optional: Bool = false,
                                              @ViewBuilder detail: () -> Detail) -> some View {
        let state = PermissionState.uiCombined(kinds.map(permissions.state))
        let requesting = kinds.contains { permissions.requesting.contains($0) }
        let detailView = detail()
        return OnboardingStep(number: number, title: title, optional: optional, state: state, isBusy: requesting) {
            VStack(alignment: .leading, spacing: 8) {
                detailView
                if state != .granted {
                    HStack(spacing: 10) {
                        Button(l10n.tr("onboarding.grant")) { permissions.requestInOrder(kinds) }
                            .disabled(requesting)
                        Button(l10n.tr("onboarding.open_settings")) {
                            let missing = kinds.first { permissions.state($0) != .granted } ?? kinds[0]
                            permissions.openSystemSettings(missing)
                        }
                        .buttonStyle(.link)
                    }
                }
            }
        }
    }

    private var footer: some View {
        HStack(alignment: .center, spacing: 12) {
            Text(l10n.format("onboarding.footer.shortcut", hotKeyName))
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            Spacer()
            if !settings.isAISkipped && !flow.isPermissionsOnlyReturn {
                Button(l10n.tr("onboarding.footer.continue_anyway")) {
                    flow.continueAnyway()
                }
                .buttonStyle(.borderless)
                .disabled(!flow.canContinueAnyway)
            }
            Button(action: {
                flow.start()
            }) {
                Text(l10n.tr("onboarding.footer.start")).frame(minWidth: 64)
            }
            .buttonStyle(.borderedProminent)
            .tint(Color.uiAccent)
            .controlSize(.large)
            .keyboardShortcut(.defaultAction)
            .disabled(!flow.canStart)
        }
    }
}

/// The onboarding content's ideal height, so the window can fit it.
private struct OnboardingHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// One numbered checklist row with a live status icon.
private struct OnboardingStep<Detail: View>: View {
    let number: Int
    let title: String
    var optional = false
    let state: PermissionState
    let isBusy: Bool
    @ViewBuilder let detail: () -> Detail
    @ObservedObject private var l10n = AppLocalization.shared

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                if isBusy {
                    ProgressView().controlSize(.small)
                } else if state == .granted {
                    UIStateIcon(state: .granted)
                } else {
                    Text("\(number)")
                        .font(.system(size: 12, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 20, height: 20)
                        .overlay(Circle().strokeBorder(Color.secondary.opacity(0.5), lineWidth: 1))
                }
            }
            .frame(width: 22, height: 20)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text(title).font(.system(size: 13.5, weight: .semibold))
                    if optional {
                        Text(l10n.tr("onboarding.optional")).font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }
                detail()
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 14)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(l10n.format("onboarding.step.a11y", String(number), title, l10n.tr(state == .granted ? "onboarding.step.done" : "onboarding.step.not_done")))
    }
}
