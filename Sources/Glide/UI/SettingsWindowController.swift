import AppKit
import SwiftUI
import GlideCore

/// The Settings window: a sidebar-navigated SwiftUI interface bound directly to `AppSettings`.
/// Always dark graphite (`darkAqua`), whatever the system appearance.
@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    /// Size of a first-time window.
    static let defaultContentSize = NSSize(width: 860, height: 660)
    /// Smallest content size. A saved frame below it (from an older, smaller window) is enlarged on show.
    static let minimumContentSize = NSSize(width: 640, height: 500)

    private let window: UIEditableWindow
    private let permissionMonitor: UIPermissionMonitor
    private let claudeStatus: UIClaudeStatusModel
    private let audioDevices: AudioInputDeviceCatalog
    private let shortcuts: ShortcutCenter
    private let loginItem: LoginItemController
    private let navigation = SettingsNavigationModel()
    private var hasBeenShown = false
    private let autosavesFrame: Bool

    /// `autosavesFrame: false` (debug snapshots) leaves the user's saved window frame alone.
    /// `shortcuts` registers changed shortcuts; nil (snapshots) accepts them without registering anything.
    init(settings: AppSettings, claudeStatus: @escaping () async -> ClaudeStatus, permissions: PermissionsProviding,
         shortcuts: ShortcutCenter? = nil, loginItem: LoginItemController? = nil,
         onLicenses: @escaping () -> Void = {}, autosavesFrame: Bool = true) {
        self.autosavesFrame = autosavesFrame
        permissionMonitor = UIPermissionMonitor(permissions: permissions)
        self.claudeStatus = UIClaudeStatusModel(fetch: claudeStatus)
        self.audioDevices = AudioInputDeviceCatalog()
        let activeShortcuts = shortcuts ?? ShortcutCenter(settings: settings, registrar: InertHotKeyRegistrar())
        self.shortcuts = activeShortcuts
        let activeLoginItem = loginItem ?? LoginItemController(service: InertLoginItemService())
        self.loginItem = activeLoginItem
        window = UIEditableWindow(
            contentRect: NSRect(origin: .zero, size: Self.defaultContentSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: true)
        super.init()

        window.title = SettingsBrand.wordmark
        window.isReleasedWhenClosed = false
        window.contentMinSize = Self.minimumContentSize
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = SettingsTheme.nsCanvas
        window.titlebarAppearsTransparent = true
        if autosavesFrame { window.setFrameAutosaveName("GlideSettingsWindow") }
        let host = NSHostingView(rootView: SettingsView(
            settings: settings,
            permissions: permissionMonitor,
            claude: self.claudeStatus,
            audioDevices: audioDevices,
            shortcuts: activeShortcuts,
            loginItem: activeLoginItem,
            navigation: navigation,
            onLicenses: onLicenses,
            onDone: { [weak window] in window?.close() }))
        // Only enforce the minimum size; the user may resize the window freely.
        host.sizingOptions = [.minSize]
        window.contentView = host
        window.delegate = self
    }

    /// Switches the active Settings section (canceling any in-progress shortcut recording).
    func selectSection(_ section: SettingsSection) {
        navigation.select(section, canceling: shortcuts)
    }

    var selectedSection: SettingsSection {
        navigation.selectedSection
    }

    /// Shows the window and activates Glide (it is a normal window).
    func show() {
        if !hasBeenShown {
            hasBeenShown = true
            if !autosavesFrame || !window.setFrameUsingName("GlideSettingsWindow") { window.center() }
            enforceMinimumSize()
        }
        keepOnScreen()
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        permissionMonitor.setActive(true)
        audioDevices.startObserving()
        loginItem.refresh()
        if !claudeStatus.isChecking { claudeStatus.recheck() }
    }

    /// An autosaved frame from the old, smaller window would open cramped: grow it to at least the minimum.
    func enforceMinimumSize() {
        let content = window.contentRect(forFrameRect: window.frame).size
        let minimum = Self.minimumContentSize
        guard content.width < minimum.width || content.height < minimum.height else { return }
        window.setContentSize(NSSize(width: max(content.width, Self.defaultContentSize.width),
                                     height: max(content.height, Self.defaultContentSize.height)))
    }

    /// A saved frame from another display, or one taller than this screen, can put the title bar
    /// (and its close button) out of reach: shrink and move the window into the visible area.
    private func keepOnScreen() {
        guard let visible = (window.screen ?? NSScreen.main)?.visibleFrame else { return }
        var frame = window.frame
        frame.size.width = min(frame.width, visible.width)
        frame.size.height = min(frame.height, visible.height)
        frame.origin.x = min(max(frame.minX, visible.minX), visible.maxX - frame.width)
        frame.origin.y = min(max(frame.minY, visible.minY), visible.maxY - frame.height)
        if frame != window.frame { window.setFrame(frame, display: false) }
    }

    /// Debug (`--panel-snapshot`): renders the window's content to a PNG.
    func debugSnapshot(to url: URL) -> String {
        window.uiDebugSnapshot(to: url)
    }

    func close() { window.close() }

    // MARK: - NSWindowDelegate

    func windowWillClose(_ notification: Notification) {
        shortcuts.recorder.stop()
        MicrophoneCheck.shared.cancel()
        permissionMonitor.setActive(false)
        audioDevices.stopObserving()
        loginItem.clearError()
        // Don't leave Glide active without a window: typing (the user's and the agent's) would
        // go nowhere instead of to the app they were using.
        if !NSApp.windows.contains(where: { $0 !== window && $0.isVisible && $0.styleMask.contains(.titled) }) {
            UIActivation.yieldToPreviousApp()
        }
    }

    /// Polls permissions only while the window can actually be seen.
    func windowDidChangeOcclusionState(_ notification: Notification) {
        let visible = window.isVisible && window.occlusionState.contains(.visible)
        permissionMonitor.setActive(visible)
        if visible {
            audioDevices.startObserving()
            loginItem.refresh()
        } else {
            audioDevices.stopObserving()
            MicrophoneCheck.shared.cancel()
        }
    }

    func windowDidBecomeKey(_ notification: Notification) {
        loginItem.refresh()
    }
}

// MARK: - Root Settings View

struct SettingsView: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject var permissions: UIPermissionMonitor
    @ObservedObject var claude: UIClaudeStatusModel
    @ObservedObject var audioDevices: AudioInputDeviceCatalog
    @ObservedObject var shortcuts: ShortcutCenter
    @ObservedObject var loginItem: LoginItemController
    @ObservedObject var navigation: SettingsNavigationModel
    @ObservedObject private var keys = APIKeyStore.shared
    @ObservedObject private var voiceModel = VoiceModelStore.shared
    @ObservedObject private var l10n = AppLocalization.shared
    @StateObject private var providerState = UIProviderSetupState()
    @State private var containerWidth: CGFloat = SettingsWindowController.defaultContentSize.width
    /// Opens the Licenses window.
    var onLicenses: () -> Void = {}
    /// Closes the window (Done button, Esc).
    var onDone: () -> Void = {}

    /// Below this width the sidebar narrows and rows stack their text.
    static let compactWidth: CGFloat = 760
    private var isCompactWidth: Bool { containerWidth < Self.compactWidth }

    var body: some View {
        HStack(spacing: 0) {
            SettingsSidebarView(
                navigation: navigation,
                settings: settings,
                permissions: permissions,
                shortcuts: shortcuts,
                compact: isCompactWidth,
                onLicenses: onLicenses,
                onDone: onDone
            )
            detailPane
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(SettingsTheme.canvas)
        .frame(minWidth: SettingsWindowController.minimumContentSize.width,
               minHeight: SettingsWindowController.minimumContentSize.height)
        .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { width in
            if abs(containerWidth - width) > 1 {
                containerWidth = width
            }
        }
    }

    private var detailPane: some View {
        VStack(spacing: 0) {
            SettingsDetailHeader(
                section: navigation.selectedSection,
                badgeText: headerBadge?.text,
                badgeTone: headerBadge?.tone ?? .neutral,
                compact: isCompactWidth
            )
            sectionContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .tint(Color.uiAccent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private var sectionContent: some View {
        switch navigation.selectedSection {
        case .ai:
            SettingsAISectionView(
                settings: settings,
                claude: claude,
                keys: keys,
                providerState: providerState
            )
        case .voice:
            SettingsVoiceSectionView(
                settings: settings,
                audioDevices: audioDevices,
                voiceModel: voiceModel
            )
        case .shortcuts:
            SettingsShortcutsSectionView(
                settings: settings,
                shortcuts: shortcuts
            )
        case .commands:
            SettingsCommandsSectionView(settings: settings, compact: isCompactWidth)
        case .astraClips:
            SettingsAstraClipsSectionView(
                settings: settings,
                shortcuts: shortcuts,
                onOpenShortcuts: { navigation.select(.shortcuts, canceling: shortcuts) }
            )
        case .behavior:
            SettingsBehaviorSectionView(settings: settings, loginItem: loginItem)
        case .permissions:
            SettingsPermissionsSectionView(permissions: permissions)
        }
    }

    /// Only sections with a live status get a badge; model and keys already show in the rows below.
    private var headerBadge: (text: String, tone: SettingsBadgeTone)? {
        switch navigation.selectedSection {
        case .astraClips:
            let summary = SettingsAstraClipSummary.evaluate(settings: settings, shortcuts: shortcuts)
            let tone: SettingsBadgeTone = switch summary.tone {
            case .ready: .positive
            case .needsSwitchToAstra: .accent
            case .blocked: .warning
            case .off: .neutral
            }
            return (summary.badgeText, tone)
        case .permissions:
            let all = PermissionKind.allCases
            let grantedCount = all.filter { permissions.state($0) == .granted }.count
            let missingRequired = all.contains { $0.isRequired && permissions.state($0) != .granted }
            return (L10n.format("permissions.header.badge", String(grantedCount), String(all.count)), missingRequired ? .warning : .positive)
        case .ai, .voice, .shortcuts, .commands, .behavior:
            return nil
        }
    }
}

/// Path, version and sign-in state of the local Claude Code CLI, with a Re-check button.
struct UIClaudeStatusRows: View {
    @ObservedObject var claude: UIClaudeStatusModel
    @ObservedObject private var l10n = AppLocalization.shared

    var body: some View {
        LabeledContent(l10n.tr("settings.claude.status")) {
            HStack(spacing: 8) {
                if claude.isChecking {
                    ProgressView().controlSize(.small)
                }
                Text(summary).foregroundStyle(claude.isReady ? .primary : .secondary)
                Button(l10n.tr("settings.claude.recheck")) { claude.recheck() }
                    .disabled(claude.isChecking)
            }
        }
        if let status = claude.status {
            LabeledContent(l10n.tr("settings.claude.path")) {
                Text(status.cliPath ?? l10n.tr("settings.claude.not_found"))
                    .font(.system(size: 11.5, design: .monospaced))
                    .textSelection(.enabled)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            if let version = status.version {
                LabeledContent(l10n.tr("settings.claude.version"), value: version)
            }
            if let detail = status.detail, !detail.isEmpty, !claude.isReady {
                Text(detail)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var summary: String {
        guard let status = claude.status else {
            return claude.isChecking ? l10n.tr("settings.claude.checking") : l10n.tr("settings.claude.not_checked")
        }
        guard status.isInstalled else { return l10n.tr("settings.claude.not_installed") }
        guard status.loggedIn else { return l10n.tr("settings.claude.not_signed_in") }
        if let method = status.authMethod, !method.isEmpty, method != "none" {
            return l10n.format("settings.claude.signed_in_method", method)
        }
        return l10n.tr("settings.claude.signed_in")
    }
}
