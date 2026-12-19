import AppKit
import SwiftUI
import GlideCore

/// One spoken phrase in the Commands cheat sheet. `sample` is a full utterance the real parsers
/// (`LocalCommand.recognize`) turn into `expected`, so the sheet can't drift from what Glide understands.
struct SettingsCommandEntry: Identifiable, Equatable {
    let id: String
    /// What the sheet shows.
    let phrase: String
    /// What a click puts on the clipboard (a prefix for commands that take dictated text).
    let copyText: String
    /// What the command does, in a few Polish words.
    let detail: String
    /// A complete utterance for this command.
    let sample: String
    let expected: LocalCommand
    /// Glide asks before running it (starting a recording).
    var needsConfirmation: Bool = false
}

struct SettingsCommandGroup: Identifiable, Equatable {
    let id: String
    let title: String
    let systemImage: String
    let entries: [SettingsCommandEntry]
}

/// The Polish voice commands Glide handles locally, grouped for scanning.
enum SettingsCommandCatalog {
    static var groups: [SettingsCommandGroup] {
        [
            SettingsCommandGroup(id: "model", title: L10n.tr("settings.commands.group.model"), systemImage: "cpu", entries: [
                // Same id as `AppSettings.astraClipModelID` (main-actor isolated, so spelled out here; a test checks it).
                entry("astra", "Przełącz na Astrę", L10n.tr("settings.commands.detail.astra"),
                      .glide(.selectModel("codex/gpt-6.3-astra"))),
                entry("sonnet", "Wróć do Sonneta", L10n.tr("settings.commands.detail.sonnet"), .glide(.selectModel("sonnet"))),
                entry("opus", "Przełącz na Opusa", L10n.tr("settings.commands.detail.opus"), .glide(.selectModel("opus"))),
                entry("effort", "Ustaw poziom rozumowania na wysoki", L10n.tr("settings.commands.detail.effort"), .glide(.effort("high"))),
            ]),
            SettingsCommandGroup(id: "notes", title: L10n.tr("settings.commands.group.notes"), systemImage: "bookmark", entries: [
                entry("saveScreen", "Zapisz to", L10n.tr("settings.commands.detail.save_screen"), .glide(.note(.save(.screen, "")))),
                SettingsCommandEntry(
                    id: "annotateScreen", phrase: "Zapisz to z notatką…", copyText: "Zapisz to z notatką: ",
                    detail: L10n.tr("settings.commands.detail.annotate_screen"),
                    sample: "Zapisz to z notatką: dobry montaż", expected: .glide(.note(.save(.screen, "dobry montaż")))),
                SettingsCommandEntry(
                    id: "note", phrase: "Zapisz notatkę…", copyText: "Zapisz notatkę: ",
                    detail: L10n.tr("settings.commands.detail.note"),
                    sample: "Zapisz notatkę: nowy odcinek", expected: .glide(.note(.save(.text, "nowy odcinek")))),
                entry("quote", "Zapisz zaznaczenie", L10n.tr("settings.commands.detail.quote"), .glide(.note(.save(.selection, "")))),
                entry("paste", "Zapisz schowek", L10n.tr("settings.commands.detail.paste"), .glide(.note(.save(.clipboard, "")))),
                entry("recall", "Skopiuj ostatnią notatkę", L10n.tr("settings.commands.detail.recall"), .glide(.note(.copyLatest))),
                entry("show", "Pokaż notatki", L10n.tr("settings.commands.detail.show"), .glide(.note(.show))),
            ]),
            SettingsCommandGroup(id: "t3", title: L10n.tr("settings.commands.group.t3"), systemImage: "chevron.left.forwardslash.chevron.right", entries: [
                entry("openT3", "Otwórz T3 Code", L10n.tr("settings.commands.detail.open_t3"), .glide(.openT3)),
                SettingsCommandEntry(
                    id: "draftT3", phrase: "Wpisz w T3 Code: …", copyText: "Wpisz w T3 Code: ",
                    detail: L10n.tr("settings.commands.detail.draft_t3"),
                    sample: "Wpisz w T3 Code: popraw testy", expected: .glide(.draftT3("popraw testy"))),
            ]),
            SettingsCommandGroup(id: "recording", title: L10n.tr("settings.commands.group.recording"), systemImage: "record.circle", entries: [
                entry("start", "Rozpocznij nagrywanie", L10n.tr("settings.commands.detail.start"),
                      .screenStudio(.start), confirm: true),
                entry("marker", "Dodaj marker", L10n.tr("settings.commands.detail.marker"), .screenStudio(.marker)),
                entry("pause", "Wstrzymaj nagrywanie", L10n.tr("settings.commands.detail.pause"), .screenStudio(.pause)),
                entry("resume", "Wznów nagrywanie", L10n.tr("settings.commands.detail.resume"), .screenStudio(.resume)),
                entry("finish", "Zakończ nagrywanie", L10n.tr("settings.commands.detail.finish"), .screenStudio(.finish)),
                entry("status", "Status nagrywania", L10n.tr("settings.commands.detail.status"), .screenStudio(.status)),
            ]),
            SettingsCommandGroup(id: "bar", title: L10n.tr("settings.commands.group.bar"), systemImage: "rectangle.bottomhalf.inset.filled", entries: [
                entry("openSettings", "Otwórz ustawienia Hyperglide", L10n.tr("settings.commands.detail.open_settings"), .settings),
                entry("newConversation", "Nowy wątek", L10n.tr("settings.commands.detail.new_conversation"), .glide(.newConversation)),
                entry("startConversation", "Włącz rozmowę", L10n.tr("settings.commands.detail.start_conversation"), .glide(.conversation(true))),
                entry("endConversation", "Zakończ rozmowę", L10n.tr("settings.commands.detail.end_conversation"), .glide(.conversation(false))),
                entry("hideBar", "Ukryj pasek", L10n.tr("settings.commands.detail.hide_bar"), .glide(.hideBar)),
                entry("clearDrawings", "Wyczyść adnotacje", L10n.tr("settings.commands.detail.clear_drawings"), .glide(.clearDrawings)),
                entry("help", "Pokaż komendy", L10n.tr("settings.commands.detail.help"), .help),
            ]),
        ]
    }

    static var allEntries: [SettingsCommandEntry] { groups.flatMap(\.entries) }
    static var targets: [SettingsCommandEntry] {
        allEntries + [
            ("low", "niski"), ("medium", "średni"), ("xhigh", "bardzo wysoki"),
            ("ultra", "ultra"), ("persistent", "persistent"), ("max", "maksymalny")
        ].map { entry("effort-\($0.0)", "Ustaw poziom rozumowania na \($0.1)", L10n.tr("settings.commands.detail.effort_target"), .glide(.effort($0.0))) }
    }

    private static func entry(_ id: String, _ phrase: String, _ detail: String, _ expected: LocalCommand,
                              confirm: Bool = false) -> SettingsCommandEntry {
        SettingsCommandEntry(id: id, phrase: phrase, copyText: phrase, detail: detail,
                             sample: phrase, expected: expected, needsConfirmation: confirm)
    }
}

/// Copies a command to the clipboard and keeps a short confirmation on screen. It never runs the command.
@MainActor
final class SettingsCommandClipboard: ObservableObject {
    @Published private(set) var lastCopiedID: String?
    @Published private(set) var toast: String?

    private let write: @MainActor (String) -> Void
    private let toastDuration: Duration
    private var clearTask: Task<Void, Never>?

    init(toastDuration: Duration = .seconds(2),
         write: @escaping @MainActor (String) -> Void = SettingsCommandClipboard.writeToPasteboard) {
        self.write = write
        self.toastDuration = toastDuration
    }

    func copy(_ entry: SettingsCommandEntry) {
        write(entry.copyText)
        lastCopiedID = entry.id
        toast = L10n.format("settings.commands.toast.copied", entry.phrase)
        clearTask?.cancel()
        let duration = toastDuration
        clearTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled else { return }
            self?.toast = nil
            self?.lastCopiedID = nil
        }
    }

    static func writeToPasteboard(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }
}

/// The Commands cheat sheet: grouped Polish phrases, a click copies one.
struct SettingsCommandsSectionView: View {
    @ObservedObject var settings: AppSettings
    var compact: Bool = false
    @State private var edited: CommandAlias?
    @State private var deleting: CommandAlias?
    @State private var sample = ""
    @StateObject private var clipboard = SettingsCommandClipboard()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var l10n = AppLocalization.shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text(l10n.tr("settings.commands.my_commands")).font(.headline)
                        Spacer()
                        Button(l10n.tr("settings.commands.add"), systemImage: "plus") { edited = CommandAlias() }
                    }
                    ForEach(settings.commandAliases) { alias in
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(alias.phrase + (alias.acceptsText ? "…" : "")).fontWeight(.medium)
                                Text(alias.title).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                            }
                            Spacer(minLength: 4)
                            Button { edited = alias } label: { Image(systemName: "pencil") }
                                .help(l10n.tr("settings.commands.edit.help")).accessibilityLabel(l10n.format("settings.commands.edit.a11y", alias.phrase))
                            Button { deleting = alias } label: { Image(systemName: "trash") }
                                .help(l10n.tr("settings.commands.delete.help")).accessibilityLabel(l10n.format("settings.commands.delete.a11y", alias.phrase))
                        }.padding(.vertical, 3)
                    }
                    TextField(l10n.tr("settings.commands.test_placeholder"), text: $sample)
                        .textFieldStyle(.roundedBorder)
                    Text(sample.isEmpty ? l10n.tr("settings.commands.test_hint")
                                        : settings.commandPreview(for: sample))
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                .padding(14).background(SettingsCardBackground())
                ForEach(SettingsCommandCatalog.groups) { group in
                    SettingsCommandGroupCard(group: group, compact: compact, clipboard: clipboard) {
                        edited = CommandAlias(targetID: $0.id)
                    }
                }
                Text(l10n.tr("settings.commands.footer"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(SettingsTheme.inkTertiary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4)
            }
            .padding(.horizontal, compact ? 16 : 26)
            .padding(.top, 6)
            .padding(.bottom, 56)
        }
        .scrollIndicators(.automatic)
        .sheet(item: $edited) { alias in
            CommandAliasEditor(settings: settings, alias: alias)
        }
        .alert(l10n.tr("settings.commands.delete_alert.title"), isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }
        ), presenting: deleting) { alias in
            Button(l10n.tr("settings.commands.delete_alert.delete"), role: .destructive) { settings.commandAliases.removeAll { $0.id == alias.id } }
            Button(l10n.tr("settings.commands.delete_alert.cancel"), role: .cancel) {}
        } message: { alias in Text(alias.phrase) }
        .overlay(alignment: .bottom) {
            if let toast = clipboard.toast {
                SettingsCopyToast(text: toast)
                    .padding(.bottom, 16)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
        }
        .animation(reduceMotion ? nil : SettingsTheme.selectionSpring, value: clipboard.toast)
    }
}

private struct SettingsCommandGroupCard: View {
    let group: SettingsCommandGroup
    let compact: Bool
    @ObservedObject var clipboard: SettingsCommandClipboard
    let customize: (SettingsCommandEntry) -> Void

    @State private var hoveredID: String?
    @Namespace private var hoverSpace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var l10n = AppLocalization.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                Image(systemName: group.systemImage)
                    .font(.system(size: 10.5, weight: .medium))
                Text(group.title.uppercased())
                    .font(.system(size: 10.5, weight: .semibold))
                    .tracking(0.8)
            }
            .foregroundStyle(SettingsTheme.inkTertiary)
            .padding(.horizontal, 6)

            VStack(spacing: 2) {
                ForEach(group.entries) { entry in
                    HStack(spacing: 3) {
                        row(entry)
                        Button { customize(entry) } label: {
                            Image(systemName: "plus.circle").frame(width: 26, height: 26)
                        }.buttonStyle(.plain).foregroundStyle(.secondary)
                            .help(l10n.tr("settings.commands.add_custom_help"))
                            .accessibilityLabel(l10n.format("settings.commands.add_custom_a11y", entry.phrase))
                    }
                }
            }
            .padding(5)
            .background(SettingsCardBackground())
        }
    }

    private func row(_ entry: SettingsCommandEntry) -> some View {
        let copied = clipboard.lastCopiedID == entry.id
        let hovered = hoveredID == entry.id
        return Button { clipboard.copy(entry) } label: {
            HStack(alignment: compact ? .top : .center, spacing: 10) {
                if compact {
                    VStack(alignment: .leading, spacing: 2) {
                        phraseLabel(entry)
                        detailLabel(entry)
                    }
                } else {
                    phraseLabel(entry)
                    Spacer(minLength: 12)
                    detailLabel(entry)
                }
                if compact { Spacer(minLength: 6) }
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(copied ? Color.green : SettingsTheme.inkTertiary)
                    .opacity(copied || hovered ? 1 : 0)
                    .frame(width: 16)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, compact ? 8 : 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                if hovered {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(SettingsTheme.rowHover)
                        .matchedGeometryEffect(id: "hover", in: hoverSpace)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside in
            withAnimation(reduceMotion ? nil : SettingsTheme.hoverSpring) {
                if inside { hoveredID = entry.id } else if hoveredID == entry.id { hoveredID = nil }
            }
        }
        .help(l10n.format("settings.commands.copy_help", entry.copyText.trimmingCharacters(in: .whitespaces)))
        .accessibilityLabel(entry.phrase)
        .accessibilityHint(l10n.format("settings.commands.copy_a11y_hint", entry.detail))
    }

    private func phraseLabel(_ entry: SettingsCommandEntry) -> some View {
        HStack(spacing: 7) {
            Text("„\(entry.phrase)”")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(SettingsTheme.ink)
                .lineLimit(1)
            if entry.needsConfirmation {
                SettingsBadgePill(text: l10n.tr("settings.commands.confirmation_badge"), tone: .accent)
            }
        }
    }

    private func detailLabel(_ entry: SettingsCommandEntry) -> some View {
        Text(entry.detail)
            .font(.system(size: 11.5))
            .foregroundStyle(SettingsTheme.inkSecondary)
            .lineLimit(1)
            .truncationMode(.tail)
    }
}

struct CommandAliasEditor: View {
    @ObservedObject var settings: AppSettings
    @State var alias: CommandAlias
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var l10n = AppLocalization.shared

    var body: some View {
        let problem = alias.problem(among: settings.commandAliases)
        VStack(alignment: .leading, spacing: 14) {
            Text(l10n.tr(settings.commandAliases.contains { $0.id == alias.id } ? "settings.alias.edit_title" : "settings.alias.new_title"))
                .font(.title2.bold())
            TextField(l10n.tr("settings.alias.phrase_placeholder"), text: $alias.phrase).textFieldStyle(.roundedBorder)
            Picker(l10n.tr("settings.alias.action_picker"), selection: $alias.targetID) {
                Text(l10n.tr("settings.alias.custom_assistant")).tag(CommandAlias.agent)
                Divider()
                ForEach(SettingsCommandCatalog.targets) { entry in Text(entry.phrase).tag(entry.id) }
            }
            if alias.targetID == CommandAlias.agent {
                TextField(l10n.tr("settings.alias.instruction_placeholder"), text: $alias.instruction, axis: .vertical)
                    .textFieldStyle(.roundedBorder).lineLimit(2...5)
                Text(l10n.tr("settings.alias.instruction_note"))
                    .font(.callout).foregroundStyle(.secondary)
            } else if let target = alias.target {
                Text(l10n.tr(target.needsConfirmation ? "settings.alias.confirm_note"
                     : alias.acceptsText ? "settings.alias.tail_note"
                     : "settings.alias.whole_note"))
                    .font(.callout).foregroundStyle(.secondary)
            }
            if let problem, !alias.phrase.isEmpty {
                Text(problem).foregroundStyle(Color.uiAccent).font(.callout)
            }
            HStack {
                Spacer()
                Button(l10n.tr("settings.alias.cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(l10n.tr("settings.alias.save")) { settings.saveAlias(alias); dismiss() }
                    .keyboardShortcut(.defaultAction).disabled(problem != nil)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(24).frame(width: 430).preferredColorScheme(.dark)
    }
}

private struct SettingsCopyToast: View {
    let text: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(Color.green)
            Text(text)
                .foregroundStyle(SettingsTheme.ink)
                .lineLimit(1)
        }
        .font(.system(size: 12, weight: .medium))
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(
            Capsule(style: .continuous)
                .fill(SettingsTheme.elevated)
                .overlay(Capsule(style: .continuous).strokeBorder(SettingsTheme.hairline))
                .shadow(color: .black.opacity(0.45), radius: 14, y: 6)
        )
        .accessibilityElement(children: .combine)
    }
}
