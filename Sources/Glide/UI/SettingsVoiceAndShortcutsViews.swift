import SwiftUI
import GlideCore

/// Voice language, microphone selection, dictation behavior, accuracy, and privacy details.
struct SettingsVoiceSectionView: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject var audioDevices: AudioInputDeviceCatalog
    @ObservedObject var voiceModel: VoiceModelStore
    @ObservedObject private var l10n = AppLocalization.shared

    private var defaultLanguages: [(id: String, name: String)] {
        [
            ("", l10n.tr("settings.voice.language.system")),
            ("pl-PL", l10n.tr("settings.voice.language.pl")),
            ("en-US", l10n.tr("settings.voice.language.en_us")),
            ("en-GB", l10n.tr("settings.voice.language.en_gb")),
            ("es-ES", l10n.tr("settings.voice.language.es")),
            ("fr-FR", l10n.tr("settings.voice.language.fr")),
            ("de-DE", l10n.tr("settings.voice.language.de")),
            ("it-IT", l10n.tr("settings.voice.language.it")),
            ("pt-BR", l10n.tr("settings.voice.language.pt_br")),
            ("ja-JP", l10n.tr("settings.voice.language.ja")),
            ("ko-KR", l10n.tr("settings.voice.language.ko")),
            ("zh-CN", l10n.tr("settings.voice.language.zh_cn")),
            ("hi-IN", l10n.tr("settings.voice.language.hi")),
        ]
    }

    var body: some View {
        Form {
            recognitionSection
            inputSection
            talkSection
        }
        .settingsForm()
    }

    private var talkSection: some View {
        Section {
            SettingsVoiceModeRow(
                preview: .wave,
                key: settings.hotKey.displayName,
                title: l10n.tr(settings.pushToTalk ? "settings.voice.mode.ptt_title" : "settings.voice.mode.open_bar_title"),
                detail: l10n.tr(settings.pushToTalk ? "settings.voice.mode.ptt_detail" : "settings.voice.mode.open_bar_detail")
            )
            SettingsVoiceModeRow(
                preview: .glyphs,
                key: "⌘D",
                title: l10n.tr("settings.voice.mode.talk_title"),
                detail: l10n.format(
                    "settings.voice.mode.talk_detail",
                    settings.conversationHotKey.map { l10n.format("settings.voice.mode.talk_global_hint", $0.displayName) } ?? ""
                )
            )
            SettingsFooterText(l10n.tr("settings.voice.modes_footer"))
            Toggle(l10n.tr("settings.voice.push_to_talk"), isOn: $settings.pushToTalk)
            Picker(l10n.tr("settings.voice.commit_mode"), selection: $settings.voiceCommitMode) {
                Text(l10n.tr("settings.voice.commit_mode.auto")).tag(VoiceCommitMode.auto)
                Text(l10n.tr("settings.voice.commit_mode.fixed")).tag(VoiceCommitMode.fixed)
            }
            LabeledContent(l10n.tr(settings.voiceCommitMode == .auto ? "settings.voice.pause_limit_auto" : "settings.voice.pause_fixed")) {
                HStack(spacing: 10) {
                    Slider(value: $settings.voiceCommitPause, in: 0.4...1.5, step: 0.05)
                        .frame(maxWidth: 180)
                    Text(l10n.format("settings.voice.seconds_format", String(format: "%.2f", settings.voiceCommitPause)))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: 48, alignment: .trailing)
                }
            }
            SettingsFooterText(SettingsVoiceCopy.commitDescription(for: settings.voiceCommitMode, pause: settings.voiceCommitPause))
            Toggle(l10n.tr("settings.voice.speak_replies"), isOn: $settings.speakReplies)
        } header: {
            Text(l10n.tr("settings.voice.talk_section_header"))
        } footer: {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "menubar.rectangle")
                    .font(.system(size: 10.5))
                SettingsFooterText(SettingsVoiceCopy.menuBarNote)
            }
            .foregroundStyle(.secondary)
        }
    }

    private var inputSection: some View {
        Section {
            Picker(l10n.tr("settings.voice.language_label"), selection: $settings.voiceLocale) {
                ForEach(languages, id: \.id) { Text($0.name).tag($0.id) }
            }
            Picker(l10n.tr("settings.voice.microphone_label"), selection: microphoneSelection) {
                Text(systemMicrophoneLabel).tag("")
                if !audioDevices.devices.isEmpty {
                    Divider()
                    ForEach(audioDevices.devices) { device in
                        Text(device.name).tag(device.uid)
                    }
                }
                if !settings.voiceInputDeviceUID.isEmpty,
                   !audioDevices.devices.contains(where: { $0.uid == settings.voiceInputDeviceUID }) {
                    Text(l10n.format("settings.voice.mic_disconnected", disconnectedMicrophoneLabel))
                        .tag(settings.voiceInputDeviceUID)
                }
            }
            VoiceInputTestRow(settings: settings, model: voiceModel, audioDevices: audioDevices)
            if selectedMicrophoneIsMissing {
                LabeledContent(l10n.tr("settings.voice.mic_using_now")) {
                    Text(activeMicrophoneSummary)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.trailing)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        } header: {
            Text(l10n.tr("settings.voice.input_header"))
        } footer: {
            SettingsFooterText(l10n.tr("settings.voice.input_footer"))
        }
    }

    private var recognitionSection: some View {
        Section {
            ForEach(VoiceAccuracy.allCases) { kind in
                VoiceModelChoiceRow(settings: settings, store: voiceModel, kind: kind)
            }
            if settings.voiceAccuracy != .appleOnly {
                Toggle(l10n.tr("settings.voice.local_ptt_toggle"), isOn: $settings.localPushToTalk)
                    .disabled(voiceModel.capturing)
            }
        } header: {
            Text(l10n.tr("settings.voice.model_header"))
        } footer: {
            SettingsFooterText(SettingsVoiceCopy.privacyDescription(for: settings.voiceAccuracy))
        }
    }

    /// The chosen microphone is unplugged, so Glide falls back to another one: say which.
    private var selectedMicrophoneIsMissing: Bool {
        !settings.voiceInputDeviceUID.isEmpty
            && !audioDevices.devices.contains(where: { $0.uid == settings.voiceInputDeviceUID })
    }

    private var microphoneSelection: Binding<String> {
        Binding(
            get: { settings.voiceInputDeviceUID },
            set: { uid in
                settings.voiceInputDeviceUID = uid
                if uid.isEmpty {
                    settings.voiceInputDeviceName = ""
                } else if let device = audioDevices.devices.first(where: { $0.uid == uid }) {
                    settings.voiceInputDeviceName = device.name
                }
            }
        )
    }

    private var systemMicrophoneLabel: String {
        SettingsVoiceCopy.systemMicrophoneLabel(defaultDeviceName: audioDevices.defaultDeviceName)
    }

    private var disconnectedMicrophoneLabel: String {
        let name = settings.voiceInputDeviceName.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? settings.voiceInputDeviceUID : name
    }

    private var activeMicrophoneSummary: String {
        SettingsVoiceCopy.activeMicrophoneSummary(
            selectedUID: settings.voiceInputDeviceUID,
            savedName: settings.voiceInputDeviceName,
            devices: audioDevices.devices,
            defaultDeviceName: audioDevices.defaultDeviceName
        )
    }

    private var languages: [(id: String, name: String)] {
        defaultLanguages.contains { $0.id == settings.voiceLocale }
            ? defaultLanguages
            : defaultLanguages + [(settings.voiceLocale, Locale.current.localizedString(forIdentifier: settings.voiceLocale) ?? settings.voiceLocale)]
    }
}

/// The global shortcuts and the keys that work inside the bar.
struct SettingsShortcutsSectionView: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject var shortcuts: ShortcutCenter
    @ObservedObject private var l10n = AppLocalization.shared

    var body: some View {
        Form {
            Section {
                UIShortcutRecorderRow(
                    title: l10n.tr(settings.pushToTalk ? "settings.shortcuts.glide_ptt" : "settings.shortcuts.glide_bar"),
                    role: .glide,
                    center: shortcuts,
                    settings: settings
                )
                UIShortcutRecorderRow(
                    title: l10n.tr("settings.shortcuts.conversation"),
                    role: .conversation,
                    center: shortcuts,
                    settings: settings
                )
                UIShortcutRecorderRow(
                    title: l10n.tr("settings.shortcuts.astra_clip"),
                    role: .astraClip,
                    center: shortcuts,
                    settings: settings
                )
            } header: {
                Text(l10n.tr("settings.shortcuts.global_header"))
            } footer: {
                SettingsFooterText(l10n.tr("settings.shortcuts.global_footer"))
            }

            Section(l10n.tr("settings.shortcuts.in_bar_header")) {
                LabeledContent(l10n.tr("settings.shortcuts.in_bar.settings")) { SettingsKeycap(text: "⌘,") }
                LabeledContent(l10n.tr("settings.shortcuts.in_bar.conversation")) { SettingsKeycap(text: "⌘D") }
                LabeledContent(l10n.tr("settings.shortcuts.in_bar.cancel")) { SettingsKeycap(text: "esc") }
            }
        }
        .settingsForm()
    }
}
