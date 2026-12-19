import SwiftUI
import GlideCore

/// AI provider, model, reasoning effort, Claude CLI status, and custom task instructions.
struct SettingsAISectionView: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject var claude: UIClaudeStatusModel
    @ObservedObject var keys: APIKeyStore
    @ObservedObject var providerState: UIProviderSetupState
    @ObservedObject private var l10n = AppLocalization.shared
    @State private var codexStatus: CodexAccountStatus? = CodexAccountTracker.shared.snapshot.status

    var body: some View {
        Form {
            if !settings.isAIActivated {
                activationBannerSection
            }
            providerSection
            if settings.apiPreset == nil {
                claudeSection
            }
            customInstructionsSection
        }
        .settingsForm()
        .onAppear {
            codexStatus = CodexAccountTracker.shared.snapshot.status
            if settings.apiPreset == nil && claude.status == nil && !claude.isChecking {
                claude.recheck()
            }
            resetProviderState()
        }
        .onChange(of: settings.providerID) { _, _ in resetProviderState() }
        .onReceive(NotificationCenter.default.publisher(for: CodexAccountTracker.didChange).receive(on: DispatchQueue.main)) { _ in
            codexStatus = CodexAccountTracker.shared.snapshot.status
        }
    }

    private var activationBannerSection: some View {
        let canActivate = canExplicitlyActivateSelected
        return Section {
            SettingsStatusBanner(
                symbol: "cpu",
                tone: .accent,
                headline: l10n.tr(settings.isAISkipped ? "onboarding.step1.skipped_title" : "onboarding.step1.unselected_title"),
                detail: l10n.tr("app.hint.choose_ai"),
                actionTitle: canActivate ? l10n.tr("onboarding.ai.use_model") : nil,
                actionProminent: true,
                onAction: canActivate ? {
                    _ = Self.explicitlyActivateIfAllowed(
                        settings: settings,
                        keys: keys,
                        claudeReady: claude.isReady,
                        codexStatus: codexStatus
                    )
                } : nil
            )
        }
    }

    private var canExplicitlyActivateSelected: Bool {
        Self.canExplicitlyActivate(
            settings: settings,
            keys: keys,
            claudeReady: claude.isReady,
            codexStatus: codexStatus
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

    private var providerSection: some View {
        Section {
            Picker(l10n.tr("settings.ai.provider"), selection: Binding(
                get: { settings.providerID },
                set: { settings.selectProvider($0) }
            )) {
                Text(l10n.tr("settings.ai.claude_subscription")).tag(AppSettings.claudeProviderID)
                Divider()
                ForEach(ModelPreset.all) { Text($0.localizedTitle).tag($0.id) }
            }

            if let preset = settings.apiPreset {
                UIProviderSetup(preset: preset, settings: settings, keys: keys, state: providerState)
            } else {
                Picker(l10n.tr("settings.ai.model"), selection: $settings.model) {
                    ForEach(claudeChoices) { Text($0.menuTitle).tag($0.id) }
                }
            }

            effortPickerRow
        } header: {
            Text(l10n.tr("settings.ai.model"))
        } footer: {
            SettingsFooterText(
                settings.apiPreset.map { settings.privacyNote(for: $0) }
                ?? l10n.tr("settings.ai.claude_footer")
            )
        }
    }

    @ViewBuilder
    private var effortPickerRow: some View {
        let options = settings.effortOptions
        if !options.isEmpty {
            let picker = Picker(l10n.tr("settings.ai.effort"), selection: $settings.selectedEffort) {
                ForEach(options, id: \.self) { level in
                    Text(Self.effortLabel(level)).tag(level)
                }
            }
            if options.count <= 4 {
                picker.pickerStyle(.segmented)
            } else {
                picker.pickerStyle(.menu)
            }
        }
    }

    static func effortLabel(_ level: String) -> String {
        ReasoningEffortLevel.label(level)
    }

    private var claudeSection: some View {
        Section(l10n.tr("settings.ai.claude_cli_section")) {
            UIClaudeStatusRows(claude: claude)
            TextField(l10n.tr("settings.ai.cli_path"), text: $settings.claudePath, prompt: Text(l10n.tr("settings.ai.cli_path.auto")))
                .font(.system(size: 12, design: .monospaced))
                .onSubmit { claude.recheck() }
            if !claude.isReady {
                VStack(alignment: .leading, spacing: 6) {
                    Text(l10n.tr("settings.ai.cli_signin_hint"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    UICommandSnippet(command: "claude")
                }
            }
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

    private func resetProviderState() {
        if let preset = settings.apiPreset, providerState.presetID != preset.id {
            providerState.reset(for: preset, settings: settings)
        }
    }

    private var claudeChoices: [ModelChoice] {
        ModelChoice.claude.contains { $0.id == settings.model }
            ? ModelChoice.claude
            : ModelChoice.claude + [ModelChoice.named(settings.model)]
    }
}
