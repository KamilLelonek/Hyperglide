import SwiftUI
import GlideCore

/// Transient state of the provider editor (drafts, the model list, the last connection test). Owned by
/// the window that shows the editor and reset whenever the user picks another provider, so a result or a
/// half-typed key never carries over to the next provider.
@MainActor
final class UIProviderSetupState: ObservableObject {
    typealias ConnectionTester = @Sendable (HTTPModelConfig) async -> ModelConnectionTest
    typealias ModelsLister = @Sendable (HTTPModelConfig, URL?) async throws -> [String]

    @Published private(set) var presetID = ""
    @Published var keyDraft = ""
    /// The outcome of the last attempt to save, remove or re-address the key.
    @Published var keyChange: APIKeyChange?
    /// The address being typed wasn't stored: a running task uses the provider.
    @Published var addressIsLocked = false
    @Published var baseURLDraft = ""
    @Published var customModel = ""
    @Published private(set) var fetchedModels: [String] = []
    @Published private(set) var refreshing = false
    @Published private(set) var listError: String?
    @Published private(set) var testing = false
    @Published private(set) var testResult: ModelConnectionTest?
    @Published private(set) var testModel: String?

    private let testConnection: ConnectionTester
    private let listProviderModels: ModelsLister
    private var testGeneration: UInt64 = 0
    private var testTask: Task<Void, Never>?
    private var refreshGeneration: UInt64 = 0
    private var refreshTask: Task<Void, Never>?

    init(testConnection: @escaping ConnectionTester = { config in
        config.backend == .openCode
            ? await OpenCodeSession.testConnection(config)
            : await HTTPModelSession.testConnection(config)
    },
    listProviderModels: @escaping ModelsLister = { config, modelsURL in
        config.backend == .openCode
            ? try await OpenCodeCLI.listModels()
            : try await HTTPModelSession.listModels(config, modelsURL: modelsURL)
    }) {
        self.testConnection = testConnection
        self.listProviderModels = listProviderModels
    }

    /// Starts over for `preset` (drafts cleared, the saved base URL loaded).
    func reset(for preset: ModelPreset, settings: AppSettings) {
        testTask?.cancel()
        testTask = nil
        testGeneration &+= 1
        refreshTask?.cancel()
        refreshTask = nil
        refreshGeneration &+= 1
        presetID = preset.id
        keyDraft = ""
        keyChange = nil
        addressIsLocked = false
        baseURLDraft = settings.providerBaseURLs[preset.id] ?? ""
        customModel = ""
        fetchedModels = []
        refreshing = false
        listError = nil
        testing = false
        testResult = nil
        testModel = nil
    }

    /// Cancels in-flight connection tests and model-list requests and clears secret/custom-model input drafts.
    func cancelPendingOperations() {
        testTask?.cancel()
        testTask = nil
        testGeneration &+= 1
        refreshTask?.cancel()
        refreshTask = nil
        refreshGeneration &+= 1
        keyDraft = ""
        keyChange = nil
        addressIsLocked = false
        customModel = ""
        refreshing = false
        testing = false
    }

    /// Sends a one-word request with `config` and shows the latency or the exact error.
    func test(_ config: HTTPModelConfig) {
        testTask?.cancel()
        testGeneration &+= 1
        let generation = testGeneration
        let id = presetID
        let model = Self.normalizedModel(config.model)
        testing = true
        testResult = nil
        testModel = model
        let runTest = testConnection
        testTask = Task { @MainActor [weak self] in
            let outcome = await runTest(config)
            guard let self, !Task.isCancelled, self.presetID == id, self.testGeneration == generation,
                  self.testModel == model else { return }
            self.testing = false
            self.testResult = outcome
        }
    }

    func clearTestResult() {
        testTask?.cancel()
        testTask = nil
        testGeneration &+= 1
        testing = false
        testResult = nil
        testModel = nil
    }

    /// Another address or key: neither the model list nor the test says anything about it.
    func connectionChanged() {
        clearTestResult()
        refreshTask?.cancel()
        refreshTask = nil
        refreshGeneration &+= 1
        refreshing = false
        fetchedModels = []
        listError = nil
    }

    /// The list couldn't be asked for.
    func showListError(_ message: String) {
        refreshTask?.cancel()
        refreshGeneration &+= 1
        refreshing = false
        listError = message
    }

    func clearTestResultIfModelChanged(_ model: String) {
        let normalized = Self.normalizedModel(model)
        guard let activeModel = testModel, activeModel != normalized else { return }
        clearTestResult()
    }

    func testResult(for model: String) -> ModelConnectionTest? {
        testModel == Self.normalizedModel(model) ? testResult : nil
    }

    func isTesting(model: String) -> Bool {
        testing && testModel == Self.normalizedModel(model)
    }

    private static func normalizedModel(_ model: String) -> String {
        model.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Fetches the provider's model list; `onLoaded` gets the names (only if the provider didn't change).
    func refreshModels(_ config: HTTPModelConfig, modelsURL: URL?, onLoaded: @escaping ([String]) -> Void = { _ in }) {
        refreshTask?.cancel()
        refreshGeneration &+= 1
        let generation = refreshGeneration
        let id = presetID
        refreshing = true
        listError = nil
        let fetchModels = listProviderModels
        refreshTask = Task { @MainActor [weak self] in
            do {
                let names = try await fetchModels(config, modelsURL)
                guard let self, !Task.isCancelled, self.presetID == id, self.refreshGeneration == generation else { return }
                self.fetchedModels = names
                self.listError = names.isEmpty ? "\(config.providerName) listed no models. Type the model name instead." : nil
                self.refreshing = false
                onLoaded(names)
            } catch {
                guard let self, !Task.isCancelled, self.presetID == id, self.refreshGeneration == generation else { return }
                self.listError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                self.refreshing = false
            }
        }
    }
}

/// Everything one API provider needs, as form rows: setup note, base URL (when the preset allows one),
/// API key, model (suggested + listed by the provider + any typed name), screenshots, a "Test connection"
/// button and a "Get a key" link. Shared by Settings and onboarding (`compact` leaves out the model list
/// refresh and the screenshot choice). Picking a model sets `settings.model`.
struct UIProviderSetup: View {
    let preset: ModelPreset
    @ObservedObject var settings: AppSettings
    @ObservedObject var keys: APIKeyStore
    @ObservedObject var state: UIProviderSetupState
    var compact = false

    @FocusState private var baseURLFocused: Bool
    @ObservedObject private var l10n = AppLocalization.shared

    var currentModel: String {
        settings.apiPreset?.id == preset.id ? ModelChoice.apiModel(for: settings.model) : settings.lastModel(for: preset)
    }

    var isCodex: Bool { preset.backend == .codex }
    private var keyStatus: APIKeyStatus {
        preset.usesSavedKey ? keys.status(for: preset.id, address: settings.keyAddress(for: preset)) : .absent
    }
    private var hasKey: Bool { keyStatus == .present || keyStatus == .environment }
    private var requiresKey: Bool { settings.requiresAPIKey(preset) }
    /// Local servers take no key, unless their base URL is off the local network (then the server needs
    /// one, so there must be somewhere to enter it) or one is saved, for whatever address (so it can be removed). Codex uses
    /// `codex login` with ChatGPT and never takes an API key. Every other provider gets the field
    /// (optional for custom OpenAI-compatible ones on the local network).
    var showsKeyField: Bool { !isCodex && (!preset.isLocal || requiresKey || keyStatus != .absent) }
    var showsRefreshModels: Bool { !compact || preset.models.isEmpty }

    var body: some View {
        Group {
            if !preset.localizedSetupNote.isEmpty {
                Text(preset.localizedSetupNote)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if preset.allowsCustomBaseURL { baseURLRow }
            if isCodex {
                codexAuthRow
            } else if showsKeyField {
                keyRow
            }
            modelRows
            if !compact { imageRow }
            testRow
        }
        .onChange(of: currentModel) { _, newModel in
            state.clearTestResultIfModelChanged(newModel)
        }
    }

    // MARK: Base URL

    private var baseURLRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            LabeledContent(l10n.tr("provider.ui.base_url")) {
                TextField(l10n.tr("provider.ui.base_url"), text: $state.baseURLDraft,
                          prompt: Text(preset.baseURL.absoluteString))
                    .labelsHidden()
                    .multilineTextAlignment(.leading)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12, design: .monospaced))
                    .focused($baseURLFocused)
                    .onSubmit { commitBaseURL() }
                    .onChange(of: baseURLFocused) { _, focused in if !focused { commitBaseURL() } }
                    // Buttons don't take focus on macOS: save every valid edit, so "Test connection",
                    // "Refresh models" and the agent use what the field shows (the settings observer debounces).
                    .onChange(of: state.baseURLDraft) { _, _ in commitBaseURL() }
                    .onDisappear { commitBaseURL() }
            }
            if let problem = baseURLProblem {
                Text(problem).font(.system(size: 11)).foregroundStyle(.red)
            } else if state.addressIsLocked {
                Text(l10n.tr("provider.key.in_use")).font(.system(size: 11)).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var baseURLProblem: String? {
        let draft = state.baseURLDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !draft.isEmpty, AppSettings.parseBaseURL(draft) == nil else { return nil }
        return L10n.tr("provider.ui.base_url_error")
    }

    /// Saves the draft when it is a valid address (or empty: the preset's own URL). Only for the preset the
    /// state belongs to: after a provider switch the draft holds the next provider's URL. Returns whether the
    /// stored address is the one in the field: if not, nothing is tested, listed or saved for it.
    @discardableResult
    private func commitBaseURL() -> Bool {
        guard state.presetID == preset.id else { return true }
        guard baseURLProblem == nil else { return false }
        let draft = state.baseURLDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard draft != (settings.providerBaseURLs[preset.id] ?? "") else {
            state.addressIsLocked = false
            return true
        }
        let stored = settings.setBaseURL(draft, for: preset)
        state.addressIsLocked = !stored
        if stored {
            state.keyChange = nil
            state.connectionChanged()
        }
        return stored
    }

    // MARK: Key

    private var codexAuthRow: some View {
        let id = preset.id
        let keys = self.keys
        return CodexAccountStatusView(
            compact: compact, helpURL: preset.keyHelpURL,
            onUseOpenAIAPI: { settings.selectProvider(ModelPreset.openai.id) },
            // Without the "Refresh models" row, a failed list and its retry are shown with the account.
            models: CodexModelList(isLoading: state.refreshing, problem: showsRefreshModels ? nil : state.listError,
                                   load: refreshModels),
            isSessionInUse: { keys.isInUse(id) })
    }

    private var keyRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            if preset.backend == .openCode {
                // OpenCode needs no key here: its free models need none, other providers use OpenCode's own sign-in.
                HStack(spacing: 12) {
                    Text(l10n.tr("provider.ui.opencode_no_key"))
                        .foregroundStyle(.secondary)
                    if let url = preset.keyHelpURL {
                        Link(l10n.tr("provider.ui.get_opencode"), destination: url)
                            .foregroundStyle(Color.accentColor)
                    }
                    Spacer(minLength: 0)
                }
                .font(.system(size: 11.5))
            } else {
                APIKeyFieldView(preset: preset, address: settings.keyAddress(for: preset), requiresKey: requiresKey,
                                compact: compact, keys: keys, state: state, commitAddress: { commitBaseURL() },
                                currentAddress: { settings.keyAddress(for: preset) },
                                onChanged: { state.connectionChanged() })
            }
        }
    }

    /// Why the saved key can't be used for the provider's address, when there is one that can't.
    private var keyProblem: String? {
        guard preset.usesSavedKey, !settings.needsBaseURL(preset) else { return nil }
        return APIKeyAccessError(keyStatus, provider: settings.keyProviderName(preset))?.errorDescription
    }

    // MARK: Model

    @ViewBuilder
    private var modelRows: some View {
        Picker(l10n.tr("settings.ai.model"), selection: modelBinding) {
            if currentModel.isEmpty {
                Text(l10n.tr("provider.ui.choose_model")).tag("")
            }
            ForEach(modelOptions, id: \.self) { Text($0).tag($0) }
        }
        // Onboarding keeps the custom model field (OpenRouter's note says to type any id) but leaves out
        // the list refresh for providers that ship suggestions.
        customModelField
        if showsRefreshModels {
            refreshModelsRow
        }
    }

    private var customModelField: some View {
        LabeledContent(l10n.tr("provider.ui.custom_model")) {
            HStack(spacing: 8) {
                TextField(l10n.tr("provider.ui.custom_model"), text: $state.customModel, prompt: Text(l10n.tr("provider.ui.custom_model_placeholder")))
                    .labelsHidden()
                    .multilineTextAlignment(.leading)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(useCustomModel)
                Button(l10n.tr("provider.ui.use"), action: useCustomModel)
                    .disabled(state.customModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }

    private var refreshModelsRow: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Button(l10n.tr(state.refreshing ? "provider.ui.refreshing" : "provider.ui.refresh_models"), action: refreshModels)
                .disabled(state.refreshing || !canList)
                .help(canList ? l10n.format("provider.ui.refresh_help", preset.localizedTitle) : l10n.tr("provider.ui.refresh_disabled_help"))
            modelListStatus
            Spacer(minLength: 0)
        }
        .onAppear(perform: autoRefreshIfLocal)
    }

    @ViewBuilder
    private var modelListStatus: some View {
        if let error = state.listError {
            Text(error)
                .font(.system(size: 11))
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        } else if !state.fetchedModels.isEmpty {
            Text(l10n.format("provider.ui.models_count", String(state.fetchedModels.count), preset.localizedTitle))
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        } else if !canList {
            Text(l10n.tr(settings.needsBaseURL(preset) ? "provider.ui.models_need_url" : "provider.ui.models_need_key"))
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        }
    }

    var modelOptions: [String] {
        var seen = Set<String>()
        return (preset.models + state.fetchedModels + [currentModel]).filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    private var modelBinding: Binding<String> {
        Binding(get: { currentModel },
                set: { selectModel($0) })
    }

    func selectModel(_ name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        settings.model = ModelChoice.apiID(preset: preset, model: trimmed)
        state.clearTestResult()
    }

    func useCustomModel() {
        selectModel(state.customModel)
        state.customModel = ""
    }

    /// Listing works without a key only where the provider's list is public (an explicit models URL) or
    /// doesn't take an API key (local servers, OpenCode, Codex).
    var canList: Bool {
        !settings.needsBaseURL(preset) && keyProblem == nil && (hasKey || !requiresKey || preset.modelsURL != nil)
    }

    func refreshModels() {
        guard commitBaseURL() else { return }
        let apiKey: String
        do {
            apiKey = try settings.requestKey(for: preset, keys: keys)
        } catch {
            return state.showListError((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        }
        guard let config = settings.apiModelConfig(for: ModelChoice.apiID(preset: preset, model: currentModel),
                                             apiKey: apiKey) else { return }
        state.refreshModels(config, modelsURL: preset.modelsURL) { names in
            // A local server with no model chosen yet: take the first one it serves.
            if currentModel.isEmpty, let first = names.first { selectModel(first) }
        }
    }

    /// Local servers are free and fast to ask, so their list loads as soon as they are shown.
    private func autoRefreshIfLocal() {
        guard preset.isLocal, state.fetchedModels.isEmpty, !state.refreshing, state.listError == nil else { return }
        refreshModels()
    }

    // MARK: Screenshots

    private var imageRow: some View {
        Picker(l10n.tr("provider.ui.image_input"), selection: Binding(get: { settings.imageMode(for: preset) },
                                                 set: { settings.setImageMode($0, for: preset) })) {
            ForEach(ProviderImageMode.allCases) { Text($0.displayName).tag($0) }
        }
        .help(preset.isTextOnly(model: currentModel)
              ? l10n.format("provider.ui.image_help_text_only", currentModel)
              : l10n.tr("provider.ui.image_help_auto"))
    }

    // MARK: Test

    private var testRow: some View {
        let isTestingCurrent = state.isTesting(model: currentModel)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Button(l10n.tr(isTestingCurrent ? "provider.ui.testing" : "provider.ui.test_connection"), action: runTest)
                    .disabled(isTestingCurrent || testBlocker != nil)
                if isTestingCurrent {
                    ProgressView().controlSize(.small)
                }
                if let blocker = testBlocker, !isTestingCurrent {
                    Text(blocker).font(.system(size: 11)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            if let result = state.testResult(for: currentModel) {
                Label(result.message, systemImage: result.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .font(.system(size: 11.5))
                    .foregroundStyle(result.ok ? Color.green : Color.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        }
    }

    /// Why the test can't run yet (nothing to test with).
    var testBlocker: String? {
        keyProblem ?? settings.providerSetupProblem(preset, model: currentModel, hasKey: hasKey, includeSettingsLocation: false)
    }

    func runTest() {
        // A key that can't be read or belongs to another address stops here; `testBlocker` says why.
        guard commitBaseURL(), let apiKey = try? settings.requestKey(for: preset, keys: keys) else { return }
        guard let config = settings.apiModelConfig(for: ModelChoice.apiID(preset: preset, model: currentModel),
                                                   apiKey: apiKey) else { return }
        state.test(config)
    }
}

extension AppSettings {
    /// One sentence on where the screen goes with this provider, for Settings and onboarding.
    func privacyNote(for preset: ModelPreset) -> String {
        let url = baseURL(for: preset)
        if preset.backend == .openCode {
            return L10n.tr("provider.privacy.opencode")
        }
        if preset.backend == .codex {
            return L10n.tr("provider.privacy.codex")
        }
        if preset.isLocal, Self.isLoopback(url) {
            return L10n.tr("provider.privacy.local")
        }
        let keyNote = preset.isLocal ? "" : L10n.tr("provider.privacy.keychain_prefix")
        let destination: String
        if needsBaseURL(preset) {
            destination = L10n.tr("provider.privacy.dest.entered")
        } else if preset.isLocal {
            // A local preset pointed at another machine: say where the screen really goes.
            destination = L10n.format("provider.privacy.dest.local_server", preset.localizedTitle, Self.hostDescription(url))
        } else {
            destination = preset.makeConfig(model: lastModel(for: preset), systemPrompt: "", baseURL: url).providerName
        }
        let plainHTTP = url.scheme?.lowercased() == "http" && !Self.isLoopback(url) && !needsBaseURL(preset)
        let transport = plainHTTP ? L10n.tr("provider.privacy.http_transport") : ""
        return L10n.format("provider.privacy.body", keyNote, destination, transport)
    }

    /// `host` or `host:port` of a base URL.
    nonisolated static func hostDescription(_ url: URL) -> String {
        let host = url.host ?? url.absoluteString
        return url.port.map { "\(host):\($0)" } ?? host
    }
}
