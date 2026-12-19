import AppKit
import Carbon
import Combine
import GlideCore

/// Inert login-item adapter used in unit tests and `--panel-snapshot` so nothing touches macOS Login Items.
@MainActor
final class InertLoginItemService: LoginItemService {
    var status: LoginItemStatus { .notRegistered }
    func register() throws {}
    func unregister() throws {}
    func openSystemSettingsLoginItems() {}
}

/// Coordinates launch-at-login state from the system service without caching a copy in UserDefaults.
@MainActor
final class LoginItemController: ObservableObject {
    @Published private(set) var status: LoginItemStatus
    @Published private(set) var errorMessage: String?

    private let service: LoginItemService
    private var cancellables = Set<AnyCancellable>()

    var isEnabled: Bool { status == .enabled }
    var needsApproval: Bool { status == .requiresApproval }

    init(service: LoginItemService, notificationCenter: NotificationCenter = .default) {
        self.service = service
        self.status = service.status

        notificationCenter.publisher(for: NSApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in
                self?.refresh()
            }
            .store(in: &cancellables)
    }

    /// Reads the live status from the system. Preserves an active error unless the system state changed or succeeded.
    func refresh() {
        let next = service.status
        if next != status || next == .enabled || next == .requiresApproval {
            errorMessage = nil
        }
        status = next
    }

    func clearError() {
        errorMessage = nil
    }

    func setEnabled(_ enabled: Bool) {
        let current = service.status
        if current != status { status = current }
        guard enabled != isEnabled else {
            errorMessage = nil
            return
        }

        do {
            if enabled {
                try service.register()
            } else {
                try service.unregister()
            }
            status = service.status
            errorMessage = nil
        } catch {
            status = service.status
            if status == .requiresApproval {
                // `requiresApproval` shows its own explanation and System Settings button.
                errorMessage = nil
            } else {
                errorMessage = L10n.format("login_item.error.update_failed", error.localizedDescription)
            }
        }
    }

    func openSystemSettings() {
        service.openSystemSettingsLoginItems()
    }
}

/// Determines whether macOS launched the app as a login item and what UI, if any, should open at launch.
enum AppLaunchContext {
    enum InitialPresentation: Equatable {
        case none
        case onboarding
        case panel
    }

    @MainActor
    static func isLaunchedAsLoginItem(
        event: NSAppleEventDescriptor? = NSAppleEventManager.shared().currentAppleEvent
    ) -> Bool {
        guard let event, event.eventID == AEEventID(kAEOpenApplication) else { return false }
        return event.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue == DescType(keyAELaunchedAsLogInItem)
    }

    static func initialPresentation(needsSetup: Bool, launchedAsLoginItem: Bool) -> InitialPresentation {
        if launchedAsLoginItem { return .none }
        return needsSetup ? .onboarding : .panel
    }
}
