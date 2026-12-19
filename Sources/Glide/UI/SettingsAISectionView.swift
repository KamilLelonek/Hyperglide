import SwiftUI
import GlideCore

/// AI provider hub, five-path catalog, shared provider detail panel, and custom task instructions.
struct SettingsAISectionView: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject var claude: UIClaudeStatusModel
    @ObservedObject var keys: APIKeyStore
    @ObservedObject var providerState: UIProviderSetupState
    private let externalCenter: AIProviderCenterState?
    @StateObject private var ownedCenter: AIProviderCenterState

    @MainActor
    init(
        settings: AppSettings,
        claude: UIClaudeStatusModel,
        keys: APIKeyStore,
        providerState: UIProviderSetupState,
        aiCenter: AIProviderCenterState? = nil
    ) {
        self.settings = settings
        self.claude = claude
        self.keys = keys
        self.providerState = providerState
        self.externalCenter = aiCenter
        _ownedCenter = StateObject(
            wrappedValue: aiCenter ?? AIProviderCenterState(
                liveSettings: settings,
                keys: keys,
                claude: claude,
                providerState: providerState
            )
        )
    }

    var body: some View {
        SettingsAISectionContent(
            settings: settings,
            claude: claude,
            keys: keys,
            center: externalCenter ?? ownedCenter
        )
    }

    static func canExplicitlyActivate(settings: AppSettings, keys: APIKeyStore,
                                      claudeReady: Bool, codexStatus: CodexAccountStatus?) -> Bool {
        if let preset = settings.apiPreset {
            guard settings.setupProblem(forModel: settings.model, keys: keys) == nil else { return false }
            if preset.backend == .codex { return codexStatus == .chatGPT }
            return true
        }
        return claudeReady
    }

    @discardableResult
    static func explicitlyActivateIfAllowed(settings: AppSettings, keys: APIKeyStore,
                                            claudeReady: Bool, codexStatus: CodexAccountStatus?) -> Bool {
        guard canExplicitlyActivate(settings: settings, keys: keys, claudeReady: claudeReady, codexStatus: codexStatus) else {
            return false
        }
        settings.activateAI(model: settings.model)
        return true
    }

    static func effortLabel(_ level: String) -> String {
        ReasoningEffortLevel.label(level)
    }
}

private struct SettingsAISectionContent: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject var claude: UIClaudeStatusModel
    @ObservedObject var keys: APIKeyStore
    @ObservedObject var center: AIProviderCenterState
    @ObservedObject private var l10n = AppLocalization.shared

    var body: some View {
        Group {
            if let entry = center.inspectedEntry {
                AIProviderDetailView(
                    center: center,
                    entry: entry,
                    onBack: { center.requestBackToHub() }
                )
            } else {
                hubForm
            }
        }
        .onAppear {
            center.refreshCodexStatus()
        }
        .confirmationDialog(
            l10n.tr("provider.discard.title"),
            isPresented: Binding(
                get: { center.pendingDiscardAction != nil },
                set: { presented in
                    if !presented && center.pendingDiscardAction != nil {
                        center.cancelDiscard()
                    }
                }
            ),
            titleVisibility: .visible
        ) {
            Button(l10n.tr("provider.discard.confirm"), role: .destructive) {
                center.confirmDiscard()
            }
            Button(l10n.tr("provider.discard.keep_editing"), role: .cancel) {
                center.cancelDiscard()
            }
        } message: {
            Text(l10n.tr("provider.discard.message"))
        }
    }

    private var hubForm: some View {
        Form {
            if settings.isAIActivated {
                activeConnectionSection
            } else {
                activationBannerSection
            }

            let others = center.otherConnectionEntries
            if !others.isEmpty {
                Section(l10n.tr("provider.center.other_connections")) {
                    ForEach(others) { entry in
                        AIProviderConnectionRow(
                            entry: entry,
                            status: center.rowStatus(for: entry),
                            action: { center.inspectProvider(entry.id) }
                        )
                    }
                }
            }

            addProviderSection
            customInstructionsSection
        }
        .settingsForm()
    }

    private var activationBannerSection: some View {
        let canActivate = SettingsAISectionView.canExplicitlyActivate(
            settings: settings,
            keys: keys,
            claudeReady: claude.isReady,
            codexStatus: center.codexStatus
        )
        return Section {
            SettingsStatusBanner(
                symbol: "cpu",
                tone: .accent,
                headline: l10n.tr(settings.isAISkipped ? "onboarding.step1.skipped_title" : "onboarding.step1.unselected_title"),
                detail: l10n.tr("app.hint.choose_ai"),
                actionTitle: canActivate ? l10n.tr("onboarding.ai.use_model") : nil,
                actionProminent: true,
                onAction: canActivate ? {
                    _ = SettingsAISectionView.explicitlyActivateIfAllowed(
                        settings: settings,
                        keys: keys,
                        claudeReady: claude.isReady,
                        codexStatus: center.codexStatus
                    )
                } : nil
            )
        }
    }

    @ViewBuilder
    private var activeConnectionSection: some View {
        if let active = center.activeEntry {
            Section {
                AIProviderConnectionRow(
                    entry: active,
                    status: center.rowStatus(for: active),
                    isSelected: true,
                    action: { center.inspectProvider(active.id) }
                )
                LabeledContent(l10n.tr("settings.ai.provider")) {
                    Text(active.localizedTitle)
                        .foregroundStyle(.primary)
                }
                LabeledContent(l10n.tr("settings.ai.model")) {
                    Text(ModelChoice.named(settings.model).displayName)
                        .foregroundStyle(.primary)
                }
                effortPickerRow
            } header: {
                Text(l10n.tr("provider.center.active_connection"))
            } footer: {
                SettingsFooterText(
                    settings.apiPreset.map { settings.privacyNote(for: $0) }
                    ?? l10n.tr("settings.ai.claude_footer")
                )
            }
        }
    }

    @ViewBuilder
    private var effortPickerRow: some View {
        let options = settings.effortOptions
        if !options.isEmpty {
            let picker = Picker(l10n.tr("settings.ai.effort"), selection: $settings.selectedEffort) {
                ForEach(options, id: \.self) { level in
                    Text(SettingsAISectionView.effortLabel(level)).tag(level)
                }
            }
            if options.count <= 4 {
                picker.pickerStyle(.segmented)
            } else {
                picker.pickerStyle(.menu)
            }
        }
    }

    private var addProviderSection: some View {
        Section {
            DisclosureGroup(
                isExpanded: $center.isCatalogExpanded,
                content: {
                    AIProviderCatalogView(
                        center: center,
                        onSelectProvider: { id in
                            center.inspectProvider(id)
                        }
                    )
                    .padding(.top, 6)
                },
                label: {
                    HStack(spacing: 8) {
                        Image(systemName: "plus.circle.fill")
                            .font(.system(size: 13))
                            .foregroundStyle(Color.uiAccent)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(l10n.tr("provider.center.add_provider"))
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(SettingsTheme.ink)
                            Text(l10n.tr("provider.center.add_provider.subtitle"))
                                .font(.system(size: 11.5))
                                .foregroundStyle(SettingsTheme.inkSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
            )
        }
    }

    private var customInstructionsSection: some View {
        Section {
            TextEditor(text: $settings.customInstructions)
                .font(.system(size: 13))
                .frame(minHeight: 88)
                .scrollContentBackground(.hidden)
                .overlay(alignment: .topLeading) {
                    if settings.customInstructions.isEmpty {
                        Text(l10n.tr("settings.ai.custom_instructions.placeholder"))
                            .font(.system(size: 13))
                            .foregroundStyle(.tertiary)
                            .padding(.leading, 5)
                            .allowsHitTesting(false)
                    }
                }
        } header: {
            Text(l10n.tr("settings.ai.custom_instructions"))
        } footer: {
            SettingsFooterText(l10n.tr("settings.ai.custom_instructions.footer"))
        }
    }
}
