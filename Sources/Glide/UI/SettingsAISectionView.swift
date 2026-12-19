import SwiftUI
import GlideCore

/// AI provider, model, reasoning effort, Claude CLI status, and custom task instructions.
struct SettingsAISectionView: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject var claude: UIClaudeStatusModel
    @ObservedObject var keys: APIKeyStore
    @ObservedObject var providerState: UIProviderSetupState
    @ObservedObject private var l10n = AppLocalization.shared

    var body: some View {
        Form {
            providerSection
            if settings.apiPreset == nil {
                claudeSection
            }
            customInstructionsSection
        }
        .settingsForm()
        .onAppear(perform: resetProviderState)
        .onChange(of: settings.providerID) { _, _ in resetProviderState() }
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
