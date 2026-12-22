import SwiftUI
import GlideCore

enum SettingsSidebarSaveMode: Equatable {
    case autosave
    case manualSave
    case unsavedChanges
}

/// Graphite navigation rail: the Hyperglide wordmark, evenly spaced section rows, an active pill that glides
/// to the selected row and a lighter hover pill (Avara-style), keyboard navigation (`↑`/`↓` when focused and
/// `⌘1`…`⌘7`), and quiet status dots.
struct SettingsSidebarView: View {
    @ObservedObject var navigation: SettingsNavigationModel
    @ObservedObject var settings: AppSettings
    @ObservedObject var permissions: UIPermissionMonitor
    @ObservedObject var shortcuts: ShortcutCenter
    var compact: Bool = false
    var saveMode: SettingsSidebarSaveMode = .autosave
    var onSelectSection: ((SettingsSection) -> Void)? = nil
    var onLicenses: () -> Void = {}
    var onDone: () -> Void = {}

    @FocusState private var listFocused: Bool
    @State private var hovered: SettingsSection?
    @State private var licensesHovered = false
    @State private var doneHovered = false
    @Namespace private var pills
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var l10n = AppLocalization.shared

    static func width(compact: Bool) -> CGFloat { compact ? 184 : 216 }
    private var rowHorizontalInset: CGFloat { compact ? 8 : 10 }
    private var rowIconSpacing: CGFloat { compact ? 9 : 11 }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            brandHeader

            VStack(spacing: 2) {
                ForEach(SettingsSection.allCases) { section in
                    SettingsSidebarRow(
                        section: section,
                        isSelected: navigation.selectedSection == section,
                        isHovered: hovered == section,
                        statusDot: statusDotColor(for: section),
                        compact: compact,
                        pills: pills,
                        onHover: { inside in
                            withAnimation(reduceMotion ? nil : SettingsTheme.hoverSpring) {
                                if inside { hovered = section } else if hovered == section { hovered = nil }
                            }
                        },
                        action: { select(section) }
                    )
                }
            }
            .padding(.horizontal, rowHorizontalInset)

            Spacer(minLength: 12)
            footer
        }
        .frame(width: Self.width(compact: compact))
        .frame(maxHeight: .infinity)
        .background(SettingsTheme.sidebar)
        .overlay(alignment: .trailing) {
            Rectangle().fill(SettingsTheme.hairline).frame(width: 1)
        }
        .focusable()
        .focusEffectDisabled()
        .focused($listFocused)
        .onKeyPress(.upArrow) {
            move(by: -1)
            return .handled
        }
        .onKeyPress(.downArrow) {
            move(by: 1)
            return .handled
        }
    }

    private func select(_ section: SettingsSection) {
        withAnimation(reduceMotion ? nil : SettingsTheme.selectionSpring) {
            if let onSelectSection {
                onSelectSection(section)
            } else {
                navigation.select(section, canceling: shortcuts)
            }
        }
    }

    private func move(by delta: Int) {
        select(navigation.selectedSection.stepped(by: delta))
    }

    private var brandHeader: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(SettingsBrand.wordmark)
                .font(.system(size: 13.5, weight: .bold, design: .default))
                .tracking(2.2)
                .foregroundStyle(SettingsTheme.ink)
                .lineLimit(1)
                .fixedSize()
            Text(l10n.tr("settings.sidebar.subtitle"))
                .font(.system(size: 11))
                .foregroundStyle(SettingsTheme.inkTertiary)
        }
        .padding(.horizontal, compact ? 18 : 22)
        .padding(.top, compact ? 18 : 24)
        .padding(.bottom, compact ? 16 : 22)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 2) {
            Rectangle()
                .fill(SettingsTheme.hairline)
                .frame(height: 1)
                .padding(.horizontal, 6)
                .padding(.bottom, 6)

            licensesRow

            ViewThatFits(in: .horizontal) {
                singleRowStatusAndDone
                stackedStatusAndDone
            }
        }
        .padding(.horizontal, rowHorizontalInset)
        .padding(.bottom, compact ? 10 : 12)
    }

    private var licensesRow: some View {
        Button(action: onLicenses) {
            HStack(spacing: rowIconSpacing) {
                Image(systemName: "doc.text")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(licensesHovered ? SettingsTheme.ink : SettingsTheme.inkSecondary)
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(licensesHovered ? Color.white.opacity(0.09) : SettingsTheme.well))

                Text(l10n.tr("settings.sidebar.licenses"))
                    .font(.system(size: 13, weight: .regular))
                    .foregroundStyle(licensesHovered ? SettingsTheme.ink : SettingsTheme.inkSecondary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 4)
            }
            .padding(.leading, 6)
            .padding(.trailing, 10)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                if licensesHovered {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(SettingsTheme.rowHover)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { inside in
            withAnimation(reduceMotion ? nil : SettingsTheme.hoverSpring) {
                licensesHovered = inside
            }
        }
        .help(l10n.tr("settings.sidebar.licenses.help"))
        .accessibilityLabel(l10n.tr("settings.sidebar.licenses"))
    }

    private var singleRowStatusAndDone: some View {
        HStack(alignment: .center, spacing: 0) {
            saveStatus(fontSize: 11.5, fixedWidth: true)
                .padding(.leading, 6)

            Spacer(minLength: 8)

            doneButton(fullWidth: false)
        }
        .padding(.vertical, 4)
        .frame(minHeight: 32)
    }

    private var stackedStatusAndDone: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 0) {
                saveStatus(fontSize: 12, fixedWidth: false)
                Spacer(minLength: 4)
            }
            .padding(.leading, 6)
            .padding(.trailing, 10)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)

            doneButton(fullWidth: true)
        }
    }

    private var saveStatusIconName: String {
        switch saveMode {
        case .autosave: return "checkmark"
        case .manualSave: return "hand.raised"
        case .unsavedChanges: return "pencil.circle.fill"
        }
    }

    private var saveStatusText: String {
        switch saveMode {
        case .autosave: return l10n.tr("settings.sidebar.autosave")
        case .manualSave: return l10n.tr("provider.detail.manual_save")
        case .unsavedChanges: return l10n.tr("provider.detail.unsaved_changes")
        }
    }

    private var saveStatusColor: Color {
        saveMode == .unsavedChanges ? Color.uiAccent : SettingsTheme.inkSecondary
    }

    private func saveStatus(fontSize: CGFloat, fixedWidth: Bool) -> some View {
        HStack(spacing: rowIconSpacing) {
            Image(systemName: saveStatusIconName)
                .font(.system(size: saveMode == .autosave ? 10 : 11, weight: saveMode == .autosave ? .semibold : .regular))
                .foregroundStyle(saveStatusColor)
                .frame(width: 24, height: 24)
                .accessibilityHidden(true)
            Text(saveStatusText)
                .font(.system(size: fontSize, weight: saveMode == .unsavedChanges ? .medium : .regular))
                .foregroundStyle(saveStatusColor)
                .lineLimit(1)
                .truncationMode(.tail)
                .fixedSize(horizontal: fixedWidth, vertical: false)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(saveStatusText)
    }

    private func doneButton(fullWidth: Bool) -> some View {
        Button(action: onDone) {
            Group {
                if fullWidth {
                    HStack(spacing: rowIconSpacing) {
                        Color.clear
                            .frame(width: 24, height: 24)
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(l10n.tr("settings.sidebar.done"))
                                .font(.system(size: 12.5, weight: .medium))
                                .lineLimit(1)
                            Spacer(minLength: 6)
                            SettingsKeycap(text: "esc")
                        }
                    }
                    .padding(.leading, 6)
                    .padding(.trailing, 10)
                    .padding(.vertical, 4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Text(l10n.tr("settings.sidebar.done"))
                            .font(.system(size: 11.5, weight: .medium))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                        SettingsKeycap(text: "esc")
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3.5)
                    .frame(minHeight: 26)
                }
            }
            .foregroundStyle(doneHovered ? SettingsTheme.ink : SettingsTheme.ink.opacity(0.84))
            .background(
                RoundedRectangle(cornerRadius: fullWidth ? 10 : 8, style: .continuous)
                    .fill(doneHovered ? SettingsTheme.rowHover : SettingsTheme.well)
                    .overlay(
                        RoundedRectangle(cornerRadius: fullWidth ? 10 : 8, style: .continuous)
                            .strokeBorder(SettingsTheme.hairline)
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: fullWidth ? 10 : 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .keyboardShortcut(.cancelAction) // Esc also closes
        .onHover { inside in
            withAnimation(reduceMotion ? nil : SettingsTheme.hoverSpring) {
                doneHovered = inside
            }
        }
        .help(l10n.tr("settings.sidebar.done.help"))
        .accessibilityLabel(l10n.tr("settings.sidebar.done"))
        .accessibilityHint(l10n.tr("settings.sidebar.done.help"))
    }

    private func statusDotColor(for section: SettingsSection) -> Color? {
        switch section {
        case .astraClips:
            let summary = SettingsAstraClipSummary.evaluate(settings: settings, shortcuts: shortcuts)
            switch summary.tone {
            case .ready: return .green
            case .needsSwitchToAstra, .blocked: return .uiAccent
            case .off: return nil
            }
        case .permissions:
            let missingRequired = PermissionKind.allCases.contains {
                $0.isRequired && permissions.state($0) != .granted
            }
            return missingRequired ? .orange : nil
        case .ai, .voice, .shortcuts, .commands, .behavior:
            return nil
        }
    }
}

private struct SettingsSidebarRow: View {
    let section: SettingsSection
    let isSelected: Bool
    let isHovered: Bool
    let statusDot: Color?
    let compact: Bool
    let pills: Namespace.ID
    let onHover: (Bool) -> Void
    let action: () -> Void

    @ObservedObject private var l10n = AppLocalization.shared

    var body: some View {
        Button(action: action) {
            HStack(spacing: compact ? 9 : 11) {
                Image(systemName: section.systemImage)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(isSelected ? SettingsTheme.ink : SettingsTheme.inkSecondary)
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(isSelected ? Color.white.opacity(0.09) : SettingsTheme.well))

                Text(section.title)
                    .font(.system(size: 13, weight: isSelected ? .medium : .regular))
                    .foregroundStyle(isSelected ? SettingsTheme.ink : SettingsTheme.inkSecondary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 4)

                if let statusDot {
                    Circle()
                        .fill(statusDot)
                        .frame(width: 6, height: 6)
                        .shadow(color: statusDot.opacity(0.6), radius: 3)
                }
            }
            .padding(.leading, 6)
            .padding(.trailing, 10)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background { pill }
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .keyboardShortcut(KeyEquivalent(Character("\(section.shortcutNumber)")), modifiers: .command)
        .onHover(perform: onHover)
        .accessibilityLabel(section.title)
        .accessibilityHint(L10n.format("settings.sidebar.shortcut_hint", section.subtitle, String(section.shortcutNumber)))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    @ViewBuilder
    private var pill: some View {
        ZStack {
            if isHovered && !isSelected {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(SettingsTheme.rowHover)
                    .matchedGeometryEffect(id: "hover", in: pills)
            }
            if isSelected {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(SettingsTheme.rowActive)
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.06))
                    )
                    .matchedGeometryEffect(id: "active", in: pills)
            }
        }
    }
}
