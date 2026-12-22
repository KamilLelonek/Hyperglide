import AppKit
import ApplicationServices
import GlideCore

/// Accessibility helpers for the executor.
///
/// Every query sets a short per-element messaging timeout first, so an unresponsive app can
/// stall a call for at most a fraction of a second instead of the 6 s system default. The
/// global (system-wide) timeout is never changed, because that would affect perception too.
enum ActuationAX {
    /// Result of re-reading an element's frame.
    enum FrameReading {
        case frame(CGRect)
        /// The element no longer exists.
        case gone
        /// The frame couldn't be read (timeout, unsupported attribute, no permission).
        case unavailable
    }

    enum PressOutcome: Sendable {
        case performed
        case unsupported
        case failed
    }

    /// Whether the focused element is a password field.
    enum FieldSecurity: Sendable {
        case secure
        case notSecure
        /// The focus couldn't be read (the app didn't answer, or AX failed): it may be secure.
        case unknown
    }

    /// The keyboard focus at one moment.
    struct FocusedField: @unchecked Sendable {
        /// nil when nothing is focused, the focus is in Glide, or it couldn't be read.
        var element: AXUIElement?
        var role: String?
        var security: FieldSecurity
        /// The field's title, description and placeholder and the text of the element that labels it, as far
        /// as it has them; its help text only when it has none of those.
        var labels: [String] = []

        /// A password field, by its kind or by its label (a password shown as plain text is an
        /// ordinary text field, a table cell or a custom editor). The label doesn't count on something
        /// that clearly takes no text, so a "Forgot password?" button or a "Passwords" window is not one.
        /// A label that was read counts even when the rest of the reading failed (`.unknown`).
        var isPassword: Bool {
            if security == .secure { return true }
            if let role, SetFocusCheck.neverTakesText(role: role) { return false }
            return labels.contains(where: ConsentGuard.isPasswordLabel)
        }

        /// Both readings name the same (known) element.
        func isSameElement(as other: FocusedField) -> Bool {
            guard let element, let otherElement = other.element else { return false }
            return CFEqual(element, otherElement)
        }
    }

    /// A text element's length (UTF-16 units) and selection, read together.
    struct TextState: Sendable {
        var length: Int?
        var selectionLocation: Int?
        var selectionLength: Int?

        /// Whether exactly `count` units were inserted since `before`. Both the length and the caret must
        /// be known in both readings and agree.
        func shows(inserted count: Int, since before: TextState) -> Bool {
            guard let length, let oldLength = before.length,
                  let selectionLocation, let oldLocation = before.selectionLocation else { return false }
            return length == oldLength - (before.selectionLength ?? 0) + count
                && selectionLocation == oldLocation + count && (selectionLength ?? 0) == 0
        }
    }

    /// The focused text element and its state just before a paste.
    struct TextProbe: @unchecked Sendable {
        let element: AXUIElement
        let state: TextState
    }

    /// Per-element timeout for frame and focus queries.
    static let queryTimeout: Float = 0.3
    /// Second try for a focus read that timed out. Focus reads run off the main thread, so the
    /// longer limit never stalls the UI.
    static let retryTimeout: Float = 1
    /// Per-element timeout for AXPress. Pressing a menu bar item (or an item that opens a modal)
    /// blocks until the menu or modal closes. The request is already delivered when the timeout
    /// hits, so a timeout counts as performed and this short value just bounds the wait.
    static let pressTimeout: Float = 0.1
    private static let textPoll: Duration = .milliseconds(50)

    /// The element's live frame in Quartz global points (position and size read in one round trip).
    static func currentFrame(of element: AXUIElement) -> FrameReading {
        AXUIElementSetMessagingTimeout(element, queryTimeout)
        let attributes = [kAXPositionAttribute, kAXSizeAttribute] as CFArray
        var values: CFArray?
        let status = AXUIElementCopyMultipleAttributeValues(element, attributes, AXCopyMultipleAttributeOptions(), &values)
        if status == .invalidUIElement { return .gone }
        guard status == .success, let list = values as? [AnyObject], list.count == 2 else { return .unavailable }
        guard let position = axValue(list[0]), let size = axValue(list[1]) else { return .unavailable }

        var origin = CGPoint.zero
        var extent = CGSize.zero
        if AXValueGetValue(position, .cgPoint, &origin), AXValueGetValue(size, .cgSize, &extent) {
            return .frame(CGRect(origin: origin, size: extent))
        }
        // Per-attribute failures come back as AXValues of type .axError.
        var error = AXError.success
        if AXValueGetValue(position, .axError, &error), error == .invalidUIElement { return .gone }
        return .unavailable
    }

    /// The system-wide keyboard focus and whether it is a password field, read off the main
    /// thread. A read that times out is retried once with a longer limit; a focus that still
    /// can't be read is `.unknown`, never "not secure". Focus inside Glide counts as not
    /// secure: keys sent there never reach another app's password field (and the executor hands
    /// the keyboard back to the controlled app before it reads the focus).
    ///
    /// Equivalent to `AXFocusedUIElement` of the system-wide element, but asked of the focused
    /// application directly so the query can carry its own short timeout.
    @MainActor
    static func focusedField() async -> FocusedField {
        let context = FocusContext.current()
        return await Task.detached(priority: .userInitiated) { readFocusedField(context) }.value
    }

    /// Reads any element the way `focusedField` reads the focused one, off the main thread.
    static func describeField(_ element: AXUIElement) async -> FocusedField {
        let box = ElementBox(element: element)
        return await Task.detached(priority: .userInitiated) { () -> FocusedField in
            var partial: FocusedField?
            for timeout in [queryTimeout, retryTimeout] {
                guard let field = describe(box.element, using: .live(timeout: timeout)) else { continue }
                if field.security != .unknown || field.isPassword { return field }
                partial = field
            }
            return partial ?? FocusedField(element: box.element, role: nil, security: .unknown)
        }.value
    }

    /// The length and selection of `element`; nil when it reports neither.
    static func textState(of element: AXUIElement) async -> TextState? {
        let box = ElementBox(element: element)
        return await Task.detached(priority: .userInitiated) { readTextState(box.element) }.value
    }

    /// The focused text element and its current length and selection, to notice when a paste
    /// has landed. Nil when there is no readable text element outside Glide.
    @MainActor
    static func focusedTextProbe() async -> TextProbe? {
        let context = FocusContext.current()
        return await Task.detached(priority: .userInitiated) { () -> TextProbe? in
            guard case .element(let element) = lookUpFocus(context, timeout: queryTimeout),
                  let state = readTextState(element) else { return nil }
            return TextProbe(element: element, state: state)
        }.value
    }

    /// Waits until `probe`'s element shows at least half of `count` inserted UTF-16 units (by its
    /// length, or by caret position when it reports no length), i.e. the app has handled the
    /// paste. Half, because apps may drop characters (newlines in a single-line field), and
    /// because a smaller change can come from earlier keystrokes the app was still processing.
    /// Returns false after `timeout` or on cancellation. Runs off the main thread.
    static func waitForInsertion(of count: Int, into probe: TextProbe, timeout: TimeInterval) async -> Bool {
        let needed = max(1, count / 2)
        let base = probe.state
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        while ProcessInfo.processInfo.systemUptime < deadline {
            do { try await Task.sleep(for: textPoll) } catch { return false }
            guard let state = readTextState(probe.element) else { continue }
            if let length = state.length, let baseLength = base.length {
                if length - (baseLength - (base.selectionLength ?? 0)) >= needed { return true }
            } else if let caret = state.selectionLocation, let baseCaret = base.selectionLocation,
                      caret - baseCaret >= needed {
                return true
            }
        }
        return false
    }

    /// Performs AXPress off the main thread if the element supports it.
    static func press(_ element: AXUIElement) async -> PressOutcome {
        let box = ElementBox(element: element)
        return await Task.detached(priority: .userInitiated) { () -> PressOutcome in
            AXUIElementSetMessagingTimeout(box.element, pressTimeout)
            var names: CFArray?
            guard AXUIElementCopyActionNames(box.element, &names) == .success,
                  let actions = names as? [String], actions.contains(kAXPressAction) else { return .unsupported }
            switch AXUIElementPerformAction(box.element, kAXPressAction as CFString) {
            case .success, .cannotComplete: return .performed
            default: return .failed
            }
        }.value
    }

    // MARK: - Private

    /// AXUIElement is an immutable CF handle that is safe to use from any thread.
    private struct ElementBox: @unchecked Sendable {
        let element: AXUIElement
    }

    /// The frontmost app (fallback for the focused-application lookup) and Glide's own pid,
    /// captured on the main thread for reads that run in the background.
    private struct FocusContext: Sendable {
        let frontmostPID: pid_t?
        let ownPID: pid_t

        @MainActor
        static func current() -> FocusContext {
            FocusContext(frontmostPID: NSWorkspace.shared.frontmostApplication?.processIdentifier,
                         ownPID: ProcessInfo.processInfo.processIdentifier)
        }
    }

    private enum FocusLookup {
        case element(AXUIElement)
        /// Glide itself has keyboard focus.
        case ownProcess
        /// The app reports no focused element (or doesn't support the attribute).
        case nothing
        /// The app didn't answer in time.
        case timedOut
        /// No focused app, or AX failed (e.g. no permission).
        case failed
    }

    private static func lookUpFocus(_ context: FocusContext, timeout: Float) -> FocusLookup {
        guard let app = focusedApplication(frontmostPID: context.frontmostPID) else { return .failed }
        // Querying our own process could stall until the timeout while the main thread waits.
        var pid: pid_t = 0
        if AXUIElementGetPid(app, &pid) == .success, pid == context.ownPID { return .ownProcess }
        AXUIElementSetMessagingTimeout(app, timeout)
        var focusedRef: CFTypeRef?
        switch AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &focusedRef) {
        case .success:
            guard let focused = axElement(focusedRef) else { return .nothing }
            return .element(focused)
        case .cannotComplete:
            return .timedOut
        case .noValue, .attributeUnsupported, .notImplemented, .invalidUIElement:
            return .nothing
        default:
            return .failed
        }
    }

    private static func readFocusedField(_ context: FocusContext) -> FocusedField {
        var partial: FocusedField?
        for timeout in [queryTimeout, retryTimeout] {
            switch lookUpFocus(context, timeout: timeout) {
            case .element(let element):
                // A partial answer gets the second try too, before the kind counts as unknown. A password
                // label in it is enough.
                guard let field = describe(element, using: .live(timeout: timeout)) else { continue }
                if field.security != .unknown || field.isPassword { return field }
                partial = field
            case .ownProcess, .nothing:
                return FocusedField(element: nil, role: nil, security: .notSecure)
            case .timedOut:
                continue
            case .failed:
                return FocusedField(element: nil, role: nil, security: .unknown)
            }
        }
        return partial ?? FocusedField(element: nil, role: nil, security: .unknown)
    }

    /// The two kinds of accessibility reads `describe` makes; tests answer them.
    struct FieldReader {
        var values: (_ element: AXUIElement, _ attributes: [String]) -> (status: AXError, values: [AnyObject])
        var value: (_ element: AXUIElement, _ attribute: String) -> (status: AXError, value: AnyObject?)
        /// The app that the element belongs to.
        var bundleID: (_ element: AXUIElement) -> String? = { _ in nil }

        static func live(timeout: Float) -> FieldReader {
            FieldReader(values: { element, attributes in
                AXUIElementSetMessagingTimeout(element, timeout)
                var values: CFArray?
                let status = AXUIElementCopyMultipleAttributeValues(element, attributes as CFArray,
                                                                    AXCopyMultipleAttributeOptions(), &values)
                return (status, values as? [AnyObject] ?? [])
            }, value: { element, attribute in
                AXUIElementSetMessagingTimeout(element, timeout)
                var value: CFTypeRef?
                let status = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
                return (status, value)
            }, bundleID: { element in
                var pid: pid_t = 0
                guard AXUIElementGetPid(element, &pid) == .success else { return nil }
                return NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
            })
        }
    }

    /// A read that says for sure what the attribute is, or that there is none.
    private static func isSettled(_ status: AXError) -> Bool {
        status == .success || status == .noValue || status == .attributeUnsupported
    }

    /// Role, secure-ness and labels of an element; nil when it didn't answer in time or went away
    /// mid-read (focus moved), so the caller tries again. Every label that could be read is kept; when
    /// any read failed, the kind of an otherwise ordinary field is unknown.
    static func describe(_ element: AXUIElement, using read: FieldReader) -> FocusedField? {
        let basic = read.values(element, [kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute,
                                          kAXPlaceholderValueAttribute])
        var field: FocusedField
        switch basic.status {
        case .success: field = focusedField(element, values: basic.values, bundleID: { read.bundleID(element) })
        case .cannotComplete, .invalidUIElement: return nil
        default: field = FocusedField(element: element, role: nil, security: .unknown)
        }
        // More labels can't change a protected field, or something that takes no text.
        if field.security == .secure { return field }
        if let role = field.role, SetFocusCheck.neverTakesText(role: role) { return field }

        var allSettled = true
        func text(_ element: AXUIElement, _ attribute: String) -> String? {
            let answer = read.value(element, attribute)
            if !isSettled(answer.status) || (answer.status == .success && !(answer.value is String)) { allSettled = false }
            return answer.status == .success ? answer.value as? String : nil
        }
        var linked: [String] = []
        let link = read.value(element, kAXTitleUIElementAttribute)
        if link.status == .success, let title = axElement(link.value) {
            // The separate label beside the field. Its value is read only when it is static text.
            let answer = read.values(title, [kAXRoleAttribute, kAXTitleAttribute, kAXDescriptionAttribute])
            if answer.status == .success, answer.values.count == 3 {
                if answer.values.contains(where: isUnsettledAXError) { allSettled = false }
                linked = answer.values.dropFirst().compactMap { $0 as? String }
                if answer.values[0] as? String == kAXStaticTextRole, let value = text(title, kAXValueAttribute) { linked.append(value) }
            } else {
                allSettled = false
            }
        } else if link.status == .success || !isSettled(link.status) {
            allSettled = false
        }
        field = adding(linked: linked, help: text(element, kAXHelpAttribute), to: field)
        if !allSettled { field.security = .unknown }
        return field
    }

    /// Adds the labels that take further reads. Help is often a sentence about the whole form ("Enter your
    /// e-mail and password"), so it counts only for a field without any other label, as in the element list.
    static func adding(linked: [String], help: @autoclosure () -> String?, to field: FocusedField) -> FocusedField {
        var result = field
        result.labels += linked
        if result.labels.allSatisfy({ $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }), let help = help() {
            result.labels.append(help)
        }
        return result
    }

    /// Builds the reading from role, subrole, title, description and placeholder, in that order. An
    /// attribute the field doesn't have is fine; one that failed to read leaves the kind unknown.
    static func focusedField(_ element: AXUIElement, values: [AnyObject],
                             bundleID: () -> String? = { nil }) -> FocusedField {
        guard values.count == 5 else { return FocusedField(element: element, role: nil, security: .unknown) }
        let secure = kAXSecureTextFieldSubrole as String
        let security: FieldSecurity
        if values.prefix(2).contains(where: { ($0 as? String) == secure }) {
            security = .secure
        } else {
            // Apple Notes always fails on the description of a note's text area. Only that app, role, attribute and
            // error are let through; everything else that failed to read leaves the kind unknown.
            let isUnknown = values.enumerated().contains { index, value in
                guard isUnsettledAXError(value) else { return false }
                return !(index == 3 && axError(value) == .failure && values[0] as? String == kAXTextAreaRole
                         && bundleID() == "com.apple.Notes")
            }
            security = isUnknown ? .unknown : .notSecure
        }
        return FocusedField(element: element, role: values[0] as? String, security: security,
                            labels: values.dropFirst(2).compactMap { $0 as? String })
    }

    /// Length and selection of a text element; nil if it reports neither.
    private static func readTextState(_ element: AXUIElement) -> TextState? {
        AXUIElementSetMessagingTimeout(element, queryTimeout)
        let attributes = [kAXNumberOfCharactersAttribute, kAXSelectedTextRangeAttribute] as CFArray
        var values: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(element, attributes, AXCopyMultipleAttributeOptions(), &values) == .success,
              let list = values as? [AnyObject], list.count == 2 else { return nil }
        let length = (list[0] as? NSNumber)?.intValue
        var range = CFRange()
        var hasRange = false
        if let value = axValue(list[1]) { hasRange = AXValueGetValue(value, .cfRange, &range) }
        guard length != nil || hasRange else { return nil }
        return TextState(length: length,
                         selectionLocation: hasRange ? range.location : nil,
                         selectionLength: hasRange ? range.length : nil)
    }

    private static func focusedApplication(frontmostPID: pid_t?) -> AXUIElement? {
        let systemWide = AXUIElementCreateSystemWide()
        var appRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(systemWide, kAXFocusedApplicationAttribute as CFString, &appRef) == .success,
           let app = axElement(appRef) {
            return app
        }
        guard let frontmostPID else { return nil }
        return AXUIElementCreateApplication(frontmostPID)
    }

    private static func axElement(_ ref: CFTypeRef?) -> AXUIElement? {
        guard let ref, CFGetTypeID(ref) == AXUIElementGetTypeID() else { return nil }
        return (ref as! AXUIElement)
    }

    private static func axValue(_ object: AnyObject) -> AXValue? {
        guard CFGetTypeID(object) == AXValueGetTypeID() else { return nil }
        return (object as! AXValue)
    }
}

// MARK: - Re-checking a target

extension ActuationAX {
    /// An element's role, name and enabled state as it is now.
    struct Identity {
        var role: String?
        var title: String?
        var description: String?
        /// `AXEnabled`; nil when the element doesn't report it.
        var enabled: Bool?

        /// The name a person sees: the title, else the description.
        var label: String? {
            for candidate in [title, description] {
                if let text = candidate?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty { return text }
            }
            return nil
        }
    }

    /// Reads role, title, description and enabled state in one round trip; nil when the element can't be read.
    static func identity(of element: AXUIElement) -> Identity? {
        AXUIElementSetMessagingTimeout(element, queryTimeout)
        let attributes = [kAXRoleAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXEnabledAttribute] as CFArray
        var values: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(element, attributes, AXCopyMultipleAttributeOptions(), &values) == .success,
              let list = values as? [AnyObject], list.count == 4,
              !list.contains(where: isFatalAXError) else { return nil }
        func string(_ object: AnyObject) -> String? { object as? String }
        return Identity(role: string(list[0]), title: string(list[1]), description: string(list[2]),
                        enabled: boolValue(list[3]))
    }

    /// What is on top at `point` compared with the element about to be clicked.
    enum Coverage {
        case clear
        /// Another app's window is on top (a dialog, a notification, a window that moved).
        case coveredByApp(String)
        /// Another window of the same app is on top (a popover, a new window).
        case coveredByWindow(String?)
        /// A sheet of the target's own window is open and takes the click (a sheet reports its parent
        /// as its window, so this is told apart by the elements' top-level elements).
        case coveredBySheet
        /// Couldn't tell (no hit, Glide's own overlay on top, an element without a window).
        case unknown
    }

    /// Hit-tests `point` and compares the element found there with `element` (of process `pid`).
    static func coverage(at point: CGPoint, of element: AXUIElement, pid: pid_t) -> Coverage {
        let systemWide = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(systemWide, queryTimeout)
        var hitRef: AXUIElement?
        guard AXUIElementCopyElementAtPosition(systemWide, Float(point.x), Float(point.y), &hitRef) == .success,
              let hit = hitRef else { return .unknown }
        var hitPID: pid_t = 0
        guard AXUIElementGetPid(hit, &hitPID) == .success else { return .unknown }
        if hitPID == ProcessInfo.processInfo.processIdentifier { return .unknown }
        if hitPID != pid {
            let name = NSRunningApplication(processIdentifier: hitPID)?.localizedName ?? "another app"
            // The Dock and the menu bar sit above everything; elements there have their own pid.
            return .coveredByApp(name)
        }
        guard let hitWindow = window(of: hit), let targetWindow = window(of: element) else { return .unknown }
        if CFEqual(hitWindow, targetWindow) {
            // The target itself under the point (the usual click) can't be behind anything.
            return !CFEqual(hit, element) && isBehindSheet(target: element, hit: hit) ? .coveredBySheet : .clear
        }
        AXUIElementSetMessagingTimeout(hitWindow, queryTimeout)
        var titleRef: CFTypeRef?
        AXUIElementCopyAttributeValue(hitWindow, kAXTitleAttribute as CFString, &titleRef)
        let title = (titleRef as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return .coveredByWindow(title?.isEmpty == false ? title : nil)
    }

    private static func window(of element: AXUIElement) -> AXUIElement? {
        AXUIElementSetMessagingTimeout(element, queryTimeout)
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXWindowAttribute as CFString, &ref) == .success else { return nil }
        return axElement(ref)
    }

    /// Whether the point hits a sheet while the target is in the window behind it: their top-level
    /// elements (window, sheet or drawer) differ and the hit's is a sheet. False when a read fails.
    private static func isBehindSheet(target: AXUIElement, hit: AXUIElement) -> Bool {
        guard let hitTop = attributeElement(hit, kAXTopLevelUIElementAttribute),
              let targetTop = attributeElement(target, kAXTopLevelUIElementAttribute),
              !CFEqual(hitTop, targetTop) else { return false }
        return stringAttribute(hitTop, kAXRoleAttribute) == kAXSheetRole
    }

    private static func attributeElement(_ element: AXUIElement, _ attribute: String) -> AXUIElement? {
        AXUIElementSetMessagingTimeout(element, queryTimeout)
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &ref) == .success else { return nil }
        return axElement(ref)
    }

    private static func stringAttribute(_ element: AXUIElement, _ attribute: String) -> String? {
        AXUIElementSetMessagingTimeout(element, queryTimeout)
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &ref) == .success else { return nil }
        return ref as? String
    }

    /// A boolean attribute value from a batched read (CFBoolean or a number); nil for anything else,
    /// including the in-place error a batched read gives for an unsupported attribute.
    private static func boolValue(_ object: AnyObject) -> Bool? {
        let type = CFGetTypeID(object)
        if type == CFBooleanGetTypeID() { return CFBooleanGetValue((object as! CFBoolean)) }
        if type == CFNumberGetTypeID() { return (object as? NSNumber)?.boolValue }
        return nil
    }
}

// MARK: - What Return or Space would press

extension ActuationAX {
    /// Elements visited, and texts kept, while reading a sheet's or window's text.
    private static let maxTextVisits = 60
    private static let maxTexts = 40
    /// Total time the key check may spend reading. Each read is capped by `queryTimeout`, but the
    /// sheet search and text walk share this limit. An incomplete read stops the key.
    private static let keyTargetBudget: UInt64 = 400_000_000

    /// A deadline for the key check's reads.
    private struct ReadBudget {
        let deadline: UInt64

        init(nanoseconds: UInt64) { deadline = DispatchTime.now().uptimeNanoseconds + nanoseconds }

        var isSpent: Bool { DispatchTime.now().uptimeNanoseconds >= deadline }
    }

    /// The focused element and the default button of the sheet or window the keys go to, read live
    /// off the main thread with the short query timeout. The container's text is read only when it
    /// could change the answer (`LiveKeyCheck.needsContainerText`). Nil stops the key when focus
    /// or the default action could not be verified.
    @MainActor
    static func keyTarget(for key: String) async -> LiveKeyCheck.Target? {
        let context = FocusContext.current()
        return await Task.detached(priority: .userInitiated) { readKeyTarget(context, key: key) }.value
    }

    private static func readKeyTarget(_ context: FocusContext, key: String) -> LiveKeyCheck.Target? {
        let budget = ReadBudget(nanoseconds: keyTargetBudget)
        var focused: UIElementInfo?
        var container: AXUIElement?
        switch lookUpFocus(context, timeout: queryTimeout) {
        case .element(let element):
            guard let read = readFocusedForKeys(element) else { return nil }
            focused = read.info
            container = read.topLevel
        case .nothing:
            break
        case .ownProcess, .timedOut, .failed:
            return nil
        }
        // Space, or Return in a text area, presses at most the focused element: when that is not a
        // button that could accept a warning, nothing more can change the answer (typing a note line
        // by line, or Space to scroll, costs two reads).
        let wantsDefault = LiveKeyCheck.defaultButtonCounts(key: key, focused: focused)
        guard wantsDefault || LiveKeyCheck.needsContainerText(key: key, focused: focused, defaultButton: nil) else {
            return LiveKeyCheck.Target(focused: focused, defaultButton: nil)
        }
        if container == nil, !budget.isSpent, let app = focusedApplication(frontmostPID: context.frontmostPID) {
            container = attributeElement(app, kAXFocusedWindowAttribute)
        }
        guard let container, let active = activeContainer(container, budget: budget) else { return nil }
        var target = LiveKeyCheck.Target(focused: focused, defaultButton: nil)
        if wantsDefault {
            switch defaultButton(in: active) {
            case .unreadable: return nil
            case .absent: break
            case .found(_, let info): target.defaultButton = info
            }
        }
        guard !budget.isSpent else { return nil }
        if LiveKeyCheck.needsContainerText(key: key, focused: focused, defaultButton: target.defaultButton) {
            target.containerText = containerText(active, budget: budget)
        }
        return budget.isSpent ? nil : target
    }

    enum DefaultButtonRead {
        case absent
        case found(AXUIElement, UIElementInfo)
        case unreadable
    }

    static func defaultButtonRead(status: AXError, value: CFTypeRef?) -> DefaultButtonRead {
        if status == .noValue { return .absent }
        guard status == .success, let element = axElement(value), let info = buttonInfo(element),
              !info.label.isEmpty else { return .unreadable }
        return .found(element, info)
    }

    private static func defaultButton(in container: AXUIElement) -> DefaultButtonRead {
        AXUIElementSetMessagingTimeout(container, queryTimeout)
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(container, kAXDefaultButtonAttribute as CFString, &value)
        return defaultButtonRead(status: status, value: value)
    }

    /// The focused element as the key check sees it, and its top-level element (window or sheet).
    private static func readFocusedForKeys(_ element: AXUIElement) -> (info: UIElementInfo, topLevel: AXUIElement?)? {
        AXUIElementSetMessagingTimeout(element, queryTimeout)
        let attributes = [kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute,
                          kAXEnabledAttribute, kAXTopLevelUIElementAttribute] as CFArray
        var values: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(element, attributes, AXCopyMultipleAttributeOptions(), &values) == .success,
              let list = values as? [AnyObject], list.count == 6, list[0] is String,
              !list.contains(where: isFatalAXError) else { return nil }
        let identity = Identity(role: list[0] as? String, title: list[2] as? String, description: list[3] as? String,
                                enabled: boolValue(list[4]))
        let info = UIElementInfo(id: 0, role: identity.role ?? "", subrole: list[1] as? String, label: identity.label ?? "",
                                 frame: .zero, enabled: identity.enabled ?? true, focused: true)
        return (info, axElement(list[5]))
    }

    /// A button's role, name and enabled state, for the default button.
    private static func buttonInfo(_ element: AXUIElement) -> UIElementInfo? {
        guard let identity = identity(of: element), let role = identity.role else { return nil }
        return UIElementInfo(id: 0, role: role, label: identity.label ?? "", frame: .zero, enabled: identity.enabled ?? true)
    }

    /// Return the sheet that would receive the key, or the window when the search found no sheet.
    private static func activeContainer(_ window: AXUIElement, budget: ReadBudget) -> AXUIElement? {
        guard !budget.isSpent, let role = stringAttribute(window, kAXRoleAttribute) else { return nil }
        guard role == kAXWindowRole else { return window }
        var array: CFArray?
        guard AXUIElementCopyAttributeValues(window, kAXChildrenAttribute as CFString, 0, maxConsentVisits + 1,
                                             &array) == .success,
              let children = array as? [AnyObject], children.count <= maxConsentVisits else { return nil }
        for child in children.reversed() {
            guard !budget.isSpent, let element = axElement(child),
                  let role = stringAttribute(element, kAXRoleAttribute) else { return nil }
            if role == kAXSheetRole { return element }
        }
        return budget.isSpent ? nil : window
    }

    /// The title and first texts of a sheet or window (`ElementLayers.dialogText`), from a bounded
    /// breadth-first walk that never enters a password field or a web page. Nil when it has none.
    private static func containerText(_ container: AXUIElement, budget: ReadBudget) -> String? {
        let attributes = [kAXRoleAttribute, kAXSubroleAttribute, kAXValueAttribute, kAXTitleAttribute,
                          kAXChildrenAttribute] as CFArray
        var title: String?
        var texts: [String] = []
        var queue = [container]
        var head = 0
        while head < queue.count, head < maxTextVisits, texts.count < maxTexts, !budget.isSpent {
            let element = queue[head]
            head += 1
            AXUIElementSetMessagingTimeout(element, queryTimeout)
            var values: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(element, attributes, AXCopyMultipleAttributeOptions(), &values) == .success,
                  let list = values as? [AnyObject], list.count == 5 else { continue }
            let role = list[0] as? String
            let subrole = list[1] as? String
            if role == kAXSecureTextFieldSubrole || subrole == kAXSecureTextFieldSubrole || role == "AXWebArea" { continue }
            if head == 1 {
                title = list[3] as? String
            } else if role == kAXStaticTextRole, let text = (list[2] as? String) ?? (list[3] as? String) {
                texts.append(text)
            }
            let room = maxTextVisits - queue.count
            if room > 0, let children = list[4] as? [AnyObject] {
                queue.append(contentsOf: children.lazy.compactMap(axElement).prefix(room))
            }
        }
        return ElementLayers.dialogText(title: title, texts: texts)
    }
}

// MARK: - Focusing a field

extension ActuationAX {
    /// Asks the app to give `element` keyboard focus (`AXFocused` = true), off the main thread.
    /// True when the app accepted the request; the caller still reads the focus back, because
    /// accepting doesn't always mean the element got it (and AX focus never activates an app).
    static func setFocused(_ element: AXUIElement) async -> Bool {
        let box = ElementBox(element: element)
        return await Task.detached(priority: .userInitiated) { () -> Bool in
            AXUIElementSetMessagingTimeout(box.element, queryTimeout)
            return AXUIElementSetAttributeValue(box.element, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success
        }.value
    }

    /// How `focused` relates to `target`: the same element, inside it or around it (within
    /// `maxHops` parents: a combo box and its inner text field), different, or unknown when no
    /// focused element was read. The parent walks run off the main thread and stop at the window.
    static func relation(of focused: AXUIElement?, to target: AXUIElement,
                         maxHops: Int = 4) async -> SetFocusCheck.FocusRelation {
        guard let focused else { return .unknown }
        if CFEqual(focused, target) { return .same }
        let focusedBox = ElementBox(element: focused)
        let targetBox = ElementBox(element: target)
        return await Task.detached(priority: .userInitiated) { () -> SetFocusCheck.FocusRelation in
            if hasAncestor(focusedBox.element, equalTo: targetBox.element, maxHops: maxHops) { return .inside }
            if hasAncestor(targetBox.element, equalTo: focusedBox.element, maxHops: maxHops) { return .around }
            return .different
        }.value
    }

    /// Whether `element` sits inside a web page (an `AXWebArea` among its parents, up to the
    /// window). Nil when the walk couldn't finish: a read failed or it took more than `maxHops`
    /// parents (web form fields sit deep). Callers treat nil as "maybe inside a page".
    static func isInsideWebArea(_ element: AXUIElement, maxHops: Int = 30) async -> Bool? {
        let box = ElementBox(element: element)
        return await Task.detached(priority: .userInitiated) { () -> Bool? in
            var current = box.element
            for _ in 0..<maxHops {
                guard let step = roleAndParent(of: current) else { return nil }
                if step.role == "AXWebArea" { return true }
                if step.role == kAXWindowRole || step.role == kAXApplicationRole { return false }
                // The chain broke before reaching the window: unknown, not "outside a page".
                guard let parent = step.parent else { return nil }
                current = parent
            }
            return nil
        }.value
    }

    /// The process that owns `element` (no round trip to the app).
    static func pid(of element: AXUIElement) -> pid_t? {
        var pid: pid_t = 0
        return AXUIElementGetPid(element, &pid) == .success ? pid : nil
    }

    /// Walks up from `element` (at most `maxHops` parents, stopping at the window) looking for
    /// `ancestor`.
    private static func hasAncestor(_ element: AXUIElement, equalTo ancestor: AXUIElement, maxHops: Int) -> Bool {
        var current = element
        for _ in 0..<maxHops {
            guard let step = roleAndParent(of: current),
                  step.role != kAXWindowRole, step.role != kAXApplicationRole,
                  let parent = step.parent else { return false }
            if CFEqual(parent, ancestor) { return true }
            current = parent
        }
        return false
    }

    /// Role and parent in one round trip; nil when the element can't be read.
    private static func roleAndParent(of element: AXUIElement) -> (role: String?, parent: AXUIElement?)? {
        AXUIElementSetMessagingTimeout(element, queryTimeout)
        let attributes = [kAXRoleAttribute, kAXParentAttribute] as CFArray
        var values: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(element, attributes, AXCopyMultipleAttributeOptions(), &values) == .success,
              let list = values as? [AnyObject], list.count == 2 else { return nil }
        return (role: list[0] as? String, parent: axElement(list[1]))
    }
}

// MARK: - Live consent snapshots

extension ActuationAX {
    private static let axIdentifierAttribute = "AXIdentifier"
    private static let maxConsentVisits = 120
    private static let consentBudget: UInt64 = 600_000_000
    private static let formControlRoles: Set<String> = [
        "AXTextField", "AXTextArea", "AXSecureTextField", "AXComboBox", "AXPopUpButton",
        "AXCheckBox", "AXRadioButton", "AXSwitch", "AXDateField", "AXSlider",
    ]
    private static let fatalAXErrors: Set<AXError> = [
        .cannotComplete, .failure, .apiDisabled, .invalidUIElement, .notEnoughPrecision,
    ]

    /// Hit-tested element info for coordinate clicks and drops.
    struct HitElement: @unchecked Sendable {
        var element: AXUIElement
        var pid: pid_t
        var info: UIElementInfo
        var dialog: String?
        /// Its kind and all its labels (`info` has only the first one).
        var field: FocusedField?
    }

    /// Hit-tests `point` (Quartz global) off the main thread and describes the hit element.
    /// Returns `nil` when nothing outside Glide is hit or the element cannot be read.
    @MainActor
    static func hitElement(at point: CGPoint) async -> HitElement? {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        return await Task.detached(priority: .userInitiated) { () -> HitElement? in
            let systemWide = AXUIElementCreateSystemWide()
            AXUIElementSetMessagingTimeout(systemWide, queryTimeout)
            var hitRef: AXUIElement?
            guard AXUIElementCopyElementAtPosition(systemWide, Float(point.x), Float(point.y), &hitRef) == .success,
                  let hit = hitRef else { return nil }
            var pid: pid_t = 0
            guard AXUIElementGetPid(hit, &pid) == .success, pid != ownPID else { return nil }
            guard let described = readElementDetails(hit) else { return nil }
            let budget = ReadBudget(nanoseconds: keyTargetBudget)
            let dialog: String?
            if let top = attributeElement(hit, kAXTopLevelUIElementAttribute),
               let role = stringAttribute(top, kAXRoleAttribute),
               role == kAXSheetRole || role == "AXDialog" || role == "AXPopover" {
                dialog = containerText(top, budget: budget)
            } else {
                dialog = nil
            }
            let info = UIElementInfo(id: 0, role: described.role ?? "", subrole: described.subrole,
                                     label: described.label ?? "", frame: .zero,
                                     enabled: described.enabled ?? true, dialog: dialog)
            let field = describe(hit, using: .live(timeout: queryTimeout)) ?? FocusedField(element: hit, role: nil, security: .unknown)
            return HitElement(element: hit, pid: pid, info: info, dialog: dialog, field: field)
        }.value
    }

    /// Captures a live `ConsentSnapshot` describing the exact operation, target app/window/element
    /// identity, active dialog warning text, and significant form fields (recipient, amount, subject,
    /// content, etc.). Sensitive values are redacted and only stored as salted SHA-256 digests.
    @MainActor
    static func captureConsentSnapshot(
        operation: ConsentOperation,
        operationDetail: String?,
        rawOperationPayload: String,
        isRisky: Bool,
        salt: Data,
        elementID: Int?,
        axElement: AXUIElement?,
        point: CGPoint?,
        typedText: String?,
        typedTextIsSensitive: Bool,
        expectedApp: (pid: Int32, name: String, bundleID: String?)? = nil,
        isKeyAction: Bool = false,
        keyName: String? = nil,
        allowMissingWindow: Bool = false
    ) async -> ConsentReadResult {
        let context = FocusContext.current()
        let frontApp = expectedApp ?? NSWorkspace.shared.frontmostApplication.map {
            (pid: $0.processIdentifier, name: $0.localizedName ?? L10n.tr("risk.app_fallback"), bundleID: $0.bundleIdentifier)
        }
        let targetBox = axElement.map(ElementBox.init)
        return await Task.detached(priority: .userInitiated) { () -> ConsentReadResult in
            readConsentSnapshot(
                context: context,
                frontApp: frontApp,
                operation: operation,
                operationDetail: operationDetail,
                rawOperationPayload: rawOperationPayload,
                isRisky: isRisky,
                salt: salt,
                elementID: elementID,
                targetElement: targetBox?.element,
                point: point,
                typedText: typedText,
                typedTextIsSensitive: typedTextIsSensitive,
                isKeyAction: isKeyAction,
                keyName: keyName,
                allowMissingWindow: allowMissingWindow
            )
        }.value
    }

    /// Recheck the actual click point, including an icon or title inside its button.
    static func hits(_ target: AXUIElement, at point: CGPoint) -> Bool {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, queryTimeout)
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &hit) == .success else { return false }
        for _ in 0..<8 {
            guard let element = hit else { break }
            if CFEqual(element, target) { return true }
            hit = attributeElement(element, kAXParentAttribute)
        }
        return false
    }

    /// Reads the text of the sheet, dialog or popover containing `element`, if any.
    @MainActor
    static func dialogText(of element: AXUIElement) async -> String? {
        let box = ElementBox(element: element)
        return await Task.detached(priority: .userInitiated) { () -> String? in
            guard let top = attributeElement(box.element, kAXTopLevelUIElementAttribute),
                  let role = stringAttribute(top, kAXRoleAttribute),
                  role == kAXSheetRole || role == "AXDialog" || role == "AXPopover" else { return nil }
            let budget = ReadBudget(nanoseconds: keyTargetBudget)
            return containerText(top, budget: budget)
        }.value
    }

    private struct ElementDetails {
        var role: String?
        var subrole: String?
        var title: String?
        var description: String?
        var placeholder: String?
        var help: String?
        var enabled: Bool?
        var identifier: String?
        var topLevel: AXUIElement?
        var window: AXUIElement?

        var label: String? {
            for candidate in [title, description, placeholder, help] {
                if let text = candidate?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
                    return text
                }
            }
            return nil
        }
    }

    private static func readElementDetails(_ element: AXUIElement) -> ElementDetails? {
        AXUIElementSetMessagingTimeout(element, queryTimeout)
        let attributes = [
            kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute,
            kAXPlaceholderValueAttribute, kAXHelpAttribute, kAXEnabledAttribute,
            axIdentifierAttribute, kAXTopLevelUIElementAttribute, kAXWindowAttribute,
        ] as CFArray
        var values: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(element, attributes, AXCopyMultipleAttributeOptions(), &values) == .success,
              let list = values as? [AnyObject], list.count == 10 else { return nil }
        if isFatalAXError(list[0]) { return nil }
        return ElementDetails(
            role: list[0] as? String,
            subrole: list[1] as? String,
            title: list[2] as? String,
            description: list[3] as? String,
            placeholder: list[4] as? String,
            help: list[5] as? String,
            enabled: boolValue(list[6]),
            identifier: list[7] as? String,
            topLevel: axElement(list[8]),
            window: axElement(list[9])
        )
    }

    private static func readConsentSnapshot(
        context: FocusContext,
        frontApp: (pid: Int32, name: String, bundleID: String?)?,
        operation: ConsentOperation,
        operationDetail: String?,
        rawOperationPayload: String,
        isRisky: Bool,
        salt: Data,
        elementID: Int?,
        targetElement: AXUIElement?,
        point: CGPoint?,
        typedText: String?,
        typedTextIsSensitive: Bool,
        isKeyAction: Bool,
        keyName: String?,
        allowMissingWindow: Bool
    ) -> ConsentReadResult {
        guard let frontApp, frontApp.pid > 0, frontApp.pid != context.ownPID else {
            return .unverifiable(.unverifiable)
        }
        let budget = ReadBudget(nanoseconds: consentBudget)
        var effectiveElement = targetElement
        var effectivePID = frontApp.pid
        var effectiveAppName = frontApp.name
        var effectiveBundleID = frontApp.bundleID

        if effectiveElement == nil, let point {
            let systemWide = AXUIElementCreateSystemWide()
            AXUIElementSetMessagingTimeout(systemWide, queryTimeout)
            var hitRef: AXUIElement?
            if AXUIElementCopyElementAtPosition(systemWide, Float(point.x), Float(point.y), &hitRef) == .success,
               let hit = hitRef {
                var hitPID: pid_t = 0
                if AXUIElementGetPid(hit, &hitPID) == .success, hitPID != context.ownPID {
                    effectiveElement = hit
                    effectivePID = hitPID
                    if hitPID != frontApp.pid, let hitApp = NSRunningApplication(processIdentifier: hitPID) {
                        effectiveAppName = hitApp.localizedName ?? effectiveAppName
                        effectiveBundleID = hitApp.bundleIdentifier
                    }
                }
            }
            guard effectiveElement != nil else { return .unverifiable(.unverifiable) }
        }

        if isKeyAction {
            switch lookUpFocus(context, timeout: queryTimeout) {
            case .element(let focused):
                if let effectiveElement, !CFEqual(focused, effectiveElement) { return .unverifiable(.changed) }
                effectiveElement = focused
            case .nothing, .ownProcess, .timedOut, .failed:
                return .unverifiable(.unverifiable)
            }
        }

        var elementDetails: ElementDetails?
        if let effectiveElement {
            guard let details = readElementDetails(effectiveElement) else {
                return .unverifiable(.unverifiable)
            }
            guard let pid = pid(of: effectiveElement), pid != context.ownPID else { return .unverifiable(.unverifiable) }
            guard pid == frontApp.pid else { return .unverifiable(.changed) }
            effectivePID = pid
            elementDetails = details
        }

        // Determine active container (prefer sheet/dialog/popover, else window of element, else focused window).
        var container: AXUIElement?
        if let details = elementDetails {
            if let top = details.topLevel,
               let topRole = stringAttribute(top, kAXRoleAttribute),
               topRole == kAXSheetRole || topRole == "AXDialog" || topRole == "AXPopover" {
                container = top
            } else {
                container = details.window ?? details.topLevel
            }
        }
        if container == nil, !budget.isSpent {
            if let app = focusedApplication(frontmostPID: effectivePID) {
                container = attributeElement(app, kAXFocusedWindowAttribute)
            }
        }
        if let window = container {
            guard let active = activeContainer(window, budget: budget) else { return .unverifiable(.unverifiable) }
            container = active
        }

        if container == nil, !allowMissingWindow {
            return .unverifiable(.unverifiable)
        }

        let windowTitle = container.flatMap { stringAttribute($0, kAXTitleAttribute) }
        let windowIdentity = container.map { win in
            let id = stringAttribute(win, axIdentifierAttribute) ?? ""
            return "\(effectivePID):\(CFHash(win)):\(id)"
        }
        let elementIdentityKey = effectiveElement.map { el in
            let id = elementDetails?.identifier ?? ""
            return "\(effectivePID):\(CFHash(el)):\(id)"
        }

        let targetIdentity = ConsentTargetIdentity(
            appName: effectiveAppName,
            bundleID: effectiveBundleID,
            pid: effectivePID,
            windowTitle: windowTitle,
            windowIdentity: windowIdentity,
            elementRole: elementDetails?.role,
            elementID: elementID,
            elementLabel: elementDetails?.label,
            elementIdentifier: elementDetails?.identifier,
            elementIdentityKey: elementIdentityKey
        )

        var fields: [ConsentField] = []
        var staticTexts: [String] = []
        var isComplete = true

        if let container {
            let walk = walkConsentContainer(container, salt: salt, budget: budget)
            fields.append(contentsOf: walk.fields)
            staticTexts.append(contentsOf: walk.staticTexts)
            if !walk.isComplete { isComplete = false }
        }

        if operation == .delete, isKeyAction, keyName == "delete", effectiveBundleID?.lowercased() == "com.apple.finder" {
            // Empty Trash acts on the entire bin, so current Finder selection cannot authorize it.
            guard !rawOperationPayload.contains("shift"), let focused = effectiveElement,
                  let files = selectedFiles(in: focused, budget: budget) else {
                return .unverifiable(.unverifiable)
            }
            for file in files {
                fields.append(ConsentField.make(kind: .file, label: "", rawValue: file.path,
                                                isSensitive: false, isReadable: true, salt: salt))
            }
        }

        // For Return / KeypadEnter, also bind the active default button identity so swapping it invalidates consent.
        if isKeyAction, let keyName, LiveKeyCheck.defaultButtonCounts(key: keyName, focused: elementDetails.map {
            UIElementInfo(id: 0, role: $0.role ?? "", subrole: $0.subrole, label: $0.label ?? "", frame: .zero, focused: true)
        }), let container, !budget.isSpent {
            switch defaultButton(in: container) {
            case .unreadable: return .unverifiable(.unverifiable)
            case .absent: break
            case .found(let defaultBtn, let info):
                fields.append(ConsentField.make(
                    kind: .other,
                    label: "default-button",
                    rawValue: "\(info.role)|\(info.label)|\(info.enabled)|\(CFHash(defaultBtn))",
                    isSensitive: false,
                    isReadable: true,
                    salt: salt
                ))
            }
        }

        let staticFields = ConsentGuard.extractStaticFields(from: staticTexts, salt: salt)
        fields.append(contentsOf: staticFields)

        if let typedText {
            fields.append(ConsentField.make(
                kind: .content,
                label: "",
                rawValue: typedText,
                isSensitive: typedTextIsSensitive,
                isReadable: true,
                salt: salt
            ))
        }

        let dialogRaw = ([windowTitle ?? ""] + staticTexts).map { "\($0.utf8.count):\($0)" }.joined()
        let dialogWarning = ElementLayers.dialogText(title: windowTitle, texts: staticTexts).flatMap { RiskGate.warning(in: $0) }
        if budget.isSpent { isComplete = false }

        let snapshot = ConsentSnapshot(
            operation: operation,
            operationDetail: operationDetail,
            rawOperationPayload: rawOperationPayload,
            target: targetIdentity,
            fields: fields,
            dialogWarning: dialogWarning,
            rawDialogWarning: dialogRaw,
            salt: salt,
            isComplete: isComplete,
            isRisky: isRisky
        )
        return .verified(snapshot)
    }

    /// The focused list may keep its AX identity when its selected rows change.
    private static func selectedFiles(in focused: AXUIElement, budget: ReadBudget) -> [URL]? {
        for key in [kAXSelectedRowsAttribute, kAXSelectedChildrenAttribute] {
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(focused, key as CFString, &value) == .success,
                  let rows = value as? [AXUIElement], !rows.isEmpty else { continue }
            guard rows.count <= maxConsentVisits else { return nil }
            var urls: [URL] = []
            for row in rows {
                guard !budget.isSpent else { return nil }
                AXUIElementSetMessagingTimeout(row, queryTimeout)
                var ref: CFTypeRef?
                guard AXUIElementCopyAttributeValue(row, kAXURLAttribute as CFString, &ref) == .success,
                      let url = (ref as? URL) ?? (ref as? String).flatMap({ URL(string: $0) }),
                      url.isFileURL, !url.path.isEmpty else { return nil }
                urls.append(url)
            }
            return urls
        }
        return nil
    }

    private struct ContainerWalk {
        var fields: [ConsentField]
        var staticTexts: [String]
        var isComplete: Bool
    }

    private static func walkConsentContainer(_ container: AXUIElement, salt: Data, budget: ReadBudget) -> ContainerWalk {
        let attributes = [
            kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute,
            kAXPlaceholderValueAttribute, kAXHelpAttribute, kAXChildrenAttribute,
        ] as CFArray
        var fields: [ConsentField] = []
        var staticTexts: [String] = []
        var queue = [container]
        var head = 0
        var complete = true

        while head < queue.count {
            if head >= maxConsentVisits || budget.isSpent {
                complete = false
                break
            }
            let element = queue[head]
            head += 1
            AXUIElementSetMessagingTimeout(element, queryTimeout)
            var values: CFArray?
            let status = AXUIElementCopyMultipleAttributeValues(element, attributes, AXCopyMultipleAttributeOptions(), &values)
            if status == .cannotComplete || status == .failure || status == .apiDisabled {
                complete = false
                continue
            }
            guard status == .success, let list = values as? [AnyObject], list.count == 7,
                  list[0] is String, !list.contains(where: isFatalAXError) else {
                complete = false
                break
            }
            let role = list[0] as? String ?? ""
            let subrole = list[1] as? String
            let label = [list[2] as? String, list[3] as? String, list[4] as? String, list[5] as? String]
                .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first { !$0.isEmpty } ?? ""

            if formControlRoles.contains(role) || subrole == "AXSearchField" || subrole == "AXSecureTextField" {
                let classification = ConsentGuard.classifyField(label: label, role: role, subrole: subrole)
                if classification.isSensitive || role == "AXSecureTextField" || subrole == "AXSecureTextField" {
                    // Neither length nor presence can verify the exact contents of a protected field.
                    fields.append(ConsentField.make(kind: classification.kind, label: label, rawValue: nil,
                                                    isSensitive: true, isReadable: false, salt: salt))
                } else {
                    var valueRef: CFTypeRef?
                    AXUIElementSetMessagingTimeout(element, queryTimeout)
                    let valStatus = AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &valueRef)
                    if valStatus == .success {
                        let rawValue: String
                        if let str = valueRef as? String {
                            rawValue = str
                        } else if let num = valueRef as? NSNumber {
                            rawValue = num.stringValue
                        } else {
                            rawValue = valueRef.map { String(describing: $0) } ?? ""
                        }
                        if !rawValue.isEmpty || classification.kind != .other {
                            fields.append(ConsentField.make(kind: classification.kind, label: label,
                                                            rawValue: rawValue, isSensitive: false,
                                                            isReadable: true, salt: salt))
                        }
                    } else {
                        fields.append(ConsentField.make(kind: classification.kind, label: label,
                                                        rawValue: nil, isSensitive: false,
                                                        isReadable: false, salt: salt))
                    }
                }
            } else if role == kAXStaticTextRole || role == "AXHeading" {
                guard staticTexts.count < maxTexts else { complete = false; break }
                var textValue: String?
                if !label.isEmpty {
                    textValue = label
                }
                var valRef: CFTypeRef?
                AXUIElementSetMessagingTimeout(element, queryTimeout)
                if AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &valRef) == .success,
                   let str = valRef as? String, !str.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    textValue = str
                }
                if let textValue { staticTexts.append(textValue) }
            }

            if let children = list[6] as? [AnyObject] {
                let room = maxConsentVisits - queue.count
                guard children.count <= room else { complete = false; break }
                let nodes = children.compactMap(axElement)
                guard nodes.count == children.count else { complete = false; break }
                queue.append(contentsOf: nodes)
            }
        }
        return ContainerWalk(fields: fields, staticTexts: staticTexts, isComplete: complete)
    }

    /// Any error in a batched read except "it has no such attribute or value".
    private static func isUnsettledAXError(_ object: AnyObject) -> Bool {
        axError(object).map { !isSettled($0) } ?? false
    }

    /// The error that stands in a list of values for an attribute that couldn't be read.
    private static func axError(_ object: AnyObject) -> AXError? {
        guard CFGetTypeID(object) == AXValueGetTypeID() else { return nil }
        var error = AXError.success
        return AXValueGetValue((object as! AXValue), .axError, &error) ? error : nil
    }

    private static func isFatalAXError(_ object: AnyObject) -> Bool {
        guard CFGetTypeID(object) == AXValueGetTypeID() else { return false }
        var error = AXError.success
        guard AXValueGetValue((object as! AXValue), .axError, &error) else { return false }
        return fatalAXErrors.contains(error)
    }
}
