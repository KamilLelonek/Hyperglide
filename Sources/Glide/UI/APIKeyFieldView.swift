import SwiftUI
import GlideCore

/// What the API key field says about the saved key, and what can be done about it. Never holds the key.
struct APIKeyFieldDisplay: Equatable {
    enum Action: Equatable {
        case tryAgain
        /// Allow the saved key for the address entered now.
        case allowAddress
        case remove

        var title: String {
            switch self {
            case .tryAgain: return L10n.tr("provider.key.try_again")
            case .allowAddress: return L10n.tr("provider.key.allow")
            case .remove: return L10n.tr("provider.ui.remove_key")
            }
        }
    }

    let title: String
    let detail: String
    let symbol: String
    let tone: SettingsBadgeTone
    let actions: [Action]
    /// Shows the fixed mask: there is a key, whatever its length.
    let showsMask: Bool
    let acceptsKey: Bool

    /// - Parameter address: where requests go now; nil until one is entered.
    init(status: APIKeyStatus, presetID: String, address: KeyBinding?, requiresKey: Bool) {
        let target = address?.address ?? ""
        switch status {
        case .environment:
            title = L10n.format("provider.ui.env_key", APIKeyStore.environmentVariable(for: presetID))
            detail = L10n.tr("provider.key.environment.detail")
            (symbol, tone, actions, showsMask, acceptsKey) = ("terminal", .neutral, [], false, false)
        case .absent:
            title = L10n.tr(requiresKey ? "provider.key.absent" : "provider.key.absent_optional")
            if address == nil {
                detail = L10n.tr("provider.key.no_address")
            } else if requiresKey {
                detail = L10n.format("provider.key.absent.detail", target)
            } else {
                detail = L10n.tr("provider.ui.key_optional")
            }
            (symbol, tone, actions, showsMask, acceptsKey) = ("key", requiresKey ? .warning : .neutral, [], false, address != nil)
        case .present:
            title = L10n.tr("provider.ui.saved_keychain")
            detail = L10n.format("provider.key.present.detail", target)
            (symbol, tone, actions, showsMask, acceptsKey) = ("checkmark.circle.fill", .positive, [.remove], true, true)
        case .unreadable:
            title = L10n.tr("provider.key.unreadable")
            detail = L10n.tr("provider.key.unreadable.detail")
            (symbol, tone, actions, showsMask, acceptsKey) = ("exclamationmark.triangle.fill", .warning, [.tryAgain, .remove], false, address != nil)
        case let .otherAddress(saved):
            if let saved, address != nil {
                title = L10n.tr("provider.key.other_address")
                detail = L10n.format("provider.key.other_address.detail", saved.address, target)
            } else if address != nil {
                title = L10n.tr("provider.key.unknown_address")
                detail = L10n.format("provider.key.unknown_address.detail", target)
            } else {
                title = L10n.tr("provider.key.other_address")
                detail = L10n.tr("provider.key.no_address")
            }
            (symbol, tone, showsMask, acceptsKey) = ("exclamationmark.shield.fill", .warning, true, address != nil)
            actions = address == nil ? [.remove] : [.allowAddress, .remove]
        }
    }
}

extension APIKeyChange {
    /// Why the key didn't change, for the user; nil when it did.
    var problem: String? {
        switch self {
        case .done: return nil
        case .inUse: return L10n.tr("provider.key.in_use")
        case .noAddress: return L10n.tr("provider.key.no_address")
        case .changedMeanwhile: return L10n.tr("provider.key.changed_meanwhile")
        case .keychainRefused: return L10n.tr("provider.ui.keychain_save_failed")
        }
    }
}

/// The API key of one provider: whether there is one and which address it goes to, a protected field for a new
/// one, and Try again, Remove and "use it with this address" where they apply. A saved key is never shown,
/// not even in part, and can't be copied.
struct APIKeyFieldView: View {
    let preset: ModelPreset
    let address: URL?
    let requiresKey: Bool
    let compact: Bool
    @ObservedObject var keys: APIKeyStore
    @ObservedObject var state: UIProviderSetupState
    /// Stores the address being typed before a key is saved for it; false when it can't be.
    let commitAddress: @MainActor () -> Bool
    /// The address as stored, after `commitAddress`.
    let currentAddress: @MainActor () -> URL?
    let onChanged: @MainActor () -> Void

    /// The pair of addresses a confirmation is about. The consent covers nothing else.
    private struct AddressChange {
        let saved: KeyBinding?
        let address: URL
        let target: KeyBinding
    }

    @State private var confirmsRemoval = false
    @State private var confirmsAddress = false
    @State private var addressChange: AddressChange?
    @ObservedObject private var l10n = AppLocalization.shared

    private var status: APIKeyStatus { keys.status(for: preset.id, address: address) }

    private var display: APIKeyFieldDisplay {
        APIKeyFieldDisplay(status: status, presetID: preset.id,
                           address: address.flatMap { KeyBinding(provider: preset.id, url: $0) }, requiresKey: requiresKey)
    }

    private var draftIsEmpty: Bool { state.keyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        let display = self.display
        VStack(alignment: .leading, spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    heading(display, wraps: false)
                    Spacer(minLength: 8)
                    HStack(spacing: 8) { actionButtons(display) }
                }
                VStack(alignment: .leading, spacing: 8) {
                    heading(display, wraps: true)
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) { actionButtons(display) }
                        VStack(alignment: .leading, spacing: 6) { actionButtons(display) }
                    }
                }
            }
            Text(display.detail)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            if status != .environment { field(display) }
            if let problem = state.keyChange?.problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let url = preset.keyHelpURL {
                Link(l10n.tr("provider.ui.get_key"), destination: url)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color.uiAccent)
            }
        }
        .padding(compact ? 10 : 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(compact ? Color.primary.opacity(0.05) : SettingsTheme.well)
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(compact ? Color.primary.opacity(0.08) : SettingsTheme.hairline)
                )
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel(l10n.tr("provider.ui.api_key"))
        .confirmationDialog(l10n.format("provider.key.remove.title", preset.localizedTitle),
                            isPresented: $confirmsRemoval, titleVisibility: .visible) {
            Button(l10n.tr("provider.ui.remove_key"), role: .destructive) { finish(keys.remove(preset.id)) }
            Button(l10n.tr("provider.key.cancel"), role: .cancel) {}
        } message: {
            Text(l10n.tr("provider.key.remove.message"))
        }
        .confirmationDialog(l10n.tr("provider.key.allow.title"), isPresented: $confirmsAddress,
                            titleVisibility: .visible, presenting: addressChange) { change in
            Button(l10n.tr("provider.key.allow.confirm")) { allow(change) }
            Button(l10n.tr("provider.key.cancel"), role: .cancel) {}
        } message: { change in
            Text(l10n.format("provider.key.allow.message",
                             change.saved?.address ?? l10n.tr("provider.key.allow.unknown"), change.target.address))
        }
    }

    private func heading(_ display: APIKeyFieldDisplay, wraps: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: display.symbol)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(display.tone.foreground)
                .frame(width: 22, height: 22)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text(l10n.tr("provider.ui.api_key"))
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.primary)
                    if display.showsMask {
                        Text(verbatim: "••••••••")
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                    }
                }
                Text(display.title)
                    .font(.system(size: 11.5))
                    .foregroundStyle(display.tone.foreground)
            }
            .lineLimit(wraps ? nil : 1)
            .fixedSize(horizontal: !wraps, vertical: true)
            .accessibilityElement(children: .combine)
        }
    }

    private func actionButtons(_ display: APIKeyFieldDisplay) -> some View {
        ForEach(Array(display.actions.enumerated()), id: \.offset) { _, action in
            Group {
                if action == .remove {
                    Button(action.title) { perform(action) }.buttonStyle(.bordered)
                } else {
                    Button(action.title) { perform(action) }.buttonStyle(.borderedProminent).tint(Color.uiAccent)
                }
            }
            .controlSize(.small)
            .fixedSize()
        }
    }

    private func field(_ display: APIKeyFieldDisplay) -> some View {
        HStack(spacing: 8) {
            SecureField(l10n.tr("provider.ui.api_key"), text: $state.keyDraft, prompt: Text(placeholder(display)))
                .labelsHidden()
                .multilineTextAlignment(.leading)
                .textFieldStyle(.roundedBorder)
                .onSubmit(save)
                .accessibilityHint(display.detail)
            Group {
                if draftIsEmpty {
                    Button(l10n.tr("provider.ui.save"), action: save).buttonStyle(.bordered)
                } else {
                    Button(l10n.tr("provider.ui.save"), action: save).buttonStyle(.borderedProminent).tint(Color.uiAccent)
                }
            }
            .disabled(draftIsEmpty || !display.acceptsKey)
        }
        .disabled(!display.acceptsKey && draftIsEmpty)
    }

    private func placeholder(_ display: APIKeyFieldDisplay) -> String {
        if display.showsMask { return l10n.tr("provider.ui.key_replace_placeholder") }
        return l10n.tr(requiresKey ? "provider.ui.key_paste_placeholder" : "provider.ui.key_optional_placeholder")
    }

    private func perform(_ action: APIKeyFieldDisplay.Action) {
        switch action {
        case .tryAgain:
            state.keyChange = nil
            keys.retry(preset.id)
            announce()
        case .remove:
            confirmsRemoval = true
        case .allowAddress:
            guard case let .otherAddress(saved) = status, let address,
                  let target = KeyBinding(provider: preset.id, url: address) else { return }
            addressChange = AddressChange(saved: saved, address: address, target: target)
            confirmsAddress = true
        }
    }

    private func allow(_ change: AddressChange) {
        guard currentAddress().flatMap({ KeyBinding(provider: preset.id, url: $0) }) == change.target else {
            return finish(.changedMeanwhile)
        }
        finish(keys.allow(change.address, for: preset.id, insteadOf: change.saved))
    }

    private func save() {
        guard !draftIsEmpty else { return }
        guard commitAddress() else { return }
        let outcome = keys.save(state.keyDraft, for: preset.id, address: currentAddress())
        if outcome == .done { state.keyDraft = "" }
        finish(outcome)
    }

    private func finish(_ outcome: APIKeyChange) {
        state.keyChange = outcome
        if outcome == .done { onChanged() }
        announce()
    }

    private func announce() {
        AccessibilityNotification.Announcement(state.keyChange?.problem ?? display.title).post()
    }
}
