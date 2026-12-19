import AppKit
import CoreGraphics
import GlideCore

/// Modifier keys of a global shortcut, in Apple's display order (⌃ ⌥ ⇧ ⌘).
struct HotKeyModifiers: OptionSet, Hashable, Sendable {
    let rawValue: UInt8

    static let control = HotKeyModifiers(rawValue: 1 << 0)
    static let option = HotKeyModifiers(rawValue: 1 << 1)
    static let shift = HotKeyModifiers(rawValue: 1 << 2)
    static let command = HotKeyModifiers(rawValue: 1 << 3)

    /// Carbon modifier mask (cmdKey 0x0100, shiftKey 0x0200, optionKey 0x0800, controlKey 0x1000).
    var carbonFlags: UInt32 {
        var flags: UInt32 = 0
        if contains(.command) { flags |= 0x0100 }
        if contains(.shift) { flags |= 0x0200 }
        if contains(.option) { flags |= 0x0800 }
        if contains(.control) { flags |= 0x1000 }
        return flags
    }

    init(rawValue: UInt8) { self.rawValue = rawValue }

    init(carbonFlags: UInt32) {
        var value: HotKeyModifiers = []
        if carbonFlags & 0x0100 != 0 { value.insert(.command) }
        if carbonFlags & 0x0200 != 0 { value.insert(.shift) }
        if carbonFlags & 0x0800 != 0 { value.insert(.option) }
        if carbonFlags & 0x1000 != 0 { value.insert(.control) }
        self = value
    }

    init(eventFlags: NSEvent.ModifierFlags) {
        var value: HotKeyModifiers = []
        if eventFlags.contains(.control) { value.insert(.control) }
        if eventFlags.contains(.option) { value.insert(.option) }
        if eventFlags.contains(.shift) { value.insert(.shift) }
        if eventFlags.contains(.command) { value.insert(.command) }
        self = value
    }

    var cgEventFlags: CGEventFlags {
        var flags: CGEventFlags = []
        if contains(.control) { flags.insert(.maskControl) }
        if contains(.option) { flags.insert(.maskAlternate) }
        if contains(.shift) { flags.insert(.maskShift) }
        if contains(.command) { flags.insert(.maskCommand) }
        return flags
    }

    var nsEventFlags: NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if contains(.control) { flags.insert(.control) }
        if contains(.option) { flags.insert(.option) }
        if contains(.shift) { flags.insert(.shift) }
        if contains(.command) { flags.insert(.command) }
        return flags
    }

    /// "⌃⌥⇧⌘" subset, in Apple's order.
    var symbols: String {
        (contains(.control) ? "⌃" : "") + (contains(.option) ? "⌥" : "")
            + (contains(.shift) ? "⇧" : "") + (contains(.command) ? "⌘" : "")
    }
}

/// A global keyboard shortcut: one key (a macOS virtual key code, ANSI positions) plus modifiers.
///
/// Stored in UserDefaults as a string. The four shortcuts Glide offered before shortcuts became editable
/// keep their old names ("controlOptionSpace", …), so a saved choice survives an update and a downgrade.
struct HotKeyCombo: Hashable, Identifiable, Sendable {
    var keyCode: UInt32
    var modifiers: HotKeyModifiers

    init(keyCode: UInt32, modifiers: HotKeyModifiers) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    init(keyCode: UInt16, eventFlags: NSEvent.ModifierFlags) {
        self.init(keyCode: UInt32(keyCode), modifiers: HotKeyModifiers(eventFlags: eventFlags))
    }

    var id: String { storageString }

    // MARK: Presets

    static let controlOptionSpace = HotKeyCombo(keyCode: HotKeyKeys.space, modifiers: [.control, .option])
    static let controlSpace = HotKeyCombo(keyCode: HotKeyKeys.space, modifiers: [.control])
    static let optionSpace = HotKeyCombo(keyCode: HotKeyKeys.space, modifiers: [.option])
    static let commandShiftSpace = HotKeyCombo(keyCode: HotKeyKeys.space, modifiers: [.shift, .command])
    static let controlOptionV = HotKeyCombo(keyCode: 9, modifiers: [.control, .option])
    static let controlOptionD = HotKeyCombo(keyCode: 2, modifiers: [.control, .option])

    /// The shortcuts of earlier versions, by their saved names.
    static let legacyPresets: [(name: String, combo: HotKeyCombo)] = [
        ("controlOptionSpace", .controlOptionSpace),
        ("controlSpace", .controlSpace),
        ("optionSpace", .optionSpace),
        ("commandShiftSpace", .commandShiftSpace),
    ]

    /// Quick picks offered next to the recorder in Settings.
    static let glideSuggestions: [HotKeyCombo] = [
        .controlOptionSpace, .controlSpace, .optionSpace, .commandShiftSpace,
        HotKeyCombo(keyCode: 5, modifiers: [.control, .option]), // ⌃⌥G
    ]
    static let conversationSuggestions: [HotKeyCombo] = [
        .controlOptionD,
        HotKeyCombo(keyCode: 2, modifiers: [.control, .option, .shift]), // ⌃⌥⇧D
        HotKeyCombo(keyCode: 15, modifiers: [.control, .option]), // ⌃⌥R
        HotKeyCombo(keyCode: 107, modifiers: []), // F14
    ]
    static let astraClipSuggestions: [HotKeyCombo] = [
        .controlOptionV,
        HotKeyCombo(keyCode: 0, modifiers: [.control, .option]), // ⌃⌥A
        HotKeyCombo(keyCode: 9, modifiers: [.control, .option, .shift]), // ⌃⌥⇧V
        HotKeyCombo(keyCode: 105, modifiers: []), // F13
    ]

    // MARK: Carbon / CoreGraphics

    var carbonModifiers: UInt32 { modifiers.carbonFlags }
    var cgModifierFlags: CGEventFlags { modifiers.cgEventFlags }
    var nsModifierFlags: NSEvent.ModifierFlags { modifiers.nsEventFlags }

    // MARK: Text

    /// "⌃⌥Space", "⌃⌥V", "F13".
    var displayName: String { modifiers.symbols + HotKeyKeys.name(for: keyCode) }

    /// The saved form: a legacy name when it is one of the old presets, else "<keyCode>:<carbon modifiers>".
    var storageString: String {
        if let legacy = Self.legacyPresets.first(where: { $0.combo == self }) { return legacy.name }
        return "\(keyCode):\(carbonModifiers)"
    }

    init?(storageString: String) {
        let trimmed = storageString.trimmingCharacters(in: .whitespacesAndNewlines)
        if let legacy = Self.legacyPresets.first(where: { $0.name == trimmed }) {
            self = legacy.combo
            return
        }
        let parts = trimmed.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, let key = UInt32(parts[0]), let mods = UInt32(parts[1]),
              HotKeyKeys.isKnown(key), mods & ~UInt32(0x1B00) == 0 else { return nil }
        self.init(keyCode: key, modifiers: HotKeyModifiers(carbonFlags: mods))
    }

    // MARK: Validation

    /// Why this can't be a global shortcut, as a sentence for Settings; nil when it can. Checks only the
    /// combination itself (not other apps, not Glide's other shortcuts).
    var validationProblem: String? {
        guard HotKeyKeys.isKnown(keyCode) else { return L10n.tr("shortcut.validation.unknown_key") }
        if keyCode == HotKeyKeys.escape { return L10n.tr("shortcut.validation.escape_reserved") }
        let isFunctionKey = HotKeyKeys.isFunctionKey(keyCode)
        if modifiers.isEmpty && !isFunctionKey {
            return L10n.tr("shortcut.validation.need_modifier")
        }
        if modifiers == [.shift] && !isFunctionKey {
            return L10n.tr("shortcut.validation.shift_alone")
        }
        if modifiers == [.command] && !isFunctionKey {
            return L10n.tr("shortcut.validation.command_alone")
        }
        if Self.reservedBySystem.contains(self) {
            return L10n.format("shortcut.validation.system_reserved", displayName)
        }
        return nil
    }

    /// macOS shortcuts that a global shortcut must not take over.
    static let reservedBySystem: Set<HotKeyCombo> = [
        HotKeyCombo(keyCode: HotKeyKeys.space, modifiers: [.command]), // Spotlight
        HotKeyCombo(keyCode: HotKeyKeys.space, modifiers: [.control, .command]), // Emoji & Symbols
        HotKeyCombo(keyCode: HotKeyKeys.space, modifiers: [.option, .command]), // Finder search
        HotKeyCombo(keyCode: HotKeyKeys.tab, modifiers: [.command]), // App switcher
        HotKeyCombo(keyCode: HotKeyKeys.tab, modifiers: [.shift, .command]),
        HotKeyCombo(keyCode: 20, modifiers: [.shift, .command]), // ⇧⌘3 screenshot
        HotKeyCombo(keyCode: 21, modifiers: [.shift, .command]), // ⇧⌘4
        HotKeyCombo(keyCode: 23, modifiers: [.shift, .command]), // ⇧⌘5
        HotKeyCombo(keyCode: 3, modifiers: [.control, .command]), // ⌃⌘F full screen
        HotKeyCombo(keyCode: 12, modifiers: [.control, .command]), // ⌃⌘Q lock screen
    ]
}

/// Names of the keys a shortcut can use (ANSI virtual key codes, as macOS reports them on every layout).
enum HotKeyKeys {
    static let space: UInt32 = 49
    static let tab: UInt32 = 48
    static let escape: UInt32 = 53

    private static let names: [UInt32: String] = {
        var table: [UInt32: String] = [
            0: "A", 11: "B", 8: "C", 2: "D", 14: "E", 3: "F", 5: "G", 4: "H", 34: "I", 38: "J", 40: "K",
            37: "L", 46: "M", 45: "N", 31: "O", 35: "P", 12: "Q", 15: "R", 1: "S", 17: "T", 32: "U", 9: "V",
            13: "W", 7: "X", 16: "Y", 6: "Z",
            29: "0", 18: "1", 19: "2", 20: "3", 21: "4", 23: "5", 22: "6", 26: "7", 28: "8", 25: "9",
            27: "-", 24: "=", 33: "[", 30: "]", 42: "\\", 41: ";", 39: "'", 43: ",", 47: ".", 44: "/", 50: "`",
            49: "Space", 48: "Tab", 36: "Return", 51: "Delete", 117: "Forward Delete", 53: "Esc",
            115: "Home", 119: "End", 116: "Page Up", 121: "Page Down",
            123: "←", 124: "→", 125: "↓", 126: "↑",
        ]
        for (number, code) in functionKeyCodes.enumerated() { table[code] = "F\(number + 1)" }
        return table
    }()

    /// F1…F20, in order.
    static let functionKeyCodes: [UInt32] = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111,
                                             105, 107, 113, 106, 64, 79, 80, 90]

    static func isKnown(_ keyCode: UInt32) -> Bool { names[keyCode] != nil }
    static func isFunctionKey(_ keyCode: UInt32) -> Bool { functionKeyCodes.contains(keyCode) }
    static func name(for keyCode: UInt32) -> String {
        names[keyCode] ?? L10n.format("shortcut.key_numbered", String(keyCode))
    }
}

/// Glide's global shortcuts.
enum ShortcutRole: String, CaseIterable, Identifiable, Sendable {
    /// Opens Glide; held, push-to-talk.
    case glide
    /// Starts a conversation in any app without taking the keyboard; pressed again, ends it.
    case conversation
    /// Held: records a screen + system-sound clip for GPT-6.3 Astra.
    case astraClip

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .glide: return "Hyperglide"
        case .conversation: return L10n.tr("shortcut.role.conversation")
        case .astraClip: return L10n.tr("shortcut.role.astra_clip")
        }
    }

    var suggestions: [HotKeyCombo] {
        switch self {
        case .glide: return HotKeyCombo.glideSuggestions
        case .conversation: return HotKeyCombo.conversationSuggestions
        case .astraClip: return HotKeyCombo.astraClipSuggestions
        }
    }

    /// Whether the shortcut can be switched off (Glide's own shortcut is always there).
    var canBeCleared: Bool { self != .glide }
}
