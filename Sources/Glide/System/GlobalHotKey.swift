import AppKit
import Carbon.HIToolbox
import CoreGraphics
import Foundation

/// A system-wide keyboard shortcut (Carbon `RegisterEventHotKey`) that reports both press and release.
///
/// Hot keys work without Accessibility permission. Several instances can be alive at once;
/// a single shared Carbon event handler routes each press and release to the instance that registered it.
/// Create and release instances on the main thread (Carbon's hot-key API is not thread safe).
/// Handlers always run on the main actor.
@MainActor
final class GlobalHotKey: HotKeyRegistration {
    private let preset: HotKeyCombo
    private let identifier: UInt32
    private let onPress: @MainActor () -> Void
    private let onRelease: @MainActor () -> Void

    nonisolated(unsafe) private var hotKeyRef: EventHotKeyRef?
    private var isPressed = false
    private var watchModifiersOnRelease = false
    private var watchKeyOnRelease = false
    nonisolated(unsafe) private var localFlagsMonitor: Any?
    nonisolated(unsafe) private var globalFlagsMonitor: Any?
    nonisolated(unsafe) private var releaseWatchdog: Task<Void, Never>?

    /// Registers `preset`. Returns nil if the shortcut can't be registered, for example because
    /// another app holds it exclusively or this app already registered the same combination.
    init?(preset: HotKeyCombo,
          onPress: @escaping @MainActor () -> Void,
          onRelease: @escaping @MainActor () -> Void = {}) {
        self.preset = preset
        self.onPress = onPress
        self.onRelease = onRelease

        let registry = GlobalHotKeyRegistry.shared
        guard registry.installEventHandlerIfNeeded() else { return nil }

        let placeholder = GlobalHotKeyEntry(onPress: {}, onRelease: {})
        let identifier = registry.add(placeholder)
        let hotKeyID = EventHotKeyID(signature: GlobalHotKeyRegistry.signature, id: identifier)
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(preset.keyCode, preset.carbonModifiers, hotKeyID,
                                         GetApplicationEventTarget(), OptionBits(kEventHotKeyExclusive), &ref)
        guard status == noErr, let ref else {
            registry.remove(identifier)
            return nil
        }
        self.identifier = identifier
        self.hotKeyRef = ref
        registry.update(identifier, entry: GlobalHotKeyEntry(
            onPress: { [weak self] in self?.handleCarbonPress() },
            onRelease: { [weak self] in self?.handleRelease() }
        ))
    }

    deinit {
        if let localFlagsMonitor { NSEvent.removeMonitor(localFlagsMonitor) }
        if let globalFlagsMonitor { NSEvent.removeMonitor(globalFlagsMonitor) }
        releaseWatchdog?.cancel()
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
            GlobalHotKeyRegistry.shared.remove(identifier)
        }
    }

    /// Releases the shortcut. Safe to call more than once.
    func unregister() {
        teardownReleaseWatchers()
        isPressed = false
        guard let hotKeyRef else { return }
        UnregisterEventHotKey(hotKeyRef)
        self.hotKeyRef = nil
        GlobalHotKeyRegistry.shared.remove(identifier)
    }

    private func handleCarbonPress() {
        guard !isPressed else { return }
        isPressed = true

        // Snapshot physical key/modifier state at press time. Only dimensions that are actually down
        // at press time are monitored for early release, so synthetic single-key macros still rely on
        // Carbon's kEventHotKeyReleased without premature release.
        let requiredFlags = preset.cgModifierFlags
        watchModifiersOnRelease = CGEventSource.flagsState(.combinedSessionState).contains(requiredFlags)
        watchKeyOnRelease = CGEventSource.keyState(.combinedSessionState, key: CGKeyCode(preset.keyCode))

        installReleaseWatchers()
        onPress()
    }

    private func handleRelease() {
        guard isPressed else { return }
        isPressed = false
        teardownReleaseWatchers()
        onRelease()
    }

    private func installReleaseWatchers() {
        teardownReleaseWatchers()
        guard watchModifiersOnRelease || watchKeyOnRelease else { return }

        if watchModifiersOnRelease {
            localFlagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
                MainActor.assumeIsolated { self?.checkModifierFlags(event.modifierFlags) }
                return event
            }
            globalFlagsMonitor = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
                MainActor.assumeIsolated { self?.checkModifierFlags(event.modifierFlags) }
            }
        }

        releaseWatchdog = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(40))
                guard !Task.isCancelled, let self, self.isPressed else { return }
                if self.isReleasedInSessionState() {
                    self.handleRelease()
                    return
                }
            }
        }
    }

    private func teardownReleaseWatchers() {
        if let localFlagsMonitor {
            NSEvent.removeMonitor(localFlagsMonitor)
            self.localFlagsMonitor = nil
        }
        if let globalFlagsMonitor {
            NSEvent.removeMonitor(globalFlagsMonitor)
            self.globalFlagsMonitor = nil
        }
        releaseWatchdog?.cancel()
        releaseWatchdog = nil
    }

    private func checkModifierFlags(_ flags: NSEvent.ModifierFlags) {
        guard isPressed, watchModifiersOnRelease else { return }
        if !flags.contains(preset.nsModifierFlags) {
            handleRelease()
        }
    }

    private func isReleasedInSessionState() -> Bool {
        if watchModifiersOnRelease {
            let flags = CGEventSource.flagsState(.combinedSessionState)
            if !flags.contains(preset.cgModifierFlags) { return true }
        }
        if watchKeyOnRelease {
            if !CGEventSource.keyState(.combinedSessionState, key: CGKeyCode(preset.keyCode)) { return true }
        }
        return false
    }
}

/// A registered global shortcut that can be released.
@MainActor
protocol HotKeyRegistration: AnyObject {
    func unregister()
}

/// Registers global shortcuts. The app uses Carbon; tests use a fake that never touches the system.
@MainActor
protocol HotKeyRegistrar {
    /// The registration, or nil when the shortcut can't be registered (another app or macOS holds it).
    func register(_ combo: HotKeyCombo, onPress: @escaping @MainActor () -> Void,
                  onRelease: @escaping @MainActor () -> Void) -> HotKeyRegistration?
}

/// System-wide shortcuts through `RegisterEventHotKey`.
struct CarbonHotKeyRegistrar: HotKeyRegistrar {
    func register(_ combo: HotKeyCombo, onPress: @escaping @MainActor () -> Void,
                  onRelease: @escaping @MainActor () -> Void) -> HotKeyRegistration? {
        GlobalHotKey(preset: combo, onPress: onPress, onRelease: onRelease)
    }
}

/// Accepts every shortcut without registering anything (Settings snapshots).
struct InertHotKeyRegistrar: HotKeyRegistrar {
    private final class Inert: HotKeyRegistration { func unregister() {} }
    func register(_ combo: HotKeyCombo, onPress: @escaping @MainActor () -> Void,
                  onRelease: @escaping @MainActor () -> Void) -> HotKeyRegistration? { Inert() }
}

private struct GlobalHotKeyEntry: Sendable {
    let onPress: @MainActor @Sendable () -> Void
    let onRelease: @MainActor @Sendable () -> Void
}

/// Maps hot-key ids to handlers and owns the one Carbon event handler that serves every
/// `GlobalHotKey`. The handler stays installed for the life of the process (it costs nothing
/// while no hot keys are registered).
private final class GlobalHotKeyRegistry: @unchecked Sendable {
    static let shared = GlobalHotKeyRegistry()

    /// Four-char code 'FrFl', stamped on every hot key so foreign events are ignored.
    static let signature: OSType = 0x4672_466C

    private let lock = NSLock()
    private var entries: [UInt32: GlobalHotKeyEntry] = [:]
    private var nextIdentifier: UInt32 = 1
    private var eventHandler: EventHandlerRef?

    func installEventHandlerIfNeeded() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if eventHandler != nil { return true }
        var eventTypes = [
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased)),
        ]
        var ref: EventHandlerRef?
        let status = InstallEventHandler(GetApplicationEventTarget(), globalHotKeyEventCallback,
                                         eventTypes.count, &eventTypes, nil, &ref)
        guard status == noErr, let ref else { return false }
        eventHandler = ref
        return true
    }

    func add(_ entry: GlobalHotKeyEntry) -> UInt32 {
        lock.lock()
        defer { lock.unlock() }
        let identifier = nextIdentifier
        nextIdentifier &+= 1
        if nextIdentifier == 0 { nextIdentifier = 1 }
        entries[identifier] = entry
        return identifier
    }

    func update(_ identifier: UInt32, entry: GlobalHotKeyEntry) {
        lock.lock()
        defer { lock.unlock() }
        if entries[identifier] != nil { entries[identifier] = entry }
    }

    func remove(_ identifier: UInt32) {
        lock.lock()
        defer { lock.unlock() }
        entries[identifier] = nil
    }

    func entry(for identifier: UInt32) -> GlobalHotKeyEntry? {
        lock.lock()
        defer { lock.unlock() }
        return entries[identifier]
    }
}

/// Carbon callback for `kEventHotKeyPressed` / `kEventHotKeyReleased`. Events on the application target
/// are dispatched by the main run loop, so this normally runs on the main thread already.
private func globalHotKeyEventCallback(_ call: EventHandlerCallRef?, _ event: EventRef?,
                                       _ userData: UnsafeMutableRawPointer?) -> OSStatus {
    guard let event else { return OSStatus(eventNotHandledErr) }
    var hotKeyID = EventHotKeyID()
    let status = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                   nil, MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID)
    guard status == noErr, hotKeyID.signature == GlobalHotKeyRegistry.signature,
          GlobalHotKeyRegistry.shared.entry(for: hotKeyID.id) != nil
    else { return OSStatus(eventNotHandledErr) }

    let kind = GetEventKind(event)
    let isRelease = kind == UInt32(kEventHotKeyReleased)
    let identifier = hotKeyID.id
    let deliver: @MainActor @Sendable () -> Void = {
        guard let entry = GlobalHotKeyRegistry.shared.entry(for: identifier) else { return }
        if isRelease { entry.onRelease() } else { entry.onPress() }
    }
    if Thread.isMainThread {
        MainActor.assumeIsolated(deliver)
    } else {
        DispatchQueue.main.async { MainActor.assumeIsolated(deliver) }
    }
    return noErr
}
