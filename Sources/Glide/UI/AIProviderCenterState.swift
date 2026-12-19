import Combine
import Foundation
import GlideCore

/// Pending exit/navigation target awaiting confirmation when an AI provider draft has unsaved changes.
enum AIProviderDiscardAction: Equatable {
    case closeWindow
    case switchSection(SettingsSection)
    case navigateAI(SettingsAITarget)
    case backToHub
}

/// Visual status summary for a single provider row in the hub or five-path catalog.
struct AIProviderRowStatus: Equatable {
    let badgeText: String
    let detailText: String
    let tone: SettingsBadgeTone
    let actionTitle: String
    let actionProminent: Bool
}

/// Coordinates the AI Settings hub, five-path catalog, working in-memory draft, and discard confirmation.
/// Owned by `SettingsWindowController` (or `SettingsView` in isolated previews) so window close, section
/// switching, and bar re-entry share a single guard without premature writes to `AppSettings`.
@MainActor
final class AIProviderCenterState: ObservableObject {
    let liveSettings: AppSettings
    let keys: APIKeyStore
    let claude: UIClaudeStatusModel
    let providerState: UIProviderSetupState
    private let codexStatusProvider: @MainActor () -> CodexAccountStatus?
    private let codexInstalledProvider: @MainActor () -> Bool

    @Published private(set) var draftSettings: AppSettings
    @Published private(set) var inspectedProviderID: String?
    @Published var isCatalogExpanded: Bool
    @Published var focusedPath: ProviderCatalogPath?
    @Published var pendingDiscardAction: AIProviderDiscardAction?
    @Published var saveError: String?
    @Published private(set) var codexStatus: CodexAccountStatus?
    @Published private(set) var revision: UInt64 = 0

    var onCloseWindow: (() -> Void)?
    var onSwitchSection: ((SettingsSection) -> Void)?

    private var subscriptions: Set<AnyCancellable> = []
    private var isInternalSync = false

    init(
        liveSettings: AppSettings,
        keys: APIKeyStore,
        claude: UIClaudeStatusModel,
        providerState: UIProviderSetupState? = nil,
        codexStatusProvider: (@MainActor () -> CodexAccountStatus?)? = nil,
        codexInstalledProvider: (@MainActor () -> Bool)? = nil
    ) {
        let resolvedProviderState = providerState ?? UIProviderSetupState()
        let resolvedCodexStatus = codexStatusProvider ?? { CodexAccountTracker.shared.snapshot.status }
        let resolvedCodexInstalled = codexInstalledProvider ?? { AppSettings.codexLooksInstalled() }

        self.liveSettings = liveSettings
        self.keys = keys
        self.claude = claude
        self.providerState = resolvedProviderState
        self.codexStatusProvider = resolvedCodexStatus
        self.codexInstalledProvider = resolvedCodexInstalled
        self.draftSettings = AppSettings.makeInMemoryDraft(copying: liveSettings)
        self.isCatalogExpanded = !liveSettings.isAIActivated
        self.codexStatus = resolvedCodexStatus()

        observeChanges()
    }

    private func observeChanges() {
        // Keep `inspectedProviderID` aligned if an embedded view (such as `codexAuthRow` -> OpenAI API)
        // switches provider on `draftSettings`.
        draftSettings.$model
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                if !self.isInternalSync,
                   let current = self.inspectedProviderID,
                   self.draftSettings.providerID != current {
                    let nextID = self.draftSettings.providerID
                    self.inspectedProviderID = nextID
                    self.saveError = nil
                    if let preset = ModelPreset.preset(id: nextID), self.providerState.presetID != preset.id {
                        self.providerState.reset(for: preset, settings: self.draftSettings)
                    }
                }
                self.revision &+= 1
            }
            .store(in: &subscriptions)

        Publishers.MergeMany(
            draftSettings.$providerBaseURLs.map { _ in () }.eraseToAnyPublisher(),
            draftSettings.$providerImageModes.map { _ in () }.eraseToAnyPublisher(),
            draftSettings.$effort.map { _ in () }.eraseToAnyPublisher(),
            draftSettings.$codexEfforts.map { _ in () }.eraseToAnyPublisher(),
            draftSettings.$claudePath.map { _ in () }.eraseToAnyPublisher(),
            providerState.$keyDraft.map { _ in () }.eraseToAnyPublisher(),
            providerState.$baseURLDraft.map { _ in () }.eraseToAnyPublisher(),
            providerState.$customModel.map { _ in () }.eraseToAnyPublisher(),
            providerState.$testing.map { _ in () }.eraseToAnyPublisher(),
            providerState.$refreshing.map { _ in () }.eraseToAnyPublisher(),
            keys.$revision.map { _ in () }.eraseToAnyPublisher(),
            claude.$status.map { _ in () }.eraseToAnyPublisher(),
            claude.$isChecking.map { _ in () }.eraseToAnyPublisher()
        )
        .receive(on: DispatchQueue.main)
        .sink { [weak self] in
            self?.revision &+= 1
        }
        .store(in: &subscriptions)

        Publishers.MergeMany(
            liveSettings.$model.map { _ in () }.eraseToAnyPublisher(),
            liveSettings.$aiActivationState.map { _ in () }.eraseToAnyPublisher(),
            liveSettings.$providerBaseURLs.map { _ in () }.eraseToAnyPublisher(),
            liveSettings.$providerImageModes.map { _ in () }.eraseToAnyPublisher(),
            liveSettings.$providerModels.map { _ in () }.eraseToAnyPublisher(),
            liveSettings.$effort.map { _ in () }.eraseToAnyPublisher(),
            liveSettings.$codexEfforts.map { _ in () }.eraseToAnyPublisher(),
            liveSettings.$claudePath.map { _ in () }.eraseToAnyPublisher()
        )
        .receive(on: DispatchQueue.main)
        .sink { [weak self] in
            guard let self else { return }
            if !self.hasUnsavedChanges {
                self.syncDraftFromLiveSettings(preservingInspectedProvider: true)
            }
            self.revision &+= 1
        }
        .store(in: &subscriptions)

        NotificationCenter.default.publisher(for: CodexAccountTracker.didChange)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.refreshCodexStatus()
            }
            .store(in: &subscriptions)
    }

    func refreshCodexStatus() {
        codexStatus = codexStatusProvider()
        revision &+= 1
    }

    // MARK: - Catalog & Connections Lists

    var activeEntry: ProviderCatalogEntry? {
        guard liveSettings.isAIActivated else { return nil }
        return ProviderCatalog.entry(id: liveSettings.providerID)
    }

    /// Configured or previously seen connections other than the currently active one, built purely from
    /// local state (never probing servers or spawning CLI processes).
    var otherConnectionEntries: [ProviderCatalogEntry] {
        let activeID = liveSettings.isAIActivated ? liveSettings.providerID : nil
        let claudeReady = claude.isReady
        let codexInstalled = codexInstalledProvider()
        return ProviderCatalog.entries.filter { entry in
            guard entry.id != activeID else { return false }
            return liveSettings.hasLocalConnectionEvidence(
                for: entry.id,
                keys: keys,
                claudeReady: claudeReady,
                codexInstalled: codexInstalled
            )
        }
    }

    func rowStatus(for entry: ProviderCatalogEntry) -> AIProviderRowStatus {
        let isActive = liveSettings.isAIActivated && liveSettings.providerID == entry.id
        let configureTitle = L10n.tr("provider.center.action.configure")

        if entry.isClaude {
            let modelTitle = ModelChoice.named(
                isActive ? liveSettings.model : (liveSettings.providerModels[AppSettings.claudeProviderID] ?? "sonnet")
            ).displayName
            if let status = claude.status {
                if !status.isInstalled {
                    return AIProviderRowStatus(
                        badgeText: L10n.tr("settings.claude.not_installed"),
                        detailText: "\(modelTitle) · \(entry.localizedSummary)",
                        tone: .warning,
                        actionTitle: configureTitle,
                        actionProminent: isActive
                    )
                }
                if !status.loggedIn {
                    return AIProviderRowStatus(
                        badgeText: L10n.tr("settings.claude.not_signed_in"),
                        detailText: "\(modelTitle) · \(entry.localizedSummary)",
                        tone: .warning,
                        actionTitle: configureTitle,
                        actionProminent: isActive
                    )
                }
                return AIProviderRowStatus(
                    badgeText: L10n.tr(isActive ? "provider.status.active" : "provider.status.ready"),
                    detailText: "\(modelTitle) · \(entry.localizedSummary)",
                    tone: .positive,
                    actionTitle: configureTitle,
                    actionProminent: isActive
                )
            }
            if isActive {
                return AIProviderRowStatus(
                    badgeText: L10n.tr("provider.status.active"),
                    detailText: "\(modelTitle) · \(entry.localizedSummary)",
                    tone: .accent,
                    actionTitle: configureTitle,
                    actionProminent: true
                )
            }
            let usedBefore = liveSettings.providerModels[AppSettings.claudeProviderID] != nil
            return AIProviderRowStatus(
                badgeText: L10n.tr(usedBefore ? "provider.status.used_unchecked" : "provider.status.not_checked"),
                detailText: entry.localizedSummary,
                tone: .neutral,
                actionTitle: configureTitle,
                actionProminent: false
            )
        }

        guard let preset = entry.preset else {
            return AIProviderRowStatus(
                badgeText: L10n.tr("provider.status.not_configured"),
                detailText: entry.localizedSummary,
                tone: .neutral,
                actionTitle: configureTitle,
                actionProminent: false
            )
        }

        let currentModelName = isActive ? ModelChoice.apiModel(for: liveSettings.model) : liveSettings.lastModel(for: preset)
        let modelDetail = currentModelName.isEmpty
            ? entry.localizedSummary
            : "\(ModelChoice.shortName(model: currentModelName, preset: preset)) · \(entry.localizedSummary)"

        if preset.backend == .codex {
            if let codexStatus {
                let display = CodexAccountDisplay.status(codexStatus)
                if codexStatus == .chatGPT {
                    return AIProviderRowStatus(
                        badgeText: L10n.tr(isActive ? "provider.status.active" : "codex.status.chatgpt"),
                        detailText: modelDetail,
                        tone: .positive,
                        actionTitle: configureTitle,
                        actionProminent: isActive
                    )
                }
                return AIProviderRowStatus(
                    badgeText: display.title,
                    detailText: modelDetail,
                    tone: .warning,
                    actionTitle: configureTitle,
                    actionProminent: true
                )
            }
            if codexInstalledProvider() {
                return AIProviderRowStatus(
                    badgeText: L10n.tr("codex.status.check"),
                    detailText: modelDetail,
                    tone: isActive ? .warning : .neutral,
                    actionTitle: configureTitle,
                    actionProminent: isActive
                )
            }
            let usedBefore = liveSettings.hasUsed(preset)
            return AIProviderRowStatus(
                badgeText: L10n.tr(usedBefore ? "provider.status.used_unchecked" : "provider.status.not_configured"),
                detailText: modelDetail,
                tone: .neutral,
                actionTitle: configureTitle,
                actionProminent: isActive
            )
        }

        if preset.backend == .openCode {
            return AIProviderRowStatus(
                badgeText: L10n.tr(isActive ? "provider.status.active" : (liveSettings.hasUsed(preset) ? "provider.status.used_unchecked" : "provider.status.not_checked")),
                detailText: modelDetail,
                tone: isActive ? .accent : .neutral,
                actionTitle: configureTitle,
                actionProminent: isActive
            )
        }

        if preset.isLocal {
            let hasCustomURL = !(liveSettings.providerBaseURLs[preset.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let hasModel = !currentModelName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            if isActive {
                return AIProviderRowStatus(
                    badgeText: L10n.tr(hasModel ? "provider.status.active" : "provider.status.needs_model"),
                    detailText: modelDetail,
                    tone: hasModel ? .positive : .warning,
                    actionTitle: configureTitle,
                    actionProminent: true
                )
            }
            if liveSettings.hasUsed(preset) && !hasCustomURL {
                return AIProviderRowStatus(
                    badgeText: L10n.tr("provider.status.used_unchecked"),
                    detailText: modelDetail,
                    tone: .neutral,
                    actionTitle: configureTitle,
                    actionProminent: false
                )
            }
            return AIProviderRowStatus(
                badgeText: L10n.tr(hasCustomURL && hasModel ? "provider.status.configured" : "provider.status.local"),
                detailText: modelDetail,
                tone: (hasCustomURL && hasModel) ? .positive : .neutral,
                actionTitle: configureTitle,
                actionProminent: false
            )
        }

        // API key and custom server presets.
        let address = liveSettings.keyAddress(for: preset)
        let keyStatus = preset.usesSavedKey ? keys.status(for: preset.id, address: address) : .absent
        let needsURL = liveSettings.needsBaseURL(preset)
        let requiresKey = liveSettings.requiresAPIKey(preset)
        let hasModel = !currentModelName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        if keyStatus == .unreadable || isOtherAddress(keyStatus) {
            return AIProviderRowStatus(
                badgeText: L10n.tr("provider.status.key_attention"),
                detailText: modelDetail,
                tone: .warning,
                actionTitle: configureTitle,
                actionProminent: true
            )
        }
        if needsURL {
            return AIProviderRowStatus(
                badgeText: L10n.tr("provider.status.needs_url"),
                detailText: modelDetail,
                tone: isActive ? .warning : .neutral,
                actionTitle: configureTitle,
                actionProminent: isActive
            )
        }
        if requiresKey && keyStatus == .absent {
            return AIProviderRowStatus(
                badgeText: L10n.tr("provider.status.needs_key"),
                detailText: modelDetail,
                tone: isActive ? .warning : .neutral,
                actionTitle: configureTitle,
                actionProminent: isActive
            )
        }
        if !hasModel {
            return AIProviderRowStatus(
                badgeText: L10n.tr("provider.status.needs_model"),
                detailText: modelDetail,
                tone: .warning,
                actionTitle: configureTitle,
                actionProminent: isActive
            )
        }
        if isActive {
            return AIProviderRowStatus(
                badgeText: L10n.tr("provider.status.active"),
                detailText: modelDetail,
                tone: .positive,
                actionTitle: configureTitle,
                actionProminent: true
            )
        }
        if keyStatus == .present || keyStatus == .environment || (!requiresKey && liveSettings.hasUsed(preset)) {
            return AIProviderRowStatus(
                badgeText: L10n.tr("provider.status.configured"),
                detailText: modelDetail,
                tone: .positive,
                actionTitle: configureTitle,
                actionProminent: false
            )
        }
        return AIProviderRowStatus(
            badgeText: L10n.tr(liveSettings.hasUsed(preset) ? "provider.status.used_unchecked" : "provider.status.not_configured"),
            detailText: modelDetail,
            tone: .neutral,
            actionTitle: configureTitle,
            actionProminent: false
        )
    }

    private func isOtherAddress(_ status: APIKeyStatus) -> Bool {
        if case .otherAddress = status { return true }
        return false
    }

    // MARK: - Draft State

    var hasUnsavedChanges: Bool {
        guard let id = inspectedProviderID else { return false }
        if !providerState.keyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
        if !providerState.customModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }

        if id == AppSettings.claudeProviderID {
            let liveClaudeModel = liveSettings.apiPreset == nil
                ? liveSettings.model
                : (liveSettings.providerModels[AppSettings.claudeProviderID] ?? "sonnet")
            if draftSettings.model != liveClaudeModel { return true }
            if draftSettings.effort != liveSettings.effort { return true }
            if draftSettings.claudePath != liveSettings.claudePath { return true }
            return false
        }

        guard let preset = ModelPreset.preset(id: id) else { return false }
        let liveModelName = liveSettings.apiPreset?.id == id
            ? ModelChoice.apiModel(for: liveSettings.model)
            : liveSettings.lastModel(for: preset)
        let draftModelName = draftSettings.apiPreset?.id == id
            ? ModelChoice.apiModel(for: draftSettings.model)
            : draftSettings.lastModel(for: preset)
        if draftModelName != liveModelName { return true }

        let liveURL = liveSettings.providerBaseURLs[id] ?? ""
        let draftURL = draftSettings.providerBaseURLs[id] ?? ""
        let typedURL = providerState.baseURLDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if draftURL != liveURL || typedURL != liveURL { return true }

        if draftSettings.imageMode(for: preset) != liveSettings.imageMode(for: preset) { return true }

        if preset.backend == .codex {
            let liveFullID = ModelChoice.apiID(preset: preset, model: liveModelName)
            let draftFullID = ModelChoice.apiID(preset: preset, model: draftModelName)
            if draftSettings.reasoningEffort(for: draftFullID) != liveSettings.reasoningEffort(for: liveFullID) {
                return true
            }
        }
        return false
    }

    var isInspectingActiveProvider: Bool {
        guard let id = inspectedProviderID else { return false }
        return liveSettings.isAIActivated && liveSettings.providerID == id
    }

    var inspectedEntry: ProviderCatalogEntry? {
        inspectedProviderID.flatMap { ProviderCatalog.entry(id: $0) }
    }

    var inspectedDraftModelName: String {
        guard let id = inspectedProviderID else { return "" }
        if id == AppSettings.claudeProviderID {
            return ModelChoice.named(draftSettings.model).displayName
        }
        guard let preset = ModelPreset.preset(id: id) else { return "" }
        let raw = draftSettings.apiPreset?.id == id
            ? ModelChoice.apiModel(for: draftSettings.model)
            : draftSettings.lastModel(for: preset)
        return raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var inspectedImageSupport: AIImageSupportSummary? {
        guard let id = inspectedProviderID else { return nil }
        if id == AppSettings.claudeProviderID {
            return AIImageSupportSummary.evaluate(providerID: id, modelName: draftSettings.model, imageModeRaw: "automatic")
        }
        guard let preset = ModelPreset.preset(id: id) else { return nil }
        return AIImageSupportSummary.evaluate(
            providerID: id,
            modelName: inspectedDraftModelName,
            imageModeRaw: draftSettings.imageMode(for: preset).rawValue
        )
    }

    var hasValidDraftBaseURL: Bool {
        guard let id = inspectedProviderID, let preset = ModelPreset.preset(id: id), preset.allowsCustomBaseURL else {
            return true
        }
        let typed = providerState.baseURLDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        return typed.isEmpty || AppSettings.parseBaseURL(typed) != nil
    }

    var canActivateInspectedProvider: Bool {
        guard let id = inspectedProviderID else { return false }
        guard hasValidDraftBaseURL else { return false }
        if id == AppSettings.claudeProviderID {
            return claude.isReady
        }
        let candidate = draftSettingsForActivationCheck(providerID: id)
        return SettingsAISectionView.canExplicitlyActivate(
            settings: candidate,
            keys: keys,
            claudeReady: claude.isReady,
            codexStatus: codexStatus
        )
    }

    private func draftSettingsForActivationCheck(providerID: String) -> AppSettings {
        guard let preset = ModelPreset.preset(id: providerID), preset.allowsCustomBaseURL else {
            return draftSettings
        }
        let typed = providerState.baseURLDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (draftSettings.providerBaseURLs[providerID] ?? "") != typed else {
            return draftSettings
        }
        let copy = AppSettings.makeInMemoryDraft(copying: draftSettings)
        _ = copy.setBaseURL(typed, for: preset)
        return copy
    }

    private func activationBlockerMessage() -> String? {
        guard let id = inspectedProviderID else { return nil }
        if !hasValidDraftBaseURL {
            return L10n.tr("provider.ui.base_url_error")
        }
        if id == AppSettings.claudeProviderID {
            if let status = claude.status, !status.isInstalled {
                return L10n.tr("app.hint.claude_missing")
            }
            return L10n.tr("app.hint.claude_signed_out")
        }
        let candidate = draftSettingsForActivationCheck(providerID: id)
        if let problem = candidate.setupProblem(forModel: candidate.model, keys: keys) {
            return problem
        }
        if let preset = ModelPreset.preset(id: id), preset.backend == .codex, codexStatus != .chatGPT {
            return codexStatus.map { CodexAccountDisplay.status($0).title } ?? L10n.tr("codex.status.not_checked")
        }
        return nil
    }

    // MARK: - Inspection & Navigation

    func setDraftClaudeModel(_ model: String) {
        guard inspectedProviderID == AppSettings.claudeProviderID else { return }
        if draftSettings.model != model {
            draftSettings.model = model
            revision &+= 1
        }
    }

    func setDraftClaudePath(_ path: String) {
        guard inspectedProviderID == AppSettings.claudeProviderID else { return }
        if draftSettings.claudePath != path {
            draftSettings.claudePath = path
            revision &+= 1
        }
    }

    func setDraftEffort(_ level: String) {
        guard inspectedProviderID != nil else { return }
        if draftSettings.selectedEffort != level {
            draftSettings.selectedEffort = level
            revision &+= 1
        }
    }

    func inspectProvider(_ id: String) {
        guard ProviderCatalog.entry(id: id) != nil else { return }
        if inspectedProviderID == id { return }
        if hasUnsavedChanges {
            pendingDiscardAction = .navigateAI(.provider(id))
            return
        }
        applyInspectProvider(id)
    }

    private func applyInspectProvider(_ id: String) {
        saveError = nil
        syncDraftFromLiveSettings(preservingInspectedProvider: false)
        isInternalSync = true
        defer { isInternalSync = false }

        inspectedProviderID = id
        if id == AppSettings.claudeProviderID {
            draftSettings.selectProvider(AppSettings.claudeProviderID)
            if liveSettings.apiPreset == nil {
                draftSettings.model = liveSettings.model
            }
            providerState.cancelPendingOperations()
        } else if let preset = ModelPreset.preset(id: id) {
            draftSettings.selectProvider(id)
            if liveSettings.apiPreset?.id == id {
                draftSettings.model = liveSettings.model
            }
            providerState.reset(for: preset, settings: draftSettings)
        }
        revision &+= 1
    }

    func requestBackToHub() {
        if hasUnsavedChanges {
            pendingDiscardAction = .backToHub
            return
        }
        discardToHub()
    }

    func requestNavigation(to target: SettingsAITarget) {
        if case let .provider(id) = target, inspectedProviderID == id {
            saveError = nil
            return
        }
        if hasUnsavedChanges {
            pendingDiscardAction = .navigateAI(target)
            return
        }
        applyNavigation(target)
    }

    @discardableResult
    func requestSectionSwitch(to section: SettingsSection, currentlyInAI: Bool, onProceed: (SettingsSection) -> Void) -> Bool {
        if currentlyInAI && section != .ai && hasUnsavedChanges {
            pendingDiscardAction = .switchSection(section)
            return false
        }
        if currentlyInAI && section != .ai {
            discardDraft(keepInspected: false)
        }
        onProceed(section)
        return true
    }

    @discardableResult
    func requestWindowClose(onClose: () -> Void) -> Bool {
        if hasUnsavedChanges {
            pendingDiscardAction = .closeWindow
            return false
        }
        cleanupOnWindowClose()
        onClose()
        return true
    }

    func requestDiscard(_ action: AIProviderDiscardAction) {
        pendingDiscardAction = action
    }

    func confirmDiscard() {
        guard let action = pendingDiscardAction else { return }
        pendingDiscardAction = nil
        switch action {
        case .closeWindow:
            cleanupOnWindowClose()
            onCloseWindow?()
        case .switchSection(let section):
            discardDraft(keepInspected: false)
            onSwitchSection?(section)
        case .navigateAI(let target):
            discardDraft(keepInspected: false)
            applyNavigation(target)
        case .backToHub:
            discardToHub()
        }
    }

    func cancelDiscard() {
        pendingDiscardAction = nil
    }

    func cleanupOnWindowClose() {
        pendingDiscardAction = nil
        discardDraft(keepInspected: false)
    }

    func focusCatalogPath(_ path: ProviderCatalogPath) {
        isCatalogExpanded = true
        focusedPath = path
    }

    private func applyNavigation(_ target: SettingsAITarget) {
        switch target {
        case .overview:
            discardToHub()
        case .catalog:
            discardToHub()
            isCatalogExpanded = true
            focusedPath = nil
        case .connections:
            discardToHub()
            isCatalogExpanded = false
            focusedPath = nil
        case .provider(let id):
            applyInspectProvider(id)
        }
    }

    private func discardToHub() {
        discardDraft(keepInspected: false)
        focusedPath = nil
    }

    private func discardDraft(keepInspected: Bool) {
        saveError = nil
        providerState.cancelPendingOperations()
        syncDraftFromLiveSettings(preservingInspectedProvider: keepInspected)
        if !keepInspected {
            inspectedProviderID = nil
        } else if let id = inspectedProviderID, let preset = ModelPreset.preset(id: id) {
            providerState.reset(for: preset, settings: draftSettings)
        }
        revision &+= 1
    }

    private func syncDraftFromLiveSettings(preservingInspectedProvider: Bool) {
        isInternalSync = true
        defer { isInternalSync = false }

        let targetID = preservingInspectedProvider ? inspectedProviderID : nil
        draftSettings = AppSettings.makeInMemoryDraft(copying: liveSettings)
        if let targetID {
            draftSettings.selectProvider(targetID)
            if liveSettings.providerID == targetID {
                draftSettings.model = liveSettings.model
            }
        }
        observeDraftChangesAfterRebuild()
    }

    private func observeDraftChangesAfterRebuild() {
        // Rebind draft-specific subscriptions to the newly replaced `draftSettings` instance.
        subscriptions.removeAll()
        observeChanges()
    }

    // MARK: - Save & Activate

    /// Saves changed configuration fields for the inspected provider without activating or switching the live model.
    @discardableResult
    func saveConfiguration() -> Bool {
        guard let id = inspectedProviderID else { return false }
        guard !liveSettings.isConnectionInUse(id) else {
            saveError = L10n.tr("provider.key.in_use")
            return false
        }
        saveError = nil
        guard commitCustomModelIfNeeded() else { return false }
        guard hasValidDraftBaseURL else {
            saveError = L10n.tr("provider.ui.base_url_error")
            return false
        }
        guard commitChangedFields(for: id, activating: false) else { return false }
        syncDraftFromLiveSettings(preservingInspectedProvider: true)
        if let preset = ModelPreset.preset(id: id) {
            providerState.reset(for: preset, settings: draftSettings)
        }
        saveError = nil
        revision &+= 1
        return true
    }

    /// Saves changed fields and activates the inspected provider's model.
    @discardableResult
    func saveAndActivate() -> Bool {
        guard let id = inspectedProviderID else { return false }
        guard !liveSettings.isConnectionInUse(liveSettings.providerID),
              !liveSettings.isConnectionInUse(id) else {
            saveError = L10n.tr("provider.key.in_use")
            return false
        }
        saveError = nil
        guard commitCustomModelIfNeeded() else { return false }
        syncDraftBaseURLIfValid(for: id)
        guard canActivateInspectedProvider else {
            saveError = activationBlockerMessage()
            return false
        }
        guard commitChangedFields(for: id, activating: true) else { return false }
        syncDraftFromLiveSettings(preservingInspectedProvider: true)
        if let preset = ModelPreset.preset(id: id) {
            providerState.reset(for: preset, settings: draftSettings)
        }
        saveError = nil
        revision &+= 1
        return true
    }

    private func syncDraftBaseURLIfValid(for id: String) {
        guard let preset = ModelPreset.preset(id: id), preset.allowsCustomBaseURL, hasValidDraftBaseURL else {
            return
        }
        let typedURL = providerState.baseURLDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        _ = draftSettings.setBaseURL(typedURL, for: preset)
    }

    private func commitCustomModelIfNeeded() -> Bool {
        let typedCustom = providerState.customModel.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typedCustom.isEmpty, let id = inspectedProviderID else { return true }
        if id == AppSettings.claudeProviderID {
            draftSettings.model = typedCustom
        } else if let preset = ModelPreset.preset(id: id) {
            draftSettings.model = ModelChoice.apiID(preset: preset, model: typedCustom)
        }
        providerState.customModel = ""
        return true
    }

    private func commitChangedFields(for id: String, activating: Bool) -> Bool {
        if id == AppSettings.claudeProviderID {
            if draftSettings.effort != liveSettings.effort {
                liveSettings.effort = draftSettings.effort
            }
            if draftSettings.claudePath != liveSettings.claudePath {
                liveSettings.claudePath = draftSettings.claudePath
            }
            if activating {
                liveSettings.activateAI(model: draftSettings.model)
            } else {
                liveSettings.setRememberedModel(draftSettings.model, for: AppSettings.claudeProviderID)
            }
            return true
        }

        guard let preset = ModelPreset.preset(id: id) else { return false }
        let typedURL = providerState.baseURLDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if preset.allowsCustomBaseURL {
            guard liveSettings.setBaseURL(typedURL, for: preset) else {
                saveError = L10n.tr("provider.key.in_use")
                return false
            }
        }
        let draftMode = draftSettings.imageMode(for: preset)
        if liveSettings.imageMode(for: preset) != draftMode {
            liveSettings.setImageMode(draftMode, for: preset)
        }
        let draftModelName = ModelChoice.apiModel(for: draftSettings.model)
        let fullModelID = ModelChoice.apiID(preset: preset, model: draftModelName)
        if preset.backend == .codex {
            let level = draftSettings.reasoningEffort(for: fullModelID)
            if !level.isEmpty && liveSettings.reasoningEffort(for: fullModelID) != level {
                liveSettings.setReasoningEffort(level, for: fullModelID)
            }
        }
        if activating {
            liveSettings.activateAI(model: fullModelID)
        } else {
            liveSettings.setRememberedModel(draftModelName, for: id)
        }
        return true
    }
}
