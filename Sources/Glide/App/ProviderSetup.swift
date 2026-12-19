import Foundation
import GlideCore

extension ModelPreset {
    /// Whether requests carry a key saved in Glide: not for Codex and OpenCode, which have their own sign-in,
    /// nor for Ollama, which takes none.
    var usesSavedKey: Bool { backend == .anthropicAPI || backend == .openAI }
}

/// What the user can do right away about a key that keeps the selected provider from working.
enum APIKeyRepair: Equatable {
    case enterKey
    case retryRead

    var title: String {
        switch self {
        case .enterKey: return L10n.tr("bar.hint.enter_key")
        case .retryRead: return L10n.tr("bar.hint.retry_key")
        }
    }

    /// Localization key of what the step does, for VoiceOver.
    var hintKey: String {
        switch self {
        case .enterKey: return "bar.hint.choose_ai.a11y_hint"
        case .retryRead: return "bar.hint.retry_key.a11y_hint"
        }
    }
}

/// Provider state shared by Settings, onboarding, the command bar's menu and the setup hint:
/// which API providers are usable right now, and what the selected one still needs.
@MainActor
extension AppSettings {
    /// True when the provider has what it needs locally: a base URL (generic presets) and a key
    /// (unless it takes none). Says nothing about whether the server answers.
    func isProviderUsable(_ preset: ModelPreset, keys: APIKeyStore) -> Bool {
        !needsBaseURL(preset) && (!requiresAPIKey(preset) || keys.hasKey(for: preset.id, address: keyAddress(for: preset)))
    }

    /// What the selected API model still needs, or nil (also nil for Claude Code models).
    func apiSetupProblem(keys: APIKeyStore, menubarHint: Bool = false) -> String? {
        guard let preset = apiPreset else { return nil }
        return setupProblem(preset, model: ModelChoice.apiModel(for: model), keys: keys, menubarHint: menubarHint)
    }

    /// The step that fixes `apiSetupProblem` when the key is the problem; nil when it isn't.
    func apiKeyRepair(keys: APIKeyStore) -> APIKeyRepair? {
        guard let preset = apiPreset, preset.usesSavedKey, !needsBaseURL(preset) else { return nil }
        switch keys.status(for: preset.id, address: keyAddress(for: preset)) {
        case .unreadable: return .retryRead
        case .otherAddress: return .enterKey
        case .absent: return requiresAPIKey(preset) ? .enterKey : nil
        case .present, .environment: return nil
        }
    }

    /// `providerSetupProblem` with the state of the key for the provider's address: one the Keychain won't
    /// give, or saved for another address, stops the provider even when its server takes requests without a key.
    private func setupProblem(_ preset: ModelPreset, model: String, keys: APIKeyStore, menubarHint: Bool) -> String? {
        if preset.usesSavedKey, !needsBaseURL(preset),
           let problem = APIKeyAccessError(keys.status(for: preset.id, address: keyAddress(for: preset)),
                                           provider: keyProviderName(preset)) {
            return problem.errorDescription
        }
        let hasKey = requiresAPIKey(preset) && keys.hasKey(for: preset.id, address: keyAddress(for: preset))
        return providerSetupProblem(preset, model: model, hasKey: hasKey, menubarHint: menubarHint)
    }

    /// The selected model's configuration with its key, or nil for Claude Code models or inactive AI.
    /// Also nil when its key can't be used for its address.
    func selectedAPIConfig(keys: APIKeyStore) -> HTTPModelConfig? { try? requestAPIConfig(keys: keys) }

    /// `selectedAPIConfig`, saying why a key that exists can't be used (`APIKeyAccessError`).
    func requestAPIConfig(keys: APIKeyStore) throws -> HTTPModelConfig? {
        guard !isAISkipped, let preset = apiPreset else { return nil }
        let apiKey = try requestKey(for: preset, keys: keys)
        return apiModelConfig(for: model, apiKey: apiKey)
    }

    /// The saved key for a request to the provider's current address; "" when there is none or it takes none.
    func requestKey(for preset: ModelPreset, keys: APIKeyStore) throws -> String {
        guard preset.usesSavedKey, let address = keyAddress(for: preset) else { return "" }
        return try keys.requestKey(for: preset.id, address: address, provider: keyProviderName(preset))
    }

    /// The address the provider's key is for: where its requests go. nil until a generic preset has one.
    func keyAddress(for preset: ModelPreset) -> URL? { needsBaseURL(preset) ? nil : baseURL(for: preset) }

    func keyAddress(for presetID: String) -> URL? { ModelPreset.preset(id: presetID).flatMap { keyAddress(for: $0) } }

    /// Who gets the key, for messages: the provider at the current address.
    func keyProviderName(_ preset: ModelPreset) -> String {
        preset.makeConfig(model: "", systemPrompt: "", baseURL: baseURL(for: preset)).providerName
    }

    /// The addresses keys saved by 0.5.1 were used with, for `APIKeyStore.recordLegacyAddresses`. Leaves out
    /// providers whose address can't be relied on: none entered, or one that isn't an address.
    var legacyKeyAddresses: [String: URL] {
        var addresses: [String: URL] = [:]
        for preset in ModelPreset.all where preset.usesSavedKey {
            let entered = (providerBaseURLs[preset.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if preset.allowsCustomBaseURL, !entered.isEmpty, customBaseURL(for: preset) == nil { continue }
            addresses[preset.id] = keyAddress(for: preset)
        }
        return addresses
    }

    /// `agentSettings` with the connection they stand for, so that another service, server, key or account
    /// starts a new conversation at the next task, however recent the change.
    func agentSettings(keys: APIKeyStore, codexAccounts: CodexAccountTracker = .shared) -> AgentSettings {
        var snapshot = agentSettings
        if let preset = apiPreset {
            let runsLocally = preset.backend == .codex || preset.backend == .openCode
            snapshot.connection = ConnectionIdentity(
                provider: preset.id, destination: runsLocally ? nil : baseURL(for: preset),
                credentialRevision: preset.usesSavedKey ? keys.credentialRevision(for: preset.id) : 0,
                accountRevision: preset.backend == .codex ? codexAccounts.snapshot.accountRevision : 0)
        } else {
            snapshot.connection = ConnectionIdentity(provider: Self.claudeProviderID)
        }
        return snapshot
    }

    /// Shared local readiness check for activating `modelID` (used by the bar and local commands).
    func setupProblem(forModel modelID: String, keys: APIKeyStore) -> String? {
        let trimmed = modelID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return L10n.tr("app.hint.choose_ai") }
        guard let preset = ModelChoice.apiPreset(for: trimmed) else { return nil }
        return setupProblem(preset, model: ModelChoice.apiModel(for: trimmed), keys: keys, menubarHint: true)
    }

    /// The command bar's model menu: Claude Code's models, then one section per API provider that is
    /// usable with its suggested models (at most 5), the model last used with it and the selected one.
    /// Usable = a key is saved, or none is needed and the provider was used before (so an Ollama nobody
    /// installed doesn't show up). Codex also shows up once its CLI is installed (it needs no key, only the
    /// ChatGPT sign-in), so it can be picked without a visit to Settings. The selected model always appears,
    /// even if its provider isn't set up.
    ///
    /// - Parameter codexInstalled: nil = look for the `codex` binary (files only, never a command).
    func modelMenuSections(keys: APIKeyStore, codexInstalled: Bool? = nil) -> [ModelMenuSection] {
        var claude = ModelChoice.claude
        if isAIActivated, apiPreset == nil, !claude.contains(where: { $0.id == model }) { claude.append(ModelChoice.named(model)) }
        var sections = [ModelMenuSection(id: Self.claudeProviderID, title: "Claude Code", choices: claude)]
        for preset in ModelPreset.all where preset.backend != .claudeCode {
            let selected = isAIActivated && apiPreset?.id == preset.id
            let installed = preset.backend == .codex && !hasUsed(preset) && (codexInstalled ?? Self.codexLooksInstalled())
            let wanted = requiresAPIKey(preset) || hasUsed(preset) || installed
            guard selected || (wanted && isProviderUsable(preset, keys: keys)) else { continue }
            let extra = [ModelChoice.apiID(preset: preset, model: lastModel(for: preset))] + (selected ? [model] : [])
            let choices = ModelChoice.choices(for: preset, including: extra)
            guard !choices.isEmpty else { continue }
            sections.append(ModelMenuSection(id: preset.id, title: preset.localizedTitle, choices: choices))
        }
        return sections
    }

    /// Whether a provider has local evidence (prior use, saved/unreadable/env key, custom URL, or local CLI)
    /// without probing networks or spawning CLI processes.
    func hasLocalConnectionEvidence(for providerID: String, keys: APIKeyStore,
                                    claudeReady: Bool, codexInstalled: Bool) -> Bool {
        if providerID == Self.claudeProviderID {
            return providerModels[Self.claudeProviderID] != nil || claudeReady
        }
        guard let preset = ModelPreset.preset(id: providerID) else { return false }
        if hasUsed(preset) { return true }
        if preset.usesSavedKey, keys.status(for: preset.id, address: keyAddress(for: preset)) != .absent {
            return true
        }
        if preset.allowsCustomBaseURL,
           !(providerBaseURLs[preset.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return true
        }
        if preset.backend == .codex && codexInstalled { return true }
        return false
    }

    /// Whether the Codex CLI sits at one of its usual install paths. On the main thread `locate` only checks
    /// files (it asks a login shell only off the main thread), so building the menu never runs a command.
    static func codexLooksInstalled() -> Bool {
        dispatchPrecondition(condition: .onQueue(.main))
        return CodexAppServer.locate() != nil
    }
}
