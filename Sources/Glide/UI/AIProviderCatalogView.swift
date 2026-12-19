import SwiftUI
import GlideCore

/// Dark rounded provider row matching `SettingsTheme` and the approved provider mockup:
/// leading icon, provider name + status badge & model detail, and an optional orange right-side action.
struct AIProviderConnectionRow: View {
    let entry: ProviderCatalogEntry
    let status: AIProviderRowStatus
    var isSelected: Bool = false
    let action: () -> Void

    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            ViewThatFits(in: .horizontal) {
                horizontalContent
                compactContent
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(isSelected ? SettingsTheme.rowActive : (hovered ? SettingsTheme.rowHover : SettingsTheme.card))
                    .overlay(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .strokeBorder(isSelected ? Color.uiAccent.opacity(0.45) : SettingsTheme.hairline)
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { inside in
            withAnimation(reduceMotion ? nil : SettingsTheme.hoverSpring) {
                hovered = inside
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(entry.localizedTitle), \(status.badgeText)")
        .accessibilityValue(status.detailText)
        .accessibilityHint(status.actionTitle)
    }

    private var horizontalContent: some View {
        HStack(alignment: .center, spacing: 11) {
            iconBadge
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(entry.localizedTitle)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(SettingsTheme.ink)
                        .lineLimit(1)
                    SettingsBadgePill(text: status.badgeText, tone: status.tone)
                }
                Text(status.detailText)
                    .font(.system(size: 11.5))
                    .foregroundStyle(SettingsTheme.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 10)
            actionLabel
        }
    }

    private var compactContent: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                iconBadge
                VStack(alignment: .leading, spacing: 3) {
                    Text(entry.localizedTitle)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(SettingsTheme.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    SettingsBadgePill(text: status.badgeText, tone: status.tone)
                }
                Spacer(minLength: 0)
            }
            Text(status.detailText)
                .font(.system(size: 11.5))
                .foregroundStyle(SettingsTheme.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer(minLength: 0)
                actionLabel
            }
        }
    }

    private var iconBadge: some View {
        Image(systemName: entry.systemImage)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(status.actionProminent ? Color.uiAccent : SettingsTheme.inkSecondary)
            .frame(width: 28, height: 28)
            .background(Circle().fill(status.actionProminent ? Color.uiAccent.opacity(0.14) : SettingsTheme.well))
            .accessibilityHidden(true)
    }

    private var actionLabel: some View {
        HStack(spacing: 5) {
            Text(status.actionTitle)
                .font(.system(size: 11.5, weight: .semibold))
                .lineLimit(1)
            Image(systemName: "chevron.right")
                .font(.system(size: 9.5, weight: .semibold))
                .accessibilityHidden(true)
        }
        .foregroundStyle(status.actionProminent ? Color.black.opacity(0.9) : Color.uiAccent)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(
            Capsule(style: .continuous)
                .fill(status.actionProminent ? Color.uiAccent : Color.uiAccent.opacity(0.13))
        )
        .fixedSize()
    }
}

/// Five-path provider catalog shared by Settings → AI ("Add provider") and onboarding.
struct AIProviderCatalogView: View {
    @ObservedObject var center: AIProviderCenterState
    var selectedID: String? = nil
    let onSelectProvider: (String) -> Void
    @ObservedObject private var l10n = AppLocalization.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(ProviderCatalogPath.allCases) { path in
                VStack(alignment: .leading, spacing: 6) {
                    pathHeader(path)
                    VStack(spacing: 6) {
                        ForEach(ProviderCatalog.entries(in: path)) { entry in
                            AIProviderConnectionRow(
                                entry: entry,
                                status: center.rowStatus(for: entry),
                                isSelected: selectedID == entry.id,
                                action: { onSelectProvider(entry.id) }
                            )
                        }
                    }
                    if path == .apiKey {
                        Button {
                            center.focusCatalogPath(.customServer)
                            onSelectProvider(ModelPreset.customOpenAI.id)
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "server.rack")
                                    .font(.system(size: 11))
                                Text(l10n.tr("provider.catalog.api_custom_link"))
                                    .font(.system(size: 11.5, weight: .medium))
                            }
                            .foregroundStyle(Color.uiAccent)
                        }
                        .buttonStyle(.plain)
                        .padding(.top, 2)
                        .accessibilityHint(l10n.tr("provider.catalog.path.custom_server.subtitle"))
                    }
                }
            }
        }
    }

    private func pathHeader(_ path: ProviderCatalogPath) -> some View {
        HStack(spacing: 7) {
            Image(systemName: path.systemImage)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(center.focusedPath == path ? Color.uiAccent : SettingsTheme.inkSecondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(path.title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(SettingsTheme.ink)
                Text(path.subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(SettingsTheme.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.top, 2)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}
