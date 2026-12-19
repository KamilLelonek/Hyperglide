import SwiftUI
import GlideCore

struct VoiceModelChoiceRow: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject var store: VoiceModelStore
    let kind: VoiceAccuracy
    @ObservedObject private var l10n = AppLocalization.shared
    private var selected: Bool { settings.voiceAccuracy == kind }
    private var supported: Bool {
        kind == .appleOnly || VoiceModelLanguages.language(forLocaleIdentifier: settings.speechLocale.identifier, model: kind) != nil
    }
    private var status: VoiceModelState {
        Self.status(for: kind, store: store)
    }

    static func status(for kind: VoiceAccuracy, store: VoiceModelStore) -> VoiceModelState {
        if store.selection == kind { return store.state }
        if store.isLoaded(kind) { return .ready }
        return store.isInstalled(kind) ? .notLoaded : .notDownloaded
    }

    var body: some View {
        let state = status
        HStack(spacing: 10) {
            Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(selected ? Color.uiAccent : Color.secondary)
                .accessibilityLabel(l10n.tr(selected ? "voice.model.selected_a11y" : "voice.model.a11y"))
            VStack(alignment: .leading, spacing: 3) {
                Text(kind.displayName).fontWeight(.medium)
                Text(detail(state)).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if case .downloading(let fraction) = state {
                    ProgressView(value: fraction).progressViewStyle(.linear)
                }
            }
            Spacer(minLength: 4)
            if let title = actionTitle(state) {
                Button(title) {
                    if state.isBusy {
                        store.cancelPreparation()
                    } else {
                        MicrophoneCheck.shared.cancel()
                        if !selected { settings.voiceAccuracy = kind }
                        store.select(kind)
                        store.prepare(allowDownload: true)
                    }
                }
                .disabled(!supported || store.capturing || (!selected && store.state.isBusy))
                .accessibilityLabel("\(title) · \(kind.displayName)")
            }
        }
    }

    private func detail(_ state: VoiceModelState) -> String {
        if kind == .appleOnly { return l10n.tr("voice.model.detail.apple") }
        guard supported else { return l10n.tr("voice.model.detail.unsupported") }
        switch state {
        case .notDownloaded: return l10n.format("voice.model.detail.not_downloaded", kind.downloadSize ?? "")
        case .notLoaded: return l10n.tr("voice.model.detail.installed")
        case .downloading(let fraction): return l10n.format("voice.model.detail.downloading", String(Int(fraction * 100)))
        case .preparing: return l10n.tr("voice.model.detail.preparing")
        case .ready: return l10n.tr("voice.model.detail.ready")
        case .failed(let reason): return reason
        }
    }

    private func actionTitle(_ state: VoiceModelState) -> String? {
        if kind == .appleOnly { return selected ? nil : l10n.tr("voice.model.action.select") }
        guard supported else { return nil }
        switch state {
        case .notDownloaded: return l10n.tr("voice.model.action.download_use")
        case .notLoaded: return l10n.tr(selected ? "voice.model.action.load" : "voice.model.action.select")
        case .downloading, .preparing: return l10n.tr("voice.model.action.cancel")
        case .failed: return l10n.tr("voice.model.action.retry")
        case .ready: return selected ? nil : l10n.tr("voice.model.action.select")
        }
    }
}

struct VoiceInputTestRow: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject var model: VoiceModelStore
    @ObservedObject var audioDevices: AudioInputDeviceCatalog
    @ObservedObject private var probe = MicrophoneCheck.shared
    @ObservedObject private var l10n = AppLocalization.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Button(l10n.tr(probe.phase == .idle ? "mic_check.button.idle" : probe.phase == .recording ? "mic_check.button.recording" : "mic_check.button.cancel")) {
                    switch probe.phase {
                    case .idle: probe.start(settings: settings, model: model)
                    case .recording: probe.finish(settings: settings, model: model)
                    default: probe.cancel()
                    }
                }
                .disabled(model.capturing)
                ProgressView(value: Double(probe.level)).progressViewStyle(.linear)
                    .accessibilityLabel(l10n.tr("mic_check.level_a11y"))
                Button { audioDevices.refresh() } label: { Image(systemName: "arrow.clockwise") }
                    .help(l10n.tr("mic_check.refresh_help")).accessibilityLabel(l10n.tr("mic_check.refresh_a11y"))
            }
            if !probe.message.isEmpty {
                Text(probe.message).font(.callout).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
        }
        .onChange(of: settings.voiceInputDeviceUID) { _, _ in probe.cancel() }
        .onChange(of: audioDevices.devices) { _, _ in if probe.phase == .recording { probe.cancel() } }
        .onDisappear { probe.cancel() }
    }
}
