import Foundation
import GlideCore

/// Provider state shared by Settings, onboarding, the command bar's menu and the setup hint:
/// which API providers are usable right now, and what the selected one still needs.
@MainActor
extension AppSettings {
    /// True when the provider has what it needs locally: a base URL (generic presets) and a key
    /// (unless it takes none). Says nothing about whether the server answers.
    func isProviderUsable(_ preset: ModelPreset, keys: APIKeyStore) -> Bool {
        !needsBaseURL(preset) && (!requiresAPIKey(preset) || keys.hasKey(for: preset.id))
    }

    /// What the selected API model still needs, or nil (also nil for Claude Code models).
    func apiSetupProblem(keys: APIKeyStore, menubarHint: Bool = false) -> String? {
        guard let preset = apiPreset else { return nil }
        let hasKey = requiresAPIKey(preset) && keys.hasKey(for: preset.id)
        return providerSetupProblem(preset, model: ModelChoice.apiModel(for: model), hasKey: hasKey, menubarHint: menubarHint)
    }

    /// The selected model's configuration with its key, or nil for Claude Code models.
    func selectedAPIConfig(keys: APIKeyStore) -> HTTPModelConfig? {
        guard let preset = apiPreset else { return nil }
        let apiKey = preset.backend == .codex ? "" : keys.key(for: preset.id)
        return apiModelConfig(for: model, apiKey: apiKey)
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
        if apiPreset == nil, !claude.contains(where: { $0.id == model }) { claude.append(ModelChoice.named(model)) }
        var sections = [ModelMenuSection(id: Self.claudeProviderID, title: "Claude Code", choices: claude)]
        for preset in ModelPreset.all where preset.backend != .claudeCode {
            let selected = apiPreset?.id == preset.id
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

    /// Whether the Codex CLI sits at one of its usual install paths. On the main thread `locate` only checks
    /// files (it asks a login shell only off the main thread), so building the menu never runs a command.
    static func codexLooksInstalled() -> Bool {
        dispatchPrecondition(condition: .onQueue(.main))
        return CodexAppServer.locate() != nil
    }
}
