import AppKit
import ApplicationServices
import Foundation
import GlideCore

/// Errors thrown by `T3VoiceAction`.
enum T3VoiceActionError: LocalizedError, Equatable {
    case appNotFound(bundleID: String, fallbackPath: String)
    case launchFailed(String)

    var errorDescription: String? {
        switch self {
        case let .appNotFound(bundleID, fallbackPath):
            return L10n.format("t3.error.not_found", bundleID, fallbackPath)
        case let .launchFailed(reason):
            return L10n.format("t3.error.launch_failed", reason)
        }
    }
}

/// Safe metadata read from the single currently focused AX element in T3 Code.
/// Never stores or returns the field's text content.
struct T3FocusedFieldMetadata: Equatable, Sendable {
    var role: String?
    var subrole: String?
    var title: String?
    var description: String?
    var placeholder: String?
    var domIdentifier: String?
    var domClasses: [String] = []
    var isEnabled: Bool?
    var isValueSettable: Bool?
    var isSecure: Bool = false
    /// UTF-16 length from `AXNumberOfCharacters`, when exposed.
    var characterCount: Int?
    /// Boolean-only emptiness signal when `AXNumberOfCharacters` is unavailable (never holds text).
    var hasNonEmptyValue: Bool?
}

/// Classification of T3 Code's active UI focus before preparing a voice draft.
enum T3FieldAssessment: Equatable, Sendable {
    case confirmedEmptyPrompt
    case nonEmptyField
    case unsafeOrOtherField(reason: String)
    case uncertain
}

/// Conservative classifier requiring positive confirmation of an empty T3 prompt field.
enum T3PromptFieldClassifier {
    private static let editableRoles: Set<String> = ["AXTextArea", "AXTextField"]

    private static let securityTokens: Set<String> = [
        "password", "passcode", "haslo", "secret", "token", "apikey", "klucz",
    ]
    private static let securityBigrams: [(String, String)] = [("api", "key")]

    private static let terminalTokens: Set<String> = [
        "terminal", "xterm", "pty", "shell", "zsh", "bash", "console", "konsola",
    ]
    private static let terminalBigrams: [(String, String)] = [("command", "line")]

    private static let otherFieldTokens: Set<String> = [
        "search", "szukaj", "wyszukaj", "filter", "filtr", "find", "znajdz",
        "branch", "galaz", "commit", "rename", "url", "path", "sciezka",
        "settings", "ustawienia", "login", "email",
    ]
    private static let otherFieldBigrams: [(String, String)] = [
        ("zmien", "nazwe"),
        ("model", "picker"),
        ("wybierz", "model"),
        ("select", "model"),
    ]

    private static let promptTokens: Set<String> = [
        "prompt", "message", "wiadomosc", "ask", "zapytaj", "chat", "composer",
        "followup", "reply", "odpowiedz", "wpisz", "napisz",
    ]
    private static let promptBigrams: [(String, String)] = [("follow", "up")]

    static func assess(_ metadata: T3FocusedFieldMetadata?) -> T3FieldAssessment {
        guard let metadata else { return .uncertain }

        if metadata.isSecure || metadata.subrole == (kAXSecureTextFieldSubrole as String) {
            return .unsafeOrOtherField(reason: L10n.tr("t3.field.confidential"))
        }

        let tokens = tokenizedMetadata(from: metadata)

        if matches(tokens, singletons: securityTokens, bigrams: securityBigrams) {
            return .unsafeOrOtherField(reason: L10n.tr("t3.field.confidential"))
        }
        if matches(tokens, singletons: terminalTokens, bigrams: terminalBigrams) {
            return .unsafeOrOtherField(reason: L10n.tr("t3.field.terminal"))
        }
        if metadata.subrole == (kAXSearchFieldSubrole as String)
            || matches(tokens, singletons: otherFieldTokens, bigrams: otherFieldBigrams) {
            return .unsafeOrOtherField(reason: L10n.tr("t3.field.other"))
        }

        guard let role = metadata.role, editableRoles.contains(role) else {
            return .uncertain
        }
        guard metadata.isEnabled != false, metadata.isValueSettable != false else {
            return .uncertain
        }
        guard matches(tokens, singletons: promptTokens, bigrams: promptBigrams) else {
            return .uncertain
        }

        if let count = metadata.characterCount {
            return count == 0 ? .confirmedEmptyPrompt : .nonEmptyField
        }
        if let hasNonEmpty = metadata.hasNonEmptyValue {
            return hasNonEmpty ? .nonEmptyField : .confirmedEmptyPrompt
        }
        return .uncertain
    }

    private static func tokenizedMetadata(from metadata: T3FocusedFieldMetadata) -> [String] {
        let parts: [String?] = [
            metadata.role,
            metadata.subrole,
            metadata.title,
            metadata.description,
            metadata.placeholder,
            metadata.domIdentifier,
            metadata.domClasses.joined(separator: " "),
        ]
        let combined = parts
            .compactMap { $0 }
            .joined(separator: " ")
            .replacingOccurrences(of: "ł", with: "l")
            .replacingOccurrences(of: "Ł", with: "l")
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "pl_PL"))
            .lowercased()

        return combined
            .split { !$0.isLetter && !$0.isNumber }
            .map(String.init)
    }

    private static func matches(_ tokens: [String], singletons: Set<String>, bigrams: [(String, String)]) -> Bool {
        if tokens.contains(where: { singletons.contains($0) }) {
            return true
        }
        guard tokens.count >= 2 else { return false }
        for idx in 0..<(tokens.count - 1) {
            if bigrams.contains(where: { $0.0 == tokens[idx] && $0.1 == tokens[idx + 1] }) {
                return true
            }
        }
        return false
    }
}

/// Abstracts workspace, AX focus inspection, paste, and clipboard access so `T3VoiceAction`
/// can be verified cleanly in unit tests without touching the live T3 Code app.
@MainActor
protocol T3VoiceEnvironment {
    func openOrActivateT3() async throws -> (pid: pid_t, isFrontmost: Bool)
    func waitUntilFrontmost(pid: pid_t, timeout: TimeInterval) async -> Bool
    func inspectFocusedField(pid: pid_t) async -> T3FocusedFieldMetadata?
    func pasteIntoConfirmedEmptyPrompt(_ draft: String, pid: pid_t) async -> Bool
    func copyToClipboard(_ text: String) -> Bool
}

/// Opens or activates T3 Code (Beta) (`com.t3tools.t3code`) and optionally prepares a voice draft
/// for manual review/sending — never pressing Enter, creating threads, or overwriting existing text.
@MainActor
enum T3VoiceAction {
    static let bundleID = "com.t3tools.t3code"
    static let fallbackAppPath = "/Applications/T3 Code (Beta).app"

    private static let frontmostTimeout: TimeInterval = 2.5

    /// Opens T3 Code (Beta), or activates it and prepares `draft` safely when non-empty.
    static func open(draft: String?) async throws -> String {
        try await open(draft: draft, environment: LiveT3VoiceEnvironment.shared)
    }

    /// Testable entry point using a supplied `T3VoiceEnvironment`.
    static func open(draft: String?, environment: T3VoiceEnvironment) async throws -> String {
        let launch = try await environment.openOrActivateT3()
        let isFrontmost: Bool
        if launch.isFrontmost {
            isFrontmost = true
        } else {
            isFrontmost = await environment.waitUntilFrontmost(pid: launch.pid, timeout: frontmostTimeout)
        }

        guard let cleanedDraft = draft?.trimmingCharacters(in: .whitespacesAndNewlines),
              !cleanedDraft.isEmpty else {
            return isFrontmost
                ? L10n.tr("t3.msg.activated")
                : L10n.tr("t3.msg.launched")
        }

        guard isFrontmost else {
            return clipboardFallbackMessage(
                prefix: L10n.tr("t3.msg.not_frontmost"),
                draft: cleanedDraft,
                environment: environment
            )
        }

        let metadata = await environment.inspectFocusedField(pid: launch.pid)
        switch T3PromptFieldClassifier.assess(metadata) {
        case .confirmedEmptyPrompt:
            if await environment.pasteIntoConfirmedEmptyPrompt(cleanedDraft, pid: launch.pid) {
                return L10n.tr("t3.msg.draft_ready")
            }
            return clipboardFallbackMessage(
                prefix: L10n.tr("t3.msg.paste_unverified"),
                draft: cleanedDraft,
                environment: environment
            )

        case .nonEmptyField:
            return clipboardFallbackMessage(
                prefix: L10n.tr("t3.msg.non_empty"),
                draft: cleanedDraft,
                environment: environment
            )

        case let .unsafeOrOtherField(reason):
            return clipboardFallbackMessage(
                prefix: L10n.format("t3.msg.unsafe_field", reason),
                draft: cleanedDraft,
                environment: environment
            )

        case .uncertain:
            return clipboardFallbackMessage(
                prefix: L10n.tr("t3.msg.uncertain_field"),
                draft: cleanedDraft,
                environment: environment
            )
        }
    }

    private static func clipboardFallbackMessage(
        prefix: String,
        draft: String,
        environment: T3VoiceEnvironment
    ) -> String {
        if environment.copyToClipboard(draft) {
            return L10n.format("t3.msg.clipboard_ok", prefix)
        }
        return L10n.format("t3.msg.clipboard_fail", prefix)
    }
}

// MARK: - Live macOS Environment

@MainActor
private final class LiveT3VoiceEnvironment: T3VoiceEnvironment {
    static let shared = LiveT3VoiceEnvironment()

    private nonisolated static let queryTimeout: Float = 0.3
    private static let manualAXSettle: Duration = .milliseconds(60)
    private static let frontmostPoll: Duration = .milliseconds(50)
    private static let pasteVerifyTimeout: TimeInterval = 1.5
    private static let pasteRestoreGrace: Duration = .milliseconds(100)
    private static let transientPasteboardType = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")

    private var preparedPIDs = Set<pid_t>()
    private lazy var inputController = InputController()

    func openOrActivateT3() async throws -> (pid: pid_t, isFrontmost: Bool) {
        if let running = NSRunningApplication.runningApplications(withBundleIdentifier: T3VoiceAction.bundleID)
            .first(where: { !$0.isTerminated }) {
            let activated = running.activate(options: [])
            if !activated, let appURL = running.bundleURL ?? resolveAppURL() {
                let config = NSWorkspace.OpenConfiguration()
                config.activates = true
                _ = try await NSWorkspace.shared.openApplication(at: appURL, configuration: config)
            }
            let front = NSWorkspace.shared.frontmostApplication?.processIdentifier == running.processIdentifier
            return (running.processIdentifier, front)
        }

        guard let appURL = resolveAppURL() else {
            throw T3VoiceActionError.appNotFound(
                bundleID: T3VoiceAction.bundleID,
                fallbackPath: T3VoiceAction.fallbackAppPath
            )
        }

        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        do {
            let app = try await NSWorkspace.shared.openApplication(at: appURL, configuration: config)
            let front = NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier
            return (app.processIdentifier, front)
        } catch {
            throw T3VoiceActionError.launchFailed(error.localizedDescription)
        }
    }

    func waitUntilFrontmost(pid: pid_t, timeout: TimeInterval) async -> Bool {
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        while ProcessInfo.processInfo.systemUptime < deadline {
            if Task.isCancelled { return false }
            if NSWorkspace.shared.frontmostApplication?.processIdentifier == pid {
                return true
            }
            try? await Task.sleep(for: Self.frontmostPoll)
        }
        return NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
    }

    func inspectFocusedField(pid: pid_t) async -> T3FocusedFieldMetadata? {
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else {
            return nil
        }

        let needsManualEnable = preparedPIDs.insert(pid).inserted
        if needsManualEnable {
            let enabled = await Task.detached(priority: .userInitiated) { () -> Bool in
                let app = AXUIElementCreateApplication(pid)
                AXUIElementSetMessagingTimeout(app, Self.queryTimeout)
                return AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue) == .success
            }.value
            if enabled {
                try? await Task.sleep(for: Self.manualAXSettle)
            } else {
                preparedPIDs.remove(pid)
            }
        }

        return await Task.detached(priority: .userInitiated) { () -> T3FocusedFieldMetadata? in
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, Self.queryTimeout)
            var focusedRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &focusedRef) == .success,
                  let focusedRef,
                  CFGetTypeID(focusedRef) == AXUIElementGetTypeID() else {
                return nil
            }
            return Self.readMetadata(of: focusedRef as! AXUIElement)
        }.value
    }

    func pasteIntoConfirmedEmptyPrompt(_ draft: String, pid: pid_t) async -> Bool {
        // Check the recipient again after the asynchronous Accessibility probe.
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return false }
        let probe = await ActuationAX.focusedTextProbe()
        let recheck = await inspectFocusedField(pid: pid)
        guard !Task.isCancelled, NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
              T3PromptFieldClassifier.assess(recheck) == .confirmedEmptyPrompt else { return false }

        let pasteboard = NSPasteboard.general
        let previousItems = Self.snapshot(of: pasteboard)
        let transientItem = NSPasteboardItem()
        transientItem.setString(draft, forType: .string)
        transientItem.setData(Data(), forType: Self.transientPasteboardType)

        pasteboard.clearContents()
        guard pasteboard.writeObjects([transientItem]) else {
            Self.restore(previousItems, to: pasteboard, ifChangeCount: pasteboard.changeCount)
            return false
        }
        let changeCount = pasteboard.changeCount

        // Paste only (⌘V); never press Return/Enter or send.
        await inputController.press([KeyCombo(modifiers: [.command], key: "v")])

        let inserted: Bool
        if let probe {
            inserted = await ActuationAX.waitForInsertion(
                of: draft.utf16.count,
                into: probe,
                timeout: Self.pasteVerifyTimeout
            )
        } else {
            inserted = await waitForNonEmptyPrompt(pid: pid, timeout: Self.pasteVerifyTimeout)
        }

        if inserted {
            try? await Task.sleep(for: Self.pasteRestoreGrace)
            Self.restore(previousItems, to: pasteboard, ifChangeCount: changeCount)
            return true
        }

        // The caller handles an unverified insert with a single clipboard fallback.
        return false
    }

    func copyToClipboard(_ text: String) -> Bool {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        return pasteboard.setString(text, forType: .string)
    }

    // MARK: - Helpers

    private func resolveAppURL() -> URL? {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: T3VoiceAction.bundleID) {
            return url
        }
        if FileManager.default.fileExists(atPath: T3VoiceAction.fallbackAppPath) {
            return URL(fileURLWithPath: T3VoiceAction.fallbackAppPath)
        }
        return nil
    }

    private func waitForNonEmptyPrompt(pid: pid_t, timeout: TimeInterval) async -> Bool {
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        while ProcessInfo.processInfo.systemUptime < deadline {
            if Task.isCancelled { return false }
            if let meta = await inspectFocusedField(pid: pid),
               T3PromptFieldClassifier.assess(meta) == .nonEmptyField {
                return true
            }
            try? await Task.sleep(for: Self.frontmostPoll)
        }
        return false
    }

    private nonisolated static func readMetadata(of element: AXUIElement) -> T3FocusedFieldMetadata {
        AXUIElementSetMessagingTimeout(element, queryTimeout)
        let attributes = [
            kAXRoleAttribute,
            kAXSubroleAttribute,
            kAXTitleAttribute,
            kAXDescriptionAttribute,
            kAXPlaceholderValueAttribute,
            "AXDOMIdentifier",
            "AXDOMClassList",
            kAXEnabledAttribute,
            kAXNumberOfCharactersAttribute,
        ] as CFArray

        var valuesRef: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(element, attributes, AXCopyMultipleAttributeOptions(), &valuesRef) == .success,
              let values = valuesRef as? [AnyObject],
              values.count == 9 else {
            return T3FocusedFieldMetadata()
        }

        let role = values[0] as? String
        let subrole = values[1] as? String
        let isSecure = (subrole == (kAXSecureTextFieldSubrole as String))

        var meta = T3FocusedFieldMetadata(
            role: role,
            subrole: subrole,
            title: values[2] as? String,
            description: values[3] as? String,
            placeholder: values[4] as? String,
            domIdentifier: values[5] as? String,
            domClasses: stringList(from: values[6]),
            isEnabled: boolValue(values[7]),
            isValueSettable: isAttributeSettable(element, kAXValueAttribute as CFString),
            isSecure: isSecure,
            characterCount: (values[8] as? NSNumber)?.intValue,
            hasNonEmptyValue: nil
        )

        // Never inspect AXValue on secure fields; only check emptiness boolean when characterCount is absent.
        if !isSecure, meta.characterCount == nil, role == "AXTextArea" || role == "AXTextField" {
            var valueRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &valueRef) == .success,
               let text = valueRef as? String {
                meta.hasNonEmptyValue = !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
        }
        return meta
    }

    private nonisolated static func isAttributeSettable(_ element: AXUIElement, _ attribute: CFString) -> Bool? {
        var settable = DarwinBoolean(false)
        guard AXUIElementIsAttributeSettable(element, attribute, &settable) == .success else { return nil }
        return settable.boolValue
    }

    private nonisolated static func boolValue(_ object: AnyObject) -> Bool? {
        guard CFGetTypeID(object) == CFBooleanGetTypeID() else { return nil }
        return (object as! Bool)
    }

    private nonisolated static func stringList(from object: AnyObject) -> [String] {
        if let array = object as? [String] { return array }
        if let single = object as? String {
            return single.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        }
        return []
    }

    private static func snapshot(of pasteboard: NSPasteboard) -> [NSPasteboardItem] {
        (pasteboard.pasteboardItems ?? []).compactMap { item in
            let copy = NSPasteboardItem()
            var hasData = false
            for type in item.types {
                if let data = item.data(forType: type) {
                    copy.setData(data, forType: type)
                    hasData = true
                }
            }
            return hasData ? copy : nil
        }
    }

    private static func restore(_ items: [NSPasteboardItem], to pasteboard: NSPasteboard, ifChangeCount expected: Int) {
        guard pasteboard.changeCount == expected else { return }
        pasteboard.clearContents()
        if !items.isEmpty {
            pasteboard.writeObjects(items)
        }
    }
}
