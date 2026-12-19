import AppKit
import Combine
import CoreGraphics
import GlideCore

/// How quickly the agent glides the pointer before clicking.
enum MouseSpeed: String, CaseIterable, Identifiable {
    case instant, fast, balanced, deliberate

    var id: String { rawValue }

    /// Pointer glide duration before a click/drag.
    var glideDuration: TimeInterval {
        switch self {
        case .instant: return 0
        case .fast: return 0.07
        case .balanced: return 0.18
        case .deliberate: return 0.45
        }
    }

    var displayName: String {
        switch self {
        case .instant: return L10n.tr("mouse_speed.instant")
        case .fast: return L10n.tr("mouse_speed.fast")
        case .balanced: return L10n.tr("mouse_speed.balanced")
        case .deliberate: return L10n.tr("mouse_speed.deliberate")
        }
    }
}

/// The shortcut type before shortcuts became editable. Kept as a name so older code and tests read the same.
typealias HotKeyPreset = HotKeyCombo

/// Model choices offered in the UI. For Claude Code models `id` is passed to `claude --model`; API models
/// use "<preset id>/<model>", split at the first slash ("openrouter/deepseek/deepseek-v4.1-flash" is the
/// model "deepseek/deepseek-v4.1-flash" on OpenRouter).
struct ModelChoice: Identifiable, Hashable {
    let id: String
    let name: String
    let detail: String

    /// Models run by the local Claude Code CLI (your Claude subscription).
    static var claude: [ModelChoice] {
        [
            ModelChoice(id: "haiku", name: L10n.tr("model.claude.haiku.name"), detail: L10n.tr("model.claude.haiku.detail")),
            ModelChoice(id: "sonnet", name: L10n.tr("model.claude.sonnet.name"), detail: L10n.tr("model.claude.sonnet.detail")),
            ModelChoice(id: "opus", name: L10n.tr("model.claude.opus.name"), detail: L10n.tr("model.claude.opus.detail")),
        ]
    }

    /// API models with a friendlier name than their model id.
    private static var friendly: [ModelChoice] {
        [
            ModelChoice(id: "minimax/DeepSeek-Flash", name: "DeepSeek Flash", detail: L10n.tr("model.friendly.minimax_deepseek_flash.detail")),
            ModelChoice(id: "minimax/MiniMax-M3.1-Flash", name: "MiniMax Flash", detail: L10n.tr("model.friendly.minimax_m31_flash.detail")),
            ModelChoice(id: "minimax/MiniMax-M3", name: "MiniMax M3", detail: L10n.tr("model.friendly.minimax_m3.detail")),
        ]
    }

    /// The Codex provider (OpenAI models through the Codex CLI and a ChatGPT sign-in, no API key).
    static let codexPresetID = "codex"

    /// The id of an API model.
    static func apiID(preset: ModelPreset, model: String) -> String { "\(preset.id)/\(model)" }

    static func named(_ id: String) -> ModelChoice {
        if id == AppSettings.unselectedModelID {
            return ModelChoice(id: AppSettings.unselectedModelID,
                               name: L10n.tr("bar.model.choose_ai"),
                               detail: L10n.tr("bar.model.choose_ai.detail"))
        }
        if let known = claude.first(where: { $0.id == id }) ?? friendly.first(where: { $0.id == id }) { return known }
        if let preset = apiPreset(for: id) {
            let model = apiModel(for: id)
            let cost = preset.backend == .openCode
                ? (model.hasSuffix("-free") ? L10n.tr("model.cost.free_opencode") : L10n.tr("model.cost.opencode"))
                : preset.id == ModelChoice.codexPresetID ? L10n.tr("model.cost.codex")
                : preset.isLocal ? L10n.tr("model.cost.local") : L10n.tr("model.cost.api_key")
            let modelName = model.isEmpty ? L10n.tr("model.none_chosen") : model
            return ModelChoice(id: id, name: shortName(model: model, preset: preset),
                               detail: L10n.format("model.detail.format", modelName, preset.localizedTitle, cost))
        }
        return ModelChoice(id: id, name: id, detail: id)
    }

    /// The text of the model's menu item: "Fastest — Claude Haiku 5.5" for Claude Code, the friendly name
    /// or the full model id for API models (they are listed under their provider).
    var menuTitle: String {
        if ModelChoice.apiPreset(for: id) != nil {
            return ModelChoice.friendly.contains(self) ? name : ModelChoice.apiModel(for: id)
        }
        let model = detail.components(separatedBy: " — ").first ?? detail
        return model == name ? name : "\(name) — \(model)"
    }

    /// The API provider for a model id like "minimax/DeepSeek-Flash"; nil for Claude Code models.
    static func apiPreset(for id: String) -> ModelPreset? {
        guard let slash = id.firstIndex(of: "/") else { return nil }
        guard let preset = ModelPreset.preset(id: String(id[..<slash])), preset.backend != .claudeCode else { return nil }
        return preset
    }

    /// "minimax/DeepSeek-Flash" → "DeepSeek-Flash"; "openrouter/deepseek/deepseek-v4.1-flash" →
    /// "deepseek/deepseek-v4.1-flash".
    static func apiModel(for id: String) -> String {
        guard let slash = id.firstIndex(of: "/") else { return id }
        return String(id[id.index(after: slash)...])
    }

    /// A short label for the command bar's pill: the model id without its vendor folder
    /// ("deepseek/deepseek-v4.1-flash" → "deepseek-v4.1-flash"), at most 24 characters.
    static func shortName(model: String, preset: ModelPreset) -> String {
        let trimmed = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return preset.localizedTitle }
        let last = trimmed.split(separator: "/").last.map(String.init) ?? trimmed
        return last.count > 24 ? String(last.prefix(23)) + "…" : last
    }

    /// The model's own name, for the command bar: "Sonnet 5.5" (not "Balanced"), "GPT-6.3 Astra",
    /// "DeepSeek Flash", or the short model id.
    var displayName: String { Self.displayName(for: id) }

    static func displayName(for id: String) -> String {
        if id == AppSettings.unselectedModelID { return L10n.tr("bar.model.choose_ai") }
        if let known = claude.first(where: { $0.id == id }) {
            let model = known.detail.components(separatedBy: " — ").first ?? known.name
            return model.hasPrefix("Claude ") ? String(model.dropFirst("Claude ".count)) : model
        }
        if let friendlyChoice = friendly.first(where: { $0.id == id }) { return friendlyChoice.name }
        if let preset = apiPreset(for: id) {
            let model = apiModel(for: id)
            if let pretty = CodexReasoningCatalog.prettyName(model: model) { return pretty }
            return shortName(model: model, preset: preset)
        }
        return id
    }

    /// The speed / depth hint for Claude Code's models ("Fastest", "Balanced", "Smartest"); nil for the rest.
    var tier: String? { ModelChoice.claude.contains(self) ? name : nil }

    /// Up to `limit` suggested models of a provider, followed by `extra` ids not already listed.
    static func choices(for preset: ModelPreset, limit: Int = 5, including extra: [String] = []) -> [ModelChoice] {
        var ids = preset.models.prefix(limit).map { apiID(preset: preset, model: $0) }
        for id in extra where !ids.contains(id) && apiPreset(for: id)?.id == preset.id && !apiModel(for: id).isEmpty {
            ids.append(id)
        }
        return ids.map { named($0) }
    }
}

/// A titled group of models in the command bar's menu: Claude Code, then each usable API provider.
struct ModelMenuSection: Identifiable, Equatable {
    let id: String
    let title: String
    let choices: [ModelChoice]
}

/// A reasoning level ("low", "xhigh", …) as the command bar and Settings show it.
enum ReasoningEffortLevel {
    static func label(_ level: String) -> String {
        switch level {
        case "low": return L10n.tr("effort.level.low")
        case "medium": return L10n.tr("effort.level.medium")
        case "high": return L10n.tr("effort.level.high")
        case "xhigh": return L10n.tr("effort.level.xhigh")
        case "max": return L10n.tr("effort.level.max")
        case "ultra": return L10n.tr("effort.level.ultra")
        case "persistent": return L10n.tr("effort.level.persistent")
        default: return level.prefix(1).uppercased() + level.dropFirst()
        }
    }

    /// One sentence about the level (the Codex catalog's wording for its levels).
    static func detail(_ level: String) -> String {
        switch level {
        case "low": return L10n.tr("effort.detail.low")
        case "medium": return L10n.tr("effort.detail.medium")
        case "high": return L10n.tr("effort.detail.high")
        case "xhigh": return L10n.tr("effort.detail.xhigh")
        case "max": return L10n.tr("effort.detail.max")
        case "ultra": return L10n.tr("effort.detail.ultra")
        case "persistent": return L10n.tr("effort.detail.persistent")
        default: return label(level)
        }
    }

    /// An SF Symbol that grows with the level.
    static func symbol(_ level: String) -> String {
        switch level {
        case "low": return "gauge.with.dots.needle.33percent"
        case "medium": return "gauge.with.dots.needle.50percent"
        case "high": return "gauge.with.dots.needle.67percent"
        case "xhigh", "max": return "gauge.with.dots.needle.100percent"
        case "ultra": return "sparkles"
        case "persistent": return "infinity"
        default: return "gauge.with.dots.needle.50percent"
        }
    }
}

/// The reasoning levels each Codex model takes, copied from the Codex CLI's local model catalog
/// (`supported_reasoning_levels` in ~/.codex/models_cache.json, listed models only). A model that isn't
/// here gets no level picker and keeps the preset's "low": Glide never offers a level a model may refuse.
enum CodexReasoningCatalog {
    /// Codex's level when the user hasn't picked one for the model.
    static let defaultLevel = "low"

    private static let five = ["low", "medium", "high", "xhigh", "max"]
    private static let six = five + ["ultra"]

    static let levelsByModel: [String: [String]] = [
        "gpt-6.3-astra": six + ["persistent"],
        "gpt-6.2-astra": six,
        "gpt-6.2-sol": six,
        "gpt-6.1-terra": six,
        "gpt-6.1-sol": six,
        "gpt-6-astra": six,
        "gpt-6-sol": six,
        "gpt-6-luna": five,
        "gpt-5.6-sol": six,
        "gpt-5.6-terra": six,
        "gpt-5.6-luna": five,
    ]

    /// The levels `model` takes, lowest first; empty when the catalog doesn't know the model.
    static func levels(for model: String) -> [String] {
        levelsByModel[model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()] ?? []
    }

    /// "gpt-6.3-astra" → "GPT-6.3 Astra", "gpt-5.4-mini" → "GPT-5.4 Mini"; nil for other names.
    static func prettyName(model: String) -> String? {
        let parts = model.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "-").map(String.init)
        guard parts.count >= 2, parts[0].lowercased() == "gpt", parts[1].first?.isNumber == true else { return nil }
        let rest = parts.dropFirst(2).map { $0.prefix(1).uppercased() + $0.dropFirst() }
        return (["GPT-" + parts[1]] + rest).joined(separator: " ")
    }
}

/// Whether screenshots go to an API model. Automatic sends them unless the preset lists the model as
/// text-only; either way Glide falls back to the element list if the model rejects an image.
enum ProviderImageMode: String, CaseIterable, Identifiable {
    case automatic, always, never

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .automatic: return L10n.tr("image_mode.automatic")
        case .always: return L10n.tr("image_mode.on")
        case .never: return L10n.tr("image_mode.off")
        }
    }
}

/// Whether AI has been explicitly activated, explicitly skipped for local-only use, or not chosen yet.
enum AIActivationState: String, Equatable, Sendable {
    case unconfigured
    case skipped
    case activated
}

/// User preferences, persisted in UserDefaults. Read and written on the main actor.
@MainActor
final class AppSettings: ObservableObject {
    static let shared = AppSettings()
    /// Model ID shown by the command bar when AI has not been activated yet.
    nonisolated static let unselectedModelID = ""

    private let defaults: UserDefaults?
    private let preferredLanguages: [String]

    @Published var model: String {
        didSet {
            defaults?.set(model, forKey: Keys.model)
            rememberModel(model)
        }
    }
    /// Whether AI is active, explicitly skipped, or awaiting initial choice.
    @Published private(set) var aiActivationState: AIActivationState {
        didSet {
            defaults?.set(aiActivationState.rawValue, forKey: ActivationKeys.aiActivationState)
            defaults?.set(true, forKey: ActivationKeys.aiMigrationDone)
        }
    }
    /// Base URL per provider id, for presets that allow one (Ollama, LM Studio, custom endpoints).
    /// Missing or empty = the preset's own URL.
    @Published var providerBaseURLs: [String: String] { didSet { defaults?.set(providerBaseURLs, forKey: Keys.baseURLs) } }
    /// Screenshot sending per provider id (`ProviderImageMode` raw values); missing = automatic.
    @Published var providerImageModes: [String: String] { didSet { defaults?.set(providerImageModes, forKey: Keys.imageModes) } }
    /// The last model used with each provider, so switching providers back and forth keeps the choice.
    /// "claude" holds the last Claude Code model.
    @Published private(set) var providerModels: [String: String] { didSet { defaults?.set(providerModels, forKey: Keys.providerModels) } }
    /// Claude Code's `--effort` (all Claude models share it).
    @Published var effort: String { didSet { defaults?.set(effort, forKey: Keys.effort) } }
    /// The reasoning level picked for each Codex model (model id → level); missing = `CodexReasoningCatalog.defaultLevel`.
    @Published private(set) var codexEfforts: [String: String] { didSet { defaults?.set(codexEfforts, forKey: Keys.codexEfforts) } }
    @Published var mouseSpeed: MouseSpeed { didSet { defaults?.set(mouseSpeed.rawValue, forKey: Keys.mouseSpeed) } }
    @Published var screenshotPolicy: ScreenshotPolicy { didSet { defaults?.set(screenshotPolicy.rawValue, forKey: Keys.screenshotPolicy) } }
    /// Canvas / screenshot width in pixels (1024, 1280 or 1568).
    @Published var screenshotWidth: Int { didSet { defaults?.set(screenshotWidth, forKey: Keys.screenshotWidth) } }
    @Published var maxStepsPerTask: Int { didSet { defaults?.set(maxStepsPerTask, forKey: Keys.maxSteps) } }
    @Published var customInstructions: String { didSet { defaults?.set(customInstructions, forKey: Keys.custom) } }
    /// Override for the `claude` binary path; empty = auto-detect.
    @Published var claudePath: String { didSet { defaults?.set(claudePath, forKey: Keys.claudePath) } }
    /// BCP-47 locale for speech recognition; empty = system language.
    @Published var voiceLocale: String { didSet { defaults?.set(voiceLocale, forKey: Keys.voiceLocale) } }
    /// Preferred input microphone UID; empty = macOS system default (never modifies global system settings).
    @Published var voiceInputDeviceUID: String { didSet { defaults?.set(voiceInputDeviceUID, forKey: Keys.voiceInputDeviceUID) } }
    /// Last known display name of the selected input microphone, shown if the device is disconnected.
    @Published var voiceInputDeviceName: String { didSet { defaults?.set(voiceInputDeviceName, forKey: Keys.voiceInputDeviceName) } }
    /// Hold the global shortcut to talk and release to send; short press still opens text.
    @Published var pushToTalk: Bool { didSet { defaults?.set(pushToTalk, forKey: Keys.pushToTalk) } }
    @Published var hybridBar: Bool { didSet { defaults?.set(hybridBar, forKey: Keys.hybridBar) } }
    /// What ends an utterance in a conversation. It has a key of its own, so a pause saved earlier stays as it was and
    /// is back as soon as the user picks `.fixed`.
    @Published var voiceCommitMode: VoiceCommitMode { didSet { defaults?.set(voiceCommitMode.rawValue, forKey: Keys.voiceCommitMode) } }
    /// Seconds without new words after which spoken words are sent as an instruction. With `.auto` only the upper
    /// bound, for when the microphone can't tell that it is quiet.
    @Published var voiceCommitPause: Double { didSet { defaults?.set(voiceCommitPause, forKey: Keys.voicePause) } }
    /// The speech engine is independent of the model that receives the instruction.
    @Published var voiceAccuracy: VoiceAccuracy { didSet { defaults?.set(voiceAccuracy.rawValue, forKey: Keys.voiceAccuracy) } }
    /// A held shortcut uses the on-device model alone: no Apple Speech, no live words. On unless the user said
    /// otherwise; until they choose, a model that isn't ready falls back to Apple (see `localPushToTalkWasChosen`).
    @Published var localPushToTalk: Bool {
        didSet {
            defaults?.set(localPushToTalk, forKey: Keys.localPushToTalk)
            localPushToTalkWasChosen = true
        }
    }
    /// The user set `localPushToTalk` themselves. Having chosen "bez Apple", they are never handed to Apple.
    private(set) var localPushToTalkWasChosen: Bool
    @Published var commandAliases: [CommandAlias] {
        didSet {
            if let data = try? JSONEncoder().encode(commandAliases) { defaults?.set(data, forKey: Keys.commandAliases) }
        }
    }
    @Published var speakReplies: Bool { didSet { defaults?.set(speakReplies, forKey: Keys.speak) } }
    /// Opens Glide; held, push-to-talk. Change it through `ShortcutCenter` so a taken shortcut is never saved.
    @Published var hotKey: HotKeyCombo { didSet { defaults?.set(hotKey.storageString, forKey: Keys.hotKey) } }
    /// Starts and ends a conversation from any app; nil = switched off. Change it through `ShortcutCenter`.
    @Published var conversationHotKey: HotKeyCombo? {
        didSet { defaults?.set(conversationHotKey?.storageString ?? "", forKey: Keys.conversationHotKey) }
    }
    /// Held: records a short screen + system-sound clip for GPT-6.3 Astra; nil = switched off.
    @Published var astraClipHotKey: HotKeyCombo? {
        didSet { defaults?.set(astraClipHotKey?.storageString ?? "", forKey: Keys.astraClipHotKey) }
    }
    /// The user agreed that held clips (screen frames and system sound) are sent to OpenAI. Off by default.
    @Published var astraClipConsent: Bool { didSet { defaults?.set(astraClipConsent, forKey: Keys.astraClipConsent) } }
    /// Skip the eight-second expiry. Manual movement is an independent setting.
    @Published var keepAnnotations: Bool { didSet { defaults?.set(keepAnnotations, forKey: Keys.keepAnnotations) } }
    @Published var dismissOnMouseMove: Bool { didSet { defaults?.set(dismissOnMouseMove, forKey: Keys.dismissOnMouseMove) } }
    /// Pause the agent while the user moves the mouse or types.
    @Published var pauseOnUserInput: Bool { didSet { defaults?.set(pauseOnUserInput, forKey: Keys.pauseOnInput) } }
    /// Simple requests ("open Safari", "new tab") run at once, without a model turn.
    @Published var instantCommands: Bool { didSet { defaults?.set(instantCommands, forKey: Keys.instantCommands) } }
    @Published var hasCompletedOnboarding: Bool { didSet { defaults?.set(hasCompletedOnboarding, forKey: Keys.onboarded) } }
    @Published var interfaceLanguage: InterfaceLanguage {
        didSet {
            guard let defaults else { return }
            defaults.set(interfaceLanguage.rawValue, forKey: Keys.interfaceLanguage)
            AppLocalization.shared.setSelection(interfaceLanguage, preferredLanguages: preferredLanguages)
        }
    }

    var resolvedInterfaceLanguage: ResolvedInterfaceLanguage {
        interfaceLanguage.resolved(preferredLanguages: preferredLanguages)
    }

    init(defaults: UserDefaults? = .standard, preferredLanguages: [String] = Locale.preferredLanguages) {
        self.defaults = defaults
        self.preferredLanguages = preferredLanguages
        model = defaults?.string(forKey: Keys.model) ?? "sonnet"
        providerBaseURLs = defaults?.dictionary(forKey: Keys.baseURLs) as? [String: String] ?? [:]
        providerImageModes = defaults?.dictionary(forKey: Keys.imageModes) as? [String: String] ?? [:]
        providerModels = defaults?.dictionary(forKey: Keys.providerModels) as? [String: String] ?? [:]
        effort = defaults?.string(forKey: Keys.effort) ?? "low"
        codexEfforts = defaults?.dictionary(forKey: Keys.codexEfforts) as? [String: String] ?? [:]
        mouseSpeed = MouseSpeed(rawValue: defaults?.string(forKey: Keys.mouseSpeed) ?? "") ?? .fast
        screenshotPolicy = ScreenshotPolicy(rawValue: defaults?.string(forKey: Keys.screenshotPolicy) ?? "") ?? .auto
        let width = defaults?.integer(forKey: Keys.screenshotWidth) ?? 0
        screenshotWidth = [1024, 1280, 1568].contains(width) ? width : 1280
        let steps = defaults?.integer(forKey: Keys.maxSteps) ?? 0
        maxStepsPerTask = steps > 0 ? steps : 80
        customInstructions = defaults?.string(forKey: Keys.custom) ?? ""
        claudePath = defaults?.string(forKey: Keys.claudePath) ?? ""
        voiceLocale = defaults?.string(forKey: Keys.voiceLocale) ?? ""
        voiceInputDeviceUID = defaults?.string(forKey: Keys.voiceInputDeviceUID) ?? ""
        voiceInputDeviceName = defaults?.string(forKey: Keys.voiceInputDeviceName) ?? ""
        pushToTalk = defaults?.object(forKey: Keys.pushToTalk) as? Bool ?? true
        hybridBar = defaults?.object(forKey: Keys.hybridBar) as? Bool ?? true
        voiceCommitMode = VoiceCommitMode(rawValue: defaults?.string(forKey: Keys.voiceCommitMode) ?? "") ?? .fixed
        let pause = defaults?.double(forKey: Keys.voicePause) ?? 0
        voiceCommitPause = pause > 0 ? pause : 0.7
        voiceAccuracy = VoiceAccuracy(rawValue: defaults?.string(forKey: Keys.voiceAccuracy) ?? "") ?? .parakeetV3
        localPushToTalkWasChosen = defaults?.object(forKey: Keys.localPushToTalk) != nil
        localPushToTalk = localPushToTalkWasChosen ? (defaults?.bool(forKey: Keys.localPushToTalk) ?? true) : true
        commandAliases = defaults?.data(forKey: Keys.commandAliases)
            .flatMap { try? JSONDecoder().decode([CommandAlias].self, from: $0) } ?? []
        speakReplies = defaults?.bool(forKey: Keys.speak) ?? false
        /// A shortcut that can be off: "" = off, nothing saved (or not readable) = its default.
        func optionalHotKey(_ key: String, default preset: HotKeyCombo) -> HotKeyCombo? {
            guard let saved = defaults?.string(forKey: key) else { return preset }
            return saved.isEmpty ? nil : (HotKeyCombo(storageString: saved) ?? preset)
        }
        let glide = HotKeyCombo(storageString: defaults?.string(forKey: Keys.hotKey) ?? "") ?? .controlOptionSpace
        let clip = optionalHotKey(Keys.astraClipHotKey, default: .controlOptionV)
        let conversation = optionalHotKey(Keys.conversationHotKey, default: .controlOptionD)
        hotKey = glide
        astraClipHotKey = clip
        // Someone may have picked ⌃⌥D for another shortcut before this one existed: theirs keeps working.
        conversationHotKey = conversation == glide || conversation == clip ? nil : conversation
        astraClipConsent = defaults?.bool(forKey: Keys.astraClipConsent) ?? false
        keepAnnotations = defaults?.bool(forKey: Keys.keepAnnotations) ?? false
        dismissOnMouseMove = defaults?.object(forKey: Keys.dismissOnMouseMove) as? Bool ?? true
        pauseOnUserInput = defaults?.object(forKey: Keys.pauseOnInput) as? Bool ?? true
        instantCommands = defaults?.object(forKey: Keys.instantCommands) as? Bool ?? true
        hasCompletedOnboarding = defaults?.bool(forKey: Keys.onboarded) ?? false
        aiActivationState = defaults.map(Self.resolveInitialAIActivation(defaults:)) ?? .unconfigured
        let savedLanguage = InterfaceLanguage(rawValue: defaults?.string(forKey: Keys.interfaceLanguage) ?? "") ?? .system
        interfaceLanguage = savedLanguage
        if defaults != nil {
            AppLocalization.shared.setSelection(savedLanguage, preferredLanguages: preferredLanguages)
        }
    }

    /// Creates an isolated in-memory draft copy that never writes a UserDefaults domain to disk.
    static func makeInMemoryDraft(copying source: AppSettings) -> AppSettings {
        let draft = AppSettings(defaults: nil, preferredLanguages: source.preferredLanguages)
        draft.model = source.model
        draft.providerBaseURLs = source.providerBaseURLs
        draft.providerImageModes = source.providerImageModes
        draft.providerModels = source.providerModels
        draft.effort = source.effort
        draft.codexEfforts = source.codexEfforts
        draft.customInstructions = source.customInstructions
        draft.claudePath = source.claudePath
        return draft
    }

    /// The speech locale: the chosen one, else the system's.
    var speechLocale: Locale {
        let identifier = voiceLocale.trimmingCharacters(in: .whitespacesAndNewlines)
        return identifier.isEmpty ? Locale.current : Locale(identifier: identifier)
    }

    /// Nil for Apple or a language the selected local model does not cover.
    var voiceModelLanguage: String? {
        VoiceModelLanguages.language(forLocaleIdentifier: speechLocale.identifier, model: voiceAccuracy)
    }

    // MARK: Astra clips

    /// The only model clips go to: GPT-6.3 Astra through Codex (ChatGPT sign-in).
    static let astraClipModelID = "codex/gpt-6.3-astra"

    var isAstraClipModelSelected: Bool { model == Self.astraClipModelID }

    /// Whether Codex may be sent images: its Image input is not Off. Clips are frames of the screen, so Off
    /// blocks them like Screenshots set to Never.
    var codexAcceptsImages: Bool { imageMode(for: .codex) != .never }

    /// Whether Glide takes the clip shortcut from other apps: only once the user agreed and picked Astra.
    /// (With Screenshots set to Never or Codex's Image input Off it is still held, so a press explains why
    /// nothing is recorded.)
    var holdsAstraClipShortcut: Bool { astraClipConsent && isAstraClipModelSelected && astraClipHotKey != nil }

    /// Why a held clip can't be recorded now, as a sentence for the panel (Polish, like the clip's
    /// description); nil when the clip shortcut may work.
    var astraClipBlocker: String? {
        if !astraClipConsent { return L10n.tr("astra.blocker.consent") }
        if !isAstraClipModelSelected { return L10n.tr("astra.blocker.model") }
        if screenshotPolicy == .never { return L10n.tr("astra.blocker.screenshots") }
        if !codexAcceptsImages { return L10n.tr("astra.blocker.codex_images") }
        if astraClipHotKey == nil { return L10n.tr("astra.blocker.shortcut") }
        return nil
    }

    /// Fires (on the main actor, after the new value is stored) when anything that registers a shortcut or
    /// allows an Astra clip changes: the shortcuts, consent, model, Screenshots and the providers' Image input.
    var shortcutAndClipSettingsChanges: AnyPublisher<Void, Never> {
        Publishers.MergeMany(
            $hotKey.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            $conversationHotKey.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            $astraClipHotKey.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            $astraClipConsent.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            $model.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            $screenshotPolicy.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            $providerImageModes.dropFirst().map { _ in () }.eraseToAnyPublisher()
        )
        // @Published fires before the stored value changes: deliver on the next main-queue turn.
        .receive(on: DispatchQueue.main)
        .eraseToAnyPublisher()
    }

    /// The configuration a running task keeps when another model was picked meanwhile: the one it started
    /// with, with only the key read again (`key`, by preset id, for the address the task started with: a key
    /// that belongs to another one throws, and nothing is sent). Codex uses the ChatGPT sign-in, so no key is
    /// read for it (no Keychain access).
    nonisolated static func pinnedConfig(_ launched: HTTPModelConfig, presetID: String,
                                         key: (String, URL) throws -> String) rethrows -> HTTPModelConfig {
        var pinned = launched
        let usesKey = launched.backend == .anthropicAPI || launched.backend == .openAI
        pinned.apiKey = try usesKey ? key(presetID, launched.baseURL) : ""
        return pinned
    }

    // MARK: Reasoning effort

    /// The levels Claude Code's `--effort` is offered with (as in Settings).
    static let claudeEffortLevels = ["low", "medium", "high"]

    /// The reasoning levels the selected model can be given, lowest first; empty when Glide can't set one
    /// for it (API providers other than Codex, and Codex models the catalog doesn't know).
    var effortOptions: [String] { effortOptions(for: model) }

    /// The selected model's reasoning level: Claude Code's `effort`, or the level remembered for the Codex
    /// model ("low" until one is picked). Empty when `effortOptions` is. Setting a level the model doesn't
    /// take, or setting one for a model without levels, changes nothing.
    var selectedEffort: String {
        get { reasoningEffort(for: model) }
        set { setReasoningEffort(newValue, for: model) }
    }

    func effortOptions(for modelID: String) -> [String] {
        if let preset = ModelChoice.apiPreset(for: modelID) {
            guard preset.backend == .codex else { return [] }
            return CodexReasoningCatalog.levels(for: ModelChoice.apiModel(for: modelID))
        }
        // A saved level outside the usual three (set before) is still listed: it is what gets sent.
        return Self.claudeEffortLevels.contains(effort) || effort.isEmpty ? Self.claudeEffortLevels : Self.claudeEffortLevels + [effort]
    }

    /// The level a model runs with (see `selectedEffort`).
    func reasoningEffort(for modelID: String) -> String {
        guard let preset = ModelChoice.apiPreset(for: modelID) else { return effort.isEmpty ? "low" : effort }
        guard preset.backend == .codex else { return "" }
        let levels = effortOptions(for: modelID)
        guard !levels.isEmpty else { return "" }
        let saved = codexEfforts[Self.codexEffortKey(modelID)] ?? CodexReasoningCatalog.defaultLevel
        if levels.contains(saved) { return saved }
        return levels.contains(CodexReasoningCatalog.defaultLevel) ? CodexReasoningCatalog.defaultLevel : levels[0]
    }

    func setReasoningEffort(_ level: String, for modelID: String) {
        guard effortOptions(for: modelID).contains(level) else { return }
        if ModelChoice.apiPreset(for: modelID) == nil {
            if effort != level { effort = level }
        } else {
            let key = Self.codexEffortKey(modelID)
            if codexEfforts[key] != level { codexEfforts[key] = level }
        }
    }

    private static func codexEffortKey(_ modelID: String) -> String {
        ModelChoice.apiModel(for: modelID).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// Fires (on the main actor, after the new value is stored) when the selected model or its level changes.
    var modelAndEffortChanges: AnyPublisher<Void, Never> {
        Publishers.MergeMany(
            $model.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            $effort.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            $codexEfforts.dropFirst().map { _ in () }.eraseToAnyPublisher()
        )
        .receive(on: DispatchQueue.main)
        .eraseToAnyPublisher()
    }

    /// The API provider of the selected model, or nil when Claude Code runs it.
    var apiPreset: ModelPreset? { ModelChoice.apiPreset(for: model) }

    /// The snapshot the agent loop reads at the start of every turn.
    var agentSettings: AgentSettings {
        AgentSettings(model: model, effort: effort, maxStepsPerTask: maxStepsPerTask,
                      screenshotPolicy: screenshotPolicy, customInstructions: customInstructions,
                      claudePath: claudePath, instantCommands: instantCommands,
                      aiActivated: isAIActivated)
    }

    // MARK: AI activation & 0.5.1 migration

    var isAIActivated: Bool { aiActivationState == .activated }
    var isAISkipped: Bool { aiActivationState == .skipped }
    var usesClaudeCode: Bool { isAIActivated && apiPreset == nil }
    var barModelID: String { isAIActivated ? model : Self.unselectedModelID }
    var canCompleteOnboarding: Bool { isAIActivated || isAISkipped }

    func needsSetup(missingRequiredPermissions: Bool) -> Bool {
        !hasCompletedOnboarding || missingRequiredPermissions
    }

    /// True when onboarding already completed earlier and reopened solely because required macOS
    /// permissions were revoked — AI choice or skip state must remain untouched.
    func onboardingReturnsForPermissionsOnly(missingRequiredPermissions: Bool) -> Bool {
        hasCompletedOnboarding && missingRequiredPermissions && canCompleteOnboarding
    }

    func activateAI(model newModel: String? = nil) {
        if let newModel {
            let trimmed = newModel.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, model != trimmed {
                model = trimmed
            }
        }
        if aiActivationState != .activated {
            aiActivationState = .activated
        } else {
            defaults?.set(aiActivationState.rawValue, forKey: ActivationKeys.aiActivationState)
            defaults?.set(true, forKey: ActivationKeys.aiMigrationDone)
        }
    }

    func skipAI() {
        if aiActivationState != .skipped {
            aiActivationState = .skipped
        } else {
            defaults?.set(aiActivationState.rawValue, forKey: ActivationKeys.aiActivationState)
            defaults?.set(true, forKey: ActivationKeys.aiMigrationDone)
        }
    }

    func resetAIActivation() {
        if aiActivationState != .unconfigured {
            aiActivationState = .unconfigured
        } else {
            defaults?.set(aiActivationState.rawValue, forKey: ActivationKeys.aiActivationState)
            defaults?.set(true, forKey: ActivationKeys.aiMigrationDone)
        }
    }

    func persistMigratedAIActivationIfNeeded() {
        guard let defaults else { return }
        let migrated = Self.migrateAIActivationIfNeeded(defaults: defaults)
        if aiActivationState != migrated {
            aiActivationState = migrated
        }
    }

    /// Distinguishes clean profile, interrupted onboarding, explicit skip, completed 0.5.1 onboarding
    /// without a stored `model` key (default Sonnet), and a stored model without mutating defaults.
    nonisolated static func resolveInitialAIActivation(defaults: UserDefaults) -> AIActivationState {
        if let raw = defaults.string(forKey: ActivationKeys.aiActivationState),
           let stored = AIActivationState(rawValue: raw) {
            return stored
        }
        if defaults.bool(forKey: ActivationKeys.aiMigrationDone) {
            return .unconfigured
        }
        let savedModel = defaults.string(forKey: Keys.model)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let hasSavedModel = !savedModel.isEmpty
        let hasCompleted = defaults.bool(forKey: Keys.onboarded)
        return (hasSavedModel || hasCompleted) ? .activated : .unconfigured
    }

    /// One-time migration from 0.5.1 preferences after `LegacyDataMigration`. Preserves explicit skip
    /// and never resets user choices across restarts.
    @discardableResult
    nonisolated static func migrateAIActivationIfNeeded(defaults: UserDefaults = .standard) -> AIActivationState {
        if defaults.bool(forKey: ActivationKeys.aiMigrationDone) {
            return resolveInitialAIActivation(defaults: defaults)
        }
        let resolved = resolveInitialAIActivation(defaults: defaults)
        defaults.set(resolved.rawValue, forKey: ActivationKeys.aiActivationState)
        defaults.set(true, forKey: ActivationKeys.aiMigrationDone)
        return resolved
    }

    // MARK: Providers

    /// The id the provider picker uses for Claude Code.
    static let claudeProviderID = "claude"

    /// The provider of the selected model: a preset id, or `claudeProviderID`.
    var providerID: String { apiPreset?.id ?? Self.claudeProviderID }

    /// Switches to a provider, restoring the model last used with it (else its default model).
    func selectProvider(_ id: String) {
        guard id != providerID else { return }
        if id == Self.claudeProviderID {
            let last = providerModels[Self.claudeProviderID] ?? ""
            model = ModelChoice.claude.contains { $0.id == last } ? last : "sonnet"
        } else if let preset = ModelPreset.preset(id: id), preset.backend != .claudeCode {
            model = ModelChoice.apiID(preset: preset, model: providerModels[id] ?? preset.defaultModel)
        }
    }

    /// The model last used with a provider (its default model if none).
    func lastModel(for preset: ModelPreset) -> String {
        providerModels[preset.id] ?? preset.defaultModel
    }

    /// Updates the remembered model for `providerID` without changing the active `model` or `aiActivationState`.
    func setRememberedModel(_ modelName: String, for providerID: String) {
        let trimmed = modelName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if providerModels[providerID] != trimmed {
            providerModels[providerID] = trimmed
        }
    }

    /// Whether a model of this provider was ever selected.
    func hasUsed(_ preset: ModelPreset) -> Bool { providerModels[preset.id] != nil }

    /// The base URL the user entered for a preset that allows one; nil = the preset's own.
    func customBaseURL(for preset: ModelPreset) -> URL? {
        guard preset.allowsCustomBaseURL else { return nil }
        return Self.parseBaseURL(providerBaseURLs[preset.id] ?? "")
    }

    /// Whether a running task uses the provider's connection: its address can't change until the task ends.
    var isConnectionInUse: @MainActor (String) -> Bool = { _ in false }

    /// Stores (or, when empty, clears) the base URL of a preset. Returns false, changing nothing, while a
    /// running task uses the provider.
    @discardableResult
    func setBaseURL(_ text: String, for preset: ModelPreset) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (providerBaseURLs[preset.id] ?? "") != trimmed else { return true }
        guard !isConnectionInUse(preset.id) else { return false }
        if trimmed.isEmpty { providerBaseURLs.removeValue(forKey: preset.id) } else { providerBaseURLs[preset.id] = trimmed }
        return true
    }

    /// The URL requests go to: the user's base URL, else the preset's.
    func baseURL(for preset: ModelPreset) -> URL { customBaseURL(for: preset) ?? preset.baseURL }

    /// The generic presets ship with a placeholder URL (api.example.com): they need the user's.
    func needsBaseURL(_ preset: ModelPreset) -> Bool {
        (preset == .custom || preset == .customOpenAI) && customBaseURL(for: preset) == nil
    }

    func imageMode(for preset: ModelPreset) -> ProviderImageMode {
        ProviderImageMode(rawValue: providerImageModes[preset.id] ?? "") ?? .automatic
    }

    func setImageMode(_ mode: ProviderImageMode, for preset: ModelPreset) {
        if mode == .automatic { providerImageModes.removeValue(forKey: preset.id) } else { providerImageModes[preset.id] = mode.rawValue }
    }

    /// Whether requests to this provider (at its effective base URL) need an API key. False for Ollama,
    /// LM Studio and OpenAI-compatible servers on this Mac or the local network.
    func requiresAPIKey(_ preset: ModelPreset) -> Bool {
        preset.makeConfig(model: "m", systemPrompt: "", baseURL: baseURL(for: preset)).requiresAPIKey
    }

    /// A configuration for an API model id ("<preset>/<model>"), with Glide's system prompt, the user's
    /// base URL and screenshot choice for that provider, and `apiKey`. nil for Claude Code models.
    /// `baseURLOverride` (debug modes' `--base-url`) wins over the saved base URL; those modes then pass
    /// only a key from the environment, never a saved one.
    func apiModelConfig(for modelID: String, apiKey: String, baseURLOverride: URL? = nil) -> HTTPModelConfig? {
        guard let preset = ModelChoice.apiPreset(for: modelID) else { return nil }
        var config = preset.agentConfig(model: ModelChoice.apiModel(for: modelID), apiKey: apiKey,
                                        customInstructions: customInstructions,
                                        baseURL: baseURLOverride ?? customBaseURL(for: preset))
        switch imageMode(for: preset) {
        case .automatic: break
        case .always: config.sendsImages = true
        case .never: config.sendsImages = false
        }
        // Codex takes the level picked for the model; a model without catalog levels keeps the preset's.
        if preset.backend == .codex {
            let level = reasoningEffort(for: modelID)
            if !level.isEmpty { config.reasoningEffort = level }
        }
        return config
    }

    /// What keeps an API provider from working, as a sentence for the user, or nil when it's ready.
    /// Checks only local state (base URL, key, model); never the network.
    func providerSetupProblem(_ preset: ModelPreset, model: String, hasKey: Bool,
                              menubarHint: Bool = false, includeSettingsLocation: Bool = true) -> String? {
        func format(_ key: String, _ arg: String) -> String {
            if !includeSettingsLocation {
                return L10n.format(key + "_short", arg)
            }
            guard menubarHint else { return L10n.format(key, arg) }
            let base = L10n.format(key + "_short", arg)
            let stripped = base.hasSuffix(".") ? String(base.dropLast()) : base
            return stripped + " " + L10n.tr("app.hint.in_settings_menubar")
        }
        if needsBaseURL(preset) {
            return format("provider.setup.needs_base_url", preset.localizedTitle)
        }
        let name = preset.makeConfig(model: model, systemPrompt: "", baseURL: baseURL(for: preset)).providerName
        if requiresAPIKey(preset) && !hasKey {
            return format("provider.setup.needs_api_key", name)
        }
        if model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return format("provider.setup.needs_model", name)
        }
        return nil
    }

    /// Accepts "host:port/path" too: adds http:// for this Mac, the local network (the hosts
    /// `isLocalNetwork` accepts) and bare host names ("macmini:11434"), where self-hosted servers speak
    /// plain http, and https:// otherwise. nil if not http(s).
    nonisolated static func parseBaseURL(_ text: String) -> URL? {
        var trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if !trimmed.contains("://") {
            let provisional = URL(string: "http://" + trimmed)
            let host = provisional?.host ?? ""
            let plain = (provisional.map(isLocalNetwork) ?? false) || (!host.isEmpty && !host.contains("."))
            trimmed = (plain ? "http://" : "https://") + trimmed
        }
        guard let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https", let host = url.host, !host.isEmpty else { return nil }
        return url
    }

    /// Whether `url` points at this Mac (the same hosts as `HTTPModelConfig`'s loopback check).
    nonisolated static func isLoopback(_ url: URL) -> Bool {
        let host = (url.host ?? "").lowercased()
        return host == "localhost" || host == "127.0.0.1" || host == "::1" || host == "[::1]" || host.hasSuffix(".localhost")
    }

    /// Whether `url` points at this Mac or the local network (`*.local`, `*.lan`, `*.home.arpa`, private
    /// IPv4 ranges): exactly the hosts where an OpenAI-compatible server needs no key, so the two never disagree.
    nonisolated static func isLocalNetwork(_ url: URL) -> Bool {
        !HTTPModelConfig(backend: .openAI, baseURL: url, model: "", systemPrompt: "").requiresAPIKey
    }

    private func rememberModel(_ id: String) {
        let key = ModelChoice.apiPreset(for: id)?.id ?? Self.claudeProviderID
        let value = key == Self.claudeProviderID ? id : ModelChoice.apiModel(for: id)
        if providerModels[key] != value { providerModels[key] = value }
    }

    private enum Keys {
        static let model = "model"
        static let baseURLs = "providerBaseURLs"
        static let imageModes = "providerImageModes"
        static let providerModels = "providerModels"
        static let effort = "effort"
        static let codexEfforts = "codexEffortByModel"
        static let mouseSpeed = "mouseSpeed"
        static let screenshotPolicy = "screenshotPolicy"
        static let screenshotWidth = "screenshotWidth"
        static let maxSteps = "maxStepsPerTask"
        static let custom = "customInstructions"
        static let claudePath = "claudePath"
        static let voiceLocale = "voiceLocale"
        static let voiceInputDeviceUID = "voiceInputDeviceUID"
        static let voiceInputDeviceName = "voiceInputDeviceName"
        static let pushToTalk = "pushToTalk"
        static let hybridBar = "hybridCommandBar"
        static let voiceCommitMode = "voiceCommitMode"
        static let voicePause = "voiceCommitPause"
        static let voiceAccuracy = "voiceAccuracy"
        static let localPushToTalk = "localPushToTalk"
        static let commandAliases = "commandAliases"
        static let speak = "speakReplies"
        static let hotKey = "hotKey"
        static let conversationHotKey = "conversationHotKey"
        static let astraClipHotKey = "astraClipHotKey"
        static let astraClipConsent = "astraClipConsent"
        static let keepAnnotations = "keepAnnotations"
        static let dismissOnMouseMove = "dismissAnnotationsOnMouseMove"
        static let pauseOnInput = "pauseOnUserInput"
        static let instantCommands = "instantCommands"
        static let onboarded = "hasCompletedOnboarding"
        static let interfaceLanguage = "interfaceLanguage"
    }

    /// Keys added in 0.6.0, kept outside `Keys` so pre-rename key parity checks remain exact.
    private enum ActivationKeys {
        static let aiActivationState = "aiActivationState"
        static let aiMigrationDone = "migration.aiActivationState.v060"
    }
}
