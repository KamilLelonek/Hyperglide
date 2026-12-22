import AppKit
import ApplicationServices
import GlideCore

/// Parameters for capturing or re-verifying a live `ConsentSnapshot`.
struct ConsentCaptureRequest: @unchecked Sendable {
    var operation: ConsentOperation
    var operationDetail: String?
    var rawOperationPayload: String
    var isRisky: Bool
    var salt: Data
    var elementID: Int?
    var point: CGPoint?
    var typedText: String?
    var typedTextIsSensitive: Bool
    var expectedApp: (pid: Int32, name: String, bundleID: String?)?
    var isKeyAction: Bool
    var keyName: String?
    var allowMissingWindow: Bool
    /// Live handle kept only for the duration of a single action (never stored across actions).
    var axElement: AXUIElement?

    init(operation: ConsentOperation, operationDetail: String? = nil, rawOperationPayload: String = "",
         isRisky: Bool, salt: Data, elementID: Int? = nil, axElement: AXUIElement? = nil,
         point: CGPoint? = nil, typedText: String? = nil, typedTextIsSensitive: Bool = false,
         expectedApp: (pid: Int32, name: String, bundleID: String?)? = nil,
         isKeyAction: Bool = false, keyName: String? = nil, allowMissingWindow: Bool = false) {
        self.operation = operation
        self.operationDetail = operationDetail
        self.rawOperationPayload = rawOperationPayload
        self.isRisky = isRisky
        self.salt = salt
        self.elementID = elementID
        self.axElement = axElement
        self.point = point
        self.typedText = typedText
        self.typedTextIsSensitive = typedTextIsSensitive
        self.expectedApp = expectedApp
        self.isKeyAction = isKeyAction
        self.keyName = keyName
        self.allowMissingWindow = allowMissingWindow
    }
}

/// Abstracts live OS interactions used during consent capture, verification, and action execution.
/// Default implementations call `ActuationAX`, `NSWorkspace`, `InputController`, and `AppLauncher`;
/// tests replace it with synthetic fakes to verify before/after changes with zero real side effects.
@MainActor
struct ActuationConsentEnvironment {
    var frontmostApp: @MainActor () -> (pid: Int32, name: String, bundleID: String?)?
    var ownPID: @MainActor () -> Int32
    var uptime: () -> TimeInterval
    var captureSnapshot: @MainActor (_ request: ConsentCaptureRequest) async -> ConsentReadResult
    var hitElement: @MainActor (_ point: CGPoint) async -> ActuationAX.HitElement?
    var focusedField: @MainActor () async -> ActuationAX.FocusedField
    var keyTarget: @MainActor (_ key: String) async -> LiveKeyCheck.Target?
    var elementIdentity: @MainActor (_ element: AXUIElement) -> ActuationAX.Identity?
    var dialogText: @MainActor (_ element: AXUIElement) async -> String?
    var coverage: @MainActor (_ point: CGPoint, _ element: AXUIElement, _ pid: pid_t) -> ActuationAX.Coverage
    var waitForSettle: @MainActor (_ duration: Duration) async -> Void
    var describeField: @MainActor (_ element: AXUIElement) async -> ActuationAX.FocusedField = { await ActuationAX.describeField($0) }
    var currentFrame: @MainActor (_ element: AXUIElement) -> ActuationAX.FrameReading = { ActuationAX.currentFrame(of: $0) }
    var textState: @MainActor (_ element: AXUIElement) async -> ActuationAX.TextState? = { await ActuationAX.textState(of: $0) }
    /// Moves the keyboard focus without a click; false when the app refuses.
    var focusElement: @MainActor (_ element: AXUIElement) async -> Bool = { await ActuationAX.setFocused($0) }
    var focusRelation: @MainActor (_ focused: AXUIElement?, _ target: AXUIElement) async -> SetFocusCheck.FocusRelation = {
        await ActuationAX.relation(of: $0, to: $1)
    }
    var hits: @MainActor (_ element: AXUIElement, _ point: CGPoint) -> Bool = { ActuationAX.hits($0, at: $1) }

    static let live = ActuationConsentEnvironment(
        frontmostApp: {
            NSWorkspace.shared.frontmostApplication.map {
                (pid: $0.processIdentifier, name: $0.localizedName ?? L10n.tr("risk.app_fallback"), bundleID: $0.bundleIdentifier)
            }
        },
        ownPID: { ProcessInfo.processInfo.processIdentifier },
        uptime: { ProcessInfo.processInfo.systemUptime },
        captureSnapshot: { request in
            await ActuationAX.captureConsentSnapshot(
                operation: request.operation,
                operationDetail: request.operationDetail,
                rawOperationPayload: request.rawOperationPayload,
                isRisky: request.isRisky,
                salt: request.salt,
                elementID: request.elementID,
                axElement: request.axElement,
                point: request.point,
                typedText: request.typedText,
                typedTextIsSensitive: request.typedTextIsSensitive,
                expectedApp: request.expectedApp,
                isKeyAction: request.isKeyAction,
                keyName: request.keyName,
                allowMissingWindow: request.allowMissingWindow
            )
        },
        hitElement: { point in await ActuationAX.hitElement(at: point) },
        focusedField: { await ActuationAX.focusedField() },
        keyTarget: { key in await ActuationAX.keyTarget(for: key) },
        elementIdentity: { element in ActuationAX.identity(of: element) },
        dialogText: { element in await ActuationAX.dialogText(of: element) },
        coverage: { point, element, pid in ActuationAX.coverage(at: point, of: element, pid: pid) },
        waitForSettle: { duration in try? await Task.sleep(for: duration) }
    )
}

/// Optional input/launcher seams used only in synthetic tests so no real CGEvent or NSWorkspace call fires.
@MainActor
struct ActuationInputHooks {
    var mouseLocation: (@MainActor () -> CGPoint)?
    var moveMouse: (@MainActor (CGPoint, TimeInterval) async -> Void)?
    var click: (@MainActor (CGPoint, MouseButton, Int, [KeyModifier]) async -> Void)?
    var drag: (@MainActor (CGPoint, CGPoint, TimeInterval) async -> Void)?
    var scroll: (@MainActor (CGPoint?, Int, Int) async -> Void)?
    var type: (@MainActor (String) async -> Void)?
    var press: (@MainActor ([KeyCombo]) async -> Void)?
    var willPaste: (@MainActor (String) -> Bool)?
    var unknownKeys: (@MainActor ([KeyCombo]) -> [String])?
    var openTarget: (@MainActor (String, (String) async throws -> Void) async throws -> AppLauncher.OpenResult)?
    var openWebPageInCurrentTab: (@MainActor (URL, AppLauncher.FrontBrowser) async throws -> Bool)?
    var openWebPage: (@MainActor (URL, AppLauncher.FrontBrowser) async throws -> AppLauncher.OpenResult)?
    var frontmostBrowser: (@MainActor () -> AppLauncher.FrontBrowser?)?
}
