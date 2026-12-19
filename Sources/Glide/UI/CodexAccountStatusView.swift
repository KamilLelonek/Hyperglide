import AppKit
import Combine
import SwiftUI
import GlideCore

/// The Codex account status one panel shows, and the check behind it. A check starts a local Codex process,
/// never a conversation; it ends when the panel goes away or its window closes. Both windows that show the
/// panel keep their views after closing, so the model can't rely on being released.
@MainActor
final class CodexAccountStatusModel: ObservableObject {
    /// `true` asks Codex to renew the session first.
    typealias Checker = @Sendable (Bool) async throws -> CodexAccountStatus

    @Published private(set) var display: CodexAccountDisplay
    /// The check shown was started with a button, so its result is worth announcing to VoiceOver.
    private(set) var startedByUser = false

    private let runCheck: Checker
    private let knownStatus: () -> CodexAccountStatus?
    private let checksAutomatically: Bool
    private var beforeCheck: CodexAccountDisplay = .notChecked
    private var isInHierarchy = false
    private var isWindowOpen = false
    private var isShown = false
    /// The user pressed Cancel: coming back to the panel doesn't start the check again.
    private var cancelledByUser = false
    private var generation: UInt64 = 0
    private var task: Task<Void, Never>?
    private var changes: AnyCancellable?

    /// - Parameter checksAutomatically: off in tests, so that a panel they draw never starts the real Codex.
    init(check: @escaping Checker = { try await CodexAccountCheck.run(refreshingSession: $0) },
         knownStatus: @escaping () -> CodexAccountStatus? = { CodexAccountTracker.shared.snapshot.status },
         checksAutomatically: Bool = NSClassFromString("XCTestCase") == nil) {
        runCheck = check
        self.knownStatus = knownStatus
        self.checksAutomatically = checksAutomatically
        display = knownStatus().map { CodexAccountDisplay.status($0) } ?? .notChecked
        // Turns, clips and model lists learn about the account too.
        changes = NotificationCenter.default.publisher(for: CodexAccountTracker.didChange)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.showKnownStatus() }
    }

    deinit { task?.cancel() }

    /// The panel entered or left the view hierarchy (another provider, another section).
    func setInHierarchy(_ value: Bool) {
        isInHierarchy = value
        updateShown()
    }

    /// The panel's own window opened or closed.
    func setWindowOpen(_ value: Bool) {
        isWindowOpen = value
        updateShown()
    }

    /// Every time the panel shows up: one check that leaves the session's token alone, unless the user
    /// cancelled the last one. When it goes away: the running check ends.
    private func updateShown() {
        let shown = isInHierarchy && isWindowOpen
        guard shown != isShown else { return }
        isShown = shown
        if !shown {
            stop()
        } else if checksAutomatically, !cancelledByUser {
            check(refreshingSession: false, byUser: false)
        }
    }

    /// Runs a step that belongs to the check; the view handles the others (links, another provider).
    func perform(_ action: CodexAccountAction) {
        switch action {
        case .check: check(refreshingSession: false, byUser: true)
        case .checkAgain: check(refreshingSession: true, byUser: true)
        case .cancel:
            guard display == .checking else { return }
            cancelledByUser = true
            stop()
        case .install, .update, .useOpenAIAPI: break
        }
    }

    private func check(refreshingSession: Bool, byUser: Bool) {
        guard display != .checking else { return }
        cancelledByUser = false
        startedByUser = byUser
        beforeCheck = display
        display = .checking
        generation &+= 1
        let current = generation
        let run = runCheck
        task = Task { @MainActor [weak self] in
            let status = try? await run(refreshingSession)
            guard let self, self.generation == current else { return }
            self.task = nil
            // Without a status the check was cancelled.
            self.display = status.map { CodexAccountDisplay.status($0) } ?? self.beforeCheck
        }
    }

    /// Ends the running check, if any, and goes back to what was shown before; a late result is ignored.
    private func stop() {
        guard display == .checking else { return }
        generation &+= 1
        task?.cancel()
        task = nil
        // Not a result: nothing to announce.
        startedByUser = false
        display = beforeCheck
    }

    private func showKnownStatus() {
        guard let status = knownStatus() else { return }
        if display == .checking {
            // The running check reports its own result; this is what a cancellation goes back to.
            beforeCheck = .status(status)
        } else {
            display = .status(status)
        }
    }
}

/// Tells whether the window this view sits in is open. Other windows don't matter.
struct CodexHostWindowObserver: NSViewRepresentable {
    let onChange: (Bool) -> Void

    func makeNSView(context: Context) -> ObserverView {
        let view = ObserverView()
        view.onChange = onChange
        return view
    }

    func updateNSView(_ view: ObserverView, context: Context) { view.onChange = onChange }

    final class ObserverView: NSView {
        var onChange: (Bool) -> Void = { _ in }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let center = NotificationCenter.default
            center.removeObserver(self)
            if let window {
                center.addObserver(self, selector: #selector(windowWillClose), name: NSWindow.willCloseNotification, object: window)
                // A window that opens becomes key, or (while another app is active) only visible.
                for name in [NSWindow.didBecomeKeyNotification, NSWindow.didChangeOcclusionStateNotification] {
                    center.addObserver(self, selector: #selector(windowMayHaveOpened), name: name, object: window)
                }
            }
            // Later: SwiftUI may be in the middle of an update.
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.onChange(self.window?.isVisible ?? false)
            }
        }

        @objc private func windowWillClose(_ notification: Notification) { onChange(false) }

        @objc private func windowMayHaveOpened(_ notification: Notification) {
            // Also posted when the window is covered, minimized or just closed.
            if window?.isVisible == true { onChange(true) }
        }
    }
}

/// The ChatGPT row of the Codex provider: name, account status and the next step on the right, with the
/// explanation underneath. The steps move below the status when they don't fit beside it.
struct CodexAccountStatusView: View {
    let compact: Bool
    /// The Codex CLI page, for installing and updating.
    let helpURL: URL?
    let onUseOpenAIAPI: () -> Void

    @StateObject private var status: CodexAccountStatusModel
    @ObservedObject private var l10n = AppLocalization.shared
    @Environment(\.openURL) private var openURL

    @MainActor
    init(compact: Bool, helpURL: URL?, onUseOpenAIAPI: @escaping () -> Void, model: CodexAccountStatusModel? = nil) {
        self.compact = compact
        self.helpURL = helpURL
        self.onUseOpenAIAPI = onUseOpenAIAPI
        _status = StateObject(wrappedValue: model ?? CodexAccountStatusModel())
    }

    private var display: CodexAccountDisplay { status.display }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    heading(wraps: false)
                    Spacer(minLength: 8)
                    HStack(spacing: 8) { actionButtons }
                }
                VStack(alignment: .leading, spacing: 8) {
                    heading(wraps: true)
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) { actionButtons }
                        VStack(alignment: .leading, spacing: 6) { actionButtons }
                    }
                }
            }
            Text(display.detail)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let command = display.signInCommand {
                UICommandSnippet(command: command)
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
        .background(CodexHostWindowObserver { status.setWindowOpen($0) })
        .onAppear { status.setInHierarchy(true) }
        .onDisappear { status.setInHierarchy(false) }
        .onChange(of: status.display) { old, new in
            guard old == .checking, new != .checking, status.startedByUser else { return }
            AccessibilityNotification.Announcement("\(new.title). \(new.detail)").post()
        }
    }

    private func heading(wraps: Bool) -> some View {
        HStack(spacing: 10) {
            Group {
                if display == .checking {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: display.symbol)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(display.tone.foreground)
                }
            }
            .frame(width: 22, height: 22)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(l10n.tr("codex.status.account_name"))
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.primary)
                Text(display.title)
                    .font(.system(size: 11.5))
                    .foregroundStyle(display.tone.foreground)
            }
            .lineLimit(wraps ? nil : 1)
            .fixedSize(horizontal: !wraps, vertical: true)
            .accessibilityElement(children: .combine)
        }
    }

    private var actionButtons: some View {
        // By position: a button that turns into "Cancel" keeps the keyboard focus.
        ForEach(Array(display.actions.enumerated()), id: \.offset) { index, action in
            Group {
                if index == 0, display.leadsToFix {
                    button(action).buttonStyle(.borderedProminent).tint(Color.uiAccent)
                } else {
                    button(action).buttonStyle(.bordered)
                }
            }
            .controlSize(.small)
            .fixedSize()
        }
    }

    private func button(_ action: CodexAccountAction) -> some View {
        Button(action.title) { perform(action) }
            .disabled((action == .install || action == .update) && helpURL == nil)
    }

    private func perform(_ action: CodexAccountAction) {
        switch action {
        case .check, .checkAgain, .cancel: status.perform(action)
        case .install, .update: if let helpURL { openURL(helpURL) }
        case .useOpenAIAPI: onUseOpenAIAPI()
        }
    }
}

extension CodexAccountDisplay {
    var tone: SettingsBadgeTone {
        switch self {
        case .notChecked, .checking: return .neutral
        case .status(.chatGPT): return .positive
        case .status: return .warning
        }
    }

    /// Whether the first step gets the accent: not while checking, nor once everything works.
    var leadsToFix: Bool { self != .checking && !isReady }

    var symbol: String {
        switch self {
        case .notChecked, .checking: return "person.crop.circle"
        case let .status(status):
            switch status {
            case .chatGPT: return "checkmark.circle.fill"
            case .notInstalled, .updateRequired: return "arrow.down.circle"
            case .signedOut, .otherAccount: return "person.crop.circle.badge.exclamationmark"
            case .apiKey: return "key.fill"
            case .programFailed, .configurationRejected, .unavailable: return "exclamationmark.triangle.fill"
            }
        }
    }
}
