import Foundation

/// The five onboarding and catalog paths for connecting AI in Hyperglide.
/// Every existing integration (`ModelPreset.all` and Claude Code) belongs to exactly one path.
public enum ProviderCatalogPath: String, CaseIterable, Identifiable, Sendable {
    case account
    case openCode
    case local
    case apiKey
    case customServer

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .account: return L10n.tr("provider.catalog.path.account.title")
        case .openCode: return L10n.tr("provider.catalog.path.opencode.title")
        case .local: return L10n.tr("provider.catalog.path.local.title")
        case .apiKey: return L10n.tr("provider.catalog.path.api_key.title")
        case .customServer: return L10n.tr("provider.catalog.path.custom_server.title")
        }
    }

    public var subtitle: String {
        switch self {
        case .account: return L10n.tr("provider.catalog.path.account.subtitle")
        case .openCode: return L10n.tr("provider.catalog.path.opencode.subtitle")
        case .local: return L10n.tr("provider.catalog.path.local.subtitle")
        case .apiKey: return L10n.tr("provider.catalog.path.api_key.subtitle")
        case .customServer: return L10n.tr("provider.catalog.path.custom_server.subtitle")
        }
    }

    public var systemImage: String {
        switch self {
        case .account: return "person.crop.circle"
        case .openCode: return "curlybraces"
        case .local: return "desktopcomputer"
        case .apiKey: return "key.fill"
        case .customServer: return "server.rack"
        }
    }
}

/// One provider entry in the five-path catalog (`"claude"` or a `ModelPreset`).
public struct ProviderCatalogEntry: Identifiable, Equatable, Sendable {
    public let id: String
    public let path: ProviderCatalogPath
    public let preset: ModelPreset?
    public let systemImage: String

    public var isClaude: Bool { preset == nil }

    public var localizedTitle: String {
        if let preset { return preset.localizedTitle }
        return L10n.tr("settings.ai.claude_subscription")
    }

    public var localizedSummary: String {
        switch id {
        case ProviderCatalog.claudeProviderID:
            return L10n.tr("provider.catalog.summary.claude")
        case "codex":
            return L10n.tr("provider.catalog.summary.codex")
        case "opencode":
            return L10n.tr("provider.catalog.summary.opencode")
        case "ollama":
            return L10n.tr("provider.catalog.summary.ollama")
        case "lmstudio":
            return L10n.tr("provider.catalog.summary.lmstudio")
        case "custom":
            return L10n.tr("provider.catalog.summary.custom_anthropic")
        case "custom-openai":
            return L10n.tr("provider.catalog.summary.custom_openai")
        default:
            return L10n.tr("provider.catalog.summary.api_key")
        }
    }
}

/// Single source of truth for the five-path AI catalog shared by Settings and onboarding.
public enum ProviderCatalog {
    public static let claudeProviderID = "claude"

    public static let entries: [ProviderCatalogEntry] = [
        // 1. Account
        ProviderCatalogEntry(id: "codex", path: .account, preset: .codex, systemImage: "chevron.left.forwardslash.chevron.right"),
        ProviderCatalogEntry(id: claudeProviderID, path: .account, preset: nil, systemImage: "sparkle"),
        // 2. OpenCode
        ProviderCatalogEntry(id: "opencode", path: .openCode, preset: .opencode, systemImage: "curlybraces"),
        // 3. Local
        ProviderCatalogEntry(id: "ollama", path: .local, preset: .ollama, systemImage: "desktopcomputer"),
        ProviderCatalogEntry(id: "lmstudio", path: .local, preset: .lmstudio, systemImage: "desktopcomputer"),
        // 4. API Key
        ProviderCatalogEntry(id: "openai", path: .apiKey, preset: .openai, systemImage: "key.fill"),
        ProviderCatalogEntry(id: "anthropic", path: .apiKey, preset: .anthropic, systemImage: "key.fill"),
        ProviderCatalogEntry(id: "gemini", path: .apiKey, preset: .gemini, systemImage: "key.fill"),
        ProviderCatalogEntry(id: "openrouter", path: .apiKey, preset: .openrouter, systemImage: "key.fill"),
        ProviderCatalogEntry(id: "deepseek", path: .apiKey, preset: .deepseek, systemImage: "key.fill"),
        ProviderCatalogEntry(id: "minimax", path: .apiKey, preset: .minimax, systemImage: "key.fill"),
        ProviderCatalogEntry(id: "kimi", path: .apiKey, preset: .kimi, systemImage: "key.fill"),
        ProviderCatalogEntry(id: "groq", path: .apiKey, preset: .groq, systemImage: "key.fill"),
        // 5. Custom Server
        ProviderCatalogEntry(id: "custom-openai", path: .customServer, preset: .customOpenAI, systemImage: "server.rack"),
        ProviderCatalogEntry(id: "custom", path: .customServer, preset: .custom, systemImage: "server.rack"),
    ]

    public static func entries(in path: ProviderCatalogPath) -> [ProviderCatalogEntry] {
        entries.filter { $0.path == path }
    }

    public static func entry(id: String) -> ProviderCatalogEntry? {
        entries.first { $0.id == id }
    }

    public static func path(for providerID: String) -> ProviderCatalogPath? {
        entry(id: providerID)?.path
    }
}

/// Accurate image-handling summary shown in the shared provider panel without claiming vision support
/// solely from absence in `textOnlyModels`.
public struct AIImageSupportSummary: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case confirmed
        case automaticWithFallback
        case textOnly
    }

    public let kind: Kind
    public let title: String
    public let detail: String
    public let systemImage: String

    public static func evaluate(providerID: String, modelName: String, imageModeRaw: String) -> AIImageSupportSummary {
        if providerID == ProviderCatalog.claudeProviderID {
            return AIImageSupportSummary(
                kind: .confirmed,
                title: L10n.tr("provider.images.confirmed.title"),
                detail: L10n.tr("provider.images.claude.detail"),
                systemImage: "photo.badge.checkmark"
            )
        }
        guard let preset = ModelPreset.preset(id: providerID) else {
            return AIImageSupportSummary(
                kind: .automaticWithFallback,
                title: L10n.tr("provider.images.unconfirmed.title"),
                detail: L10n.tr("provider.images.unconfirmed.detail"),
                systemImage: "photo"
            )
        }
        let normalizedMode = imageModeRaw.trimmingCharacters(in: .whitespacesAndNewlines)
        if normalizedMode == "never" {
            return AIImageSupportSummary(
                kind: .textOnly,
                title: L10n.tr("provider.images.text_only.title"),
                detail: L10n.tr("provider.images.disabled.detail"),
                systemImage: "text.alignleft"
            )
        }
        let trimmedModel = modelName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedModel.isEmpty, preset.isTextOnly(model: trimmedModel) {
            return AIImageSupportSummary(
                kind: .textOnly,
                title: L10n.tr("provider.images.text_only.title"),
                detail: L10n.format("provider.images.known_text_only.detail", trimmedModel),
                systemImage: "text.alignleft"
            )
        }
        if normalizedMode == "always" {
            return AIImageSupportSummary(
                kind: .confirmed,
                title: L10n.tr("provider.images.always.title"),
                detail: L10n.tr("provider.images.always.detail"),
                systemImage: "photo.badge.checkmark"
            )
        }
        if preset.backend == .codex {
            return AIImageSupportSummary(
                kind: .confirmed,
                title: L10n.tr("provider.images.confirmed.title"),
                detail: L10n.tr("provider.images.codex.detail"),
                systemImage: "photo.badge.checkmark"
            )
        }
        return AIImageSupportSummary(
            kind: .automaticWithFallback,
            title: L10n.tr("provider.images.unconfirmed.title"),
            detail: L10n.tr("provider.images.unconfirmed.detail"),
            systemImage: "photo"
        )
    }
}
