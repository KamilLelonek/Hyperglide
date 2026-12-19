import Combine
import Foundation
import GlideCore

/// Owns Glide's global shortcuts: registers them, and changes them so that a working shortcut is never
/// lost. A new combination is registered before the old one is released; when macOS or another app holds
/// it, the old shortcut stays and the problem is published for Settings. Two shortcuts can never be the
/// same combination.
@MainActor
final class ShortcutCenter: ObservableObject {
    /// The last problem per shortcut (a taken combination, an invalid one), for Settings and the panel.
    @Published private(set) var problems: [ShortcutRole: String] = [:]
    /// While Settings records a new combination every shortcut is released, so the keys reach the recorder.
    @Published private(set) var isRecording = false
    /// Which shortcut is currently recording in Settings, if any (at most one).
    @Published private(set) var recordingRole: ShortcutRole?
    /// Modifier keys currently held while recording a new shortcut.
    @Published private(set) var heldModifiers: HotKeyModifiers = []
    /// The combinations registered right now.
    @Published private(set) var registered: [ShortcutRole: HotKeyCombo] = [:]

    private let settings: AppSettings
    private let registrar: HotKeyRegistrar
    private var handlers: [ShortcutRole: (press: @MainActor () -> Void, release: @MainActor () -> Void)] = [:]
    private var registrations: [ShortcutRole: HotKeyRegistration] = [:]
    private var _recorder: UIShortcutRecorder?

    /// Single shared UI recorder for this center so at most one row and one monitor are active.
    var recorder: UIShortcutRecorder {
        if let _recorder { return _recorder }
        let recorder = UIShortcutRecorder(center: self)
        _recorder = recorder
        return recorder
    }

    /// Whether the Astra clip shortcut should be held now (the user agreed and picked the Astra model).
    /// The other shortcuts are held whenever they are set.
    var astraClipWanted: @MainActor () -> Bool = { false }
    /// A shortcut was registered, released or replaced (a press in progress on the old one is void).
    var onRegistrationChanged: (@MainActor (ShortcutRole) -> Void)?

    init(settings: AppSettings, registrar: HotKeyRegistrar) {
        self.settings = settings
        self.registrar = registrar
    }

    func setHandlers(for role: ShortcutRole, press: @escaping @MainActor () -> Void,
                     release: @escaping @MainActor () -> Void) {
        handlers[role] = (press, release)
    }

    /// The saved combination of a shortcut (nil = switched off).
    func combo(for role: ShortcutRole) -> HotKeyCombo? {
        switch role {
        case .glide: return settings.hotKey
        case .conversation: return settings.conversationHotKey
        case .astraClip: return settings.astraClipHotKey
        }
    }

    func isWanted(_ role: ShortcutRole) -> Bool {
        switch role {
        case .glide, .conversation: return true
        case .astraClip: return astraClipWanted()
        }
    }

    // MARK: Registration

    /// Brings the registrations in line with the settings: holds every wanted shortcut, releases the rest.
    /// Returns the shortcuts that failed to register in this call.
    @discardableResult
    func refresh() -> [ShortcutRole] {
        var failed: [ShortcutRole] = []
        for role in ShortcutRole.allCases {
            let target = isRecording || !isWanted(role) ? nil : combo(for: role)
            guard registered[role] != target else { continue }
            release(role)
            guard let target else {
                if !isRecording { problems[role] = nil }
                continue
            }
            if let clash = otherRole(of: role, using: target) {
                problems[role] = "\(target.displayName) is already the \(clash.displayName) shortcut."
                failed.append(role)
                continue
            }
            if register(role, target) {
                problems[role] = nil
            } else {
                problems[role] = takenMessage(target, kept: nil)
                failed.append(role)
            }
        }
        return failed
    }

    /// Releases every shortcut (app quit).
    func releaseAll() {
        recordingRole = nil
        heldModifiers = []
        isRecording = false
        _recorder?.tearDown()
        for role in ShortcutRole.allCases { release(role) }
    }

    // MARK: Changing a shortcut

    /// Changes a shortcut. The new combination is checked (valid, not another shortcut's) and, when the
    /// shortcut is in use now, registered before the old one is released. On any problem nothing changes,
    /// the old shortcut keeps working, and the problem is returned (and published).
    @discardableResult
    func change(_ role: ShortcutRole, to newCombo: HotKeyCombo?) -> String? {
        if isRecording || recordingRole != nil { endRecording() }
        let current = combo(for: role)
        guard newCombo != current else {
            problems[role] = nil
            return nil
        }
        guard let newCombo else {
            guard role.canBeCleared else { return fail(role, L10n.format("shortcut.error.cannot_disable", role.displayName)) }
            release(role)
            save(role, nil)
            problems[role] = nil
            onRegistrationChanged?(role)
            return nil
        }
        if let problem = newCombo.validationProblem { return fail(role, problem) }
        if let other = otherRole(of: role, using: newCombo) {
            return fail(role, L10n.format("shortcut.error.clash", newCombo.displayName, other.displayName))
        }
        if isWanted(role) {
            let previous = registrations[role]
            // Register the new combination first: if it is taken, the old one is still held.
            guard let registration = registrar.register(newCombo, onPress: pressHandler(role),
                                                        onRelease: releaseHandler(role)) else {
                return fail(role, takenMessage(newCombo, kept: registered[role]))
            }
            previous?.unregister()
            registrations[role] = registration
            registered[role] = newCombo
            onRegistrationChanged?(role)
        }
        save(role, newCombo)
        problems[role] = nil
        return nil
    }

    // MARK: Recording

    func beginRecording() {
        beginRecording(for: nil)
    }

    func beginRecording(for role: ShortcutRole?) {
        if recordingRole != role { heldModifiers = [] }
        recordingRole = role
        guard !isRecording else { return }
        isRecording = true
        refresh()
    }

    func endRecording() {
        _recorder?.tearDown()
        guard isRecording || recordingRole != nil || !heldModifiers.isEmpty else { return }
        recordingRole = nil
        heldModifiers = []
        isRecording = false
        refresh()
    }

    func endRecording(for role: ShortcutRole) {
        guard recordingRole == role else { return }
        endRecording()
    }

    func setHeldModifiers(_ modifiers: HotKeyModifiers) {
        guard heldModifiers != modifiers else { return }
        heldModifiers = modifiers
    }

    func setRecorder(_ recorder: UIShortcutRecorder) {
        _recorder?.tearDown()
        _recorder = recorder
    }

    // MARK: Private

    private func otherRole(of role: ShortcutRole, using combo: HotKeyCombo) -> ShortcutRole? {
        ShortcutRole.allCases.first { $0 != role && self.combo(for: $0) == combo }
    }

    private func takenMessage(_ combo: HotKeyCombo, kept: HotKeyCombo?) -> String {
        guard let kept else { return L10n.format("shortcut.error.taken_pick", combo.displayName) }
        return L10n.format("shortcut.error.taken_kept", combo.displayName, kept.displayName)
    }

    private func fail(_ role: ShortcutRole, _ message: String) -> String {
        problems[role] = message
        return message
    }

    private func register(_ role: ShortcutRole, _ combo: HotKeyCombo) -> Bool {
        guard let registration = registrar.register(combo, onPress: pressHandler(role),
                                                    onRelease: releaseHandler(role)) else { return false }
        registrations[role] = registration
        registered[role] = combo
        onRegistrationChanged?(role)
        return true
    }

    private func release(_ role: ShortcutRole) {
        guard let registration = registrations.removeValue(forKey: role) else { return }
        registration.unregister()
        registered[role] = nil
        onRegistrationChanged?(role)
    }

    private func save(_ role: ShortcutRole, _ combo: HotKeyCombo?) {
        switch role {
        case .glide:
            if let combo { settings.hotKey = combo }
        case .conversation:
            settings.conversationHotKey = combo
        case .astraClip:
            settings.astraClipHotKey = combo
        }
    }

    private func pressHandler(_ role: ShortcutRole) -> @MainActor () -> Void {
        { [weak self] in self?.handlers[role]?.press() }
    }

    private func releaseHandler(_ role: ShortcutRole) -> @MainActor () -> Void {
        { [weak self] in self?.handlers[role]?.release() }
    }
}
