import ApplicationServices
import XCTest
@testable import Glide

@MainActor
final class GlideVoiceCommandT3ActionTests: XCTestCase {

    override func setUp() async throws {
        usePolishInterface()
    }

    // MARK: - Classifier Tests

    func testClassifierConfirmsEmptyPromptField() {
        let meta = T3FocusedFieldMetadata(
            role: "AXTextArea",
            description: "Message composer",
            placeholder: "Ask anything",
            domIdentifier: "prompt-editor",
            domClasses: ["composer-input", "is-empty"],
            isEnabled: true,
            isValueSettable: true,
            isSecure: false,
            characterCount: 0,
            hasNonEmptyValue: nil
        )
        // Also confirms "is-empty" does not false-trigger "pty" terminal detection.
        XCTAssertEqual(T3PromptFieldClassifier.assess(meta), .confirmedEmptyPrompt)
    }

    func testClassifierConfirmsEmptyPromptUsingBooleanValueSignal() {
        let meta = T3FocusedFieldMetadata(
            role: "AXTextArea",
            placeholder: "Wpisz prompt",
            isEnabled: true,
            isValueSettable: true,
            isSecure: false,
            characterCount: nil,
            hasNonEmptyValue: false
        )
        XCTAssertEqual(T3PromptFieldClassifier.assess(meta), .confirmedEmptyPrompt)
    }

    func testClassifierDetectsNonEmptyPromptWithoutReadingText() {
        let byCount = T3FocusedFieldMetadata(
            role: "AXTextArea",
            placeholder: "Ask for follow-up",
            isEnabled: true,
            isValueSettable: true,
            characterCount: 14
        )
        XCTAssertEqual(T3PromptFieldClassifier.assess(byCount), .nonEmptyField)

        let byBool = T3FocusedFieldMetadata(
            role: "AXTextField",
            description: "Prompt input",
            isEnabled: true,
            isValueSettable: true,
            characterCount: nil,
            hasNonEmptyValue: true
        )
        XCTAssertEqual(T3PromptFieldClassifier.assess(byBool), .nonEmptyField)
    }

    func testClassifierRejectsTerminalFields() {
        let xterm = T3FocusedFieldMetadata(
            role: "AXTextArea",
            description: "Terminal input",
            domClasses: ["xterm-helper-textarea"],
            isEnabled: true,
            isValueSettable: true,
            characterCount: 0
        )
        XCTAssertEqual(T3PromptFieldClassifier.assess(xterm), .unsafeOrOtherField(reason: "terminal"))

        let shellPrompt = T3FocusedFieldMetadata(
            role: "AXTextArea",
            title: "Shell prompt",
            isEnabled: true,
            isValueSettable: true,
            characterCount: 0
        )
        XCTAssertEqual(T3PromptFieldClassifier.assess(shellPrompt), .unsafeOrOtherField(reason: "terminal"))
    }

    func testClassifierRejectsSecureAndOtherFields() {
        let secureSubrole = T3FocusedFieldMetadata(
            role: "AXTextField",
            subrole: kAXSecureTextFieldSubrole as String,
            placeholder: "Prompt token",
            isEnabled: true,
            isValueSettable: true,
            characterCount: 0
        )
        XCTAssertEqual(T3PromptFieldClassifier.assess(secureSubrole), .unsafeOrOtherField(reason: "pole poufne"))

        let apiKey = T3FocusedFieldMetadata(
            role: "AXTextField",
            placeholder: "API key",
            isEnabled: true,
            isValueSettable: true,
            isSecure: false,
            characterCount: 0
        )
        XCTAssertEqual(T3PromptFieldClassifier.assess(apiKey), .unsafeOrOtherField(reason: "pole poufne"))

        let search = T3FocusedFieldMetadata(
            role: "AXTextField",
            subrole: kAXSearchFieldSubrole as String,
            placeholder: "Search messages",
            isEnabled: true,
            isValueSettable: true,
            characterCount: 0
        )
        XCTAssertEqual(T3PromptFieldClassifier.assess(search), .unsafeOrOtherField(reason: "inne pole"))

        let branch = T3FocusedFieldMetadata(
            role: "AXTextField",
            title: "Branch name",
            isEnabled: true,
            isValueSettable: true,
            characterCount: 0
        )
        XCTAssertEqual(T3PromptFieldClassifier.assess(branch), .unsafeOrOtherField(reason: "inne pole"))
    }

    func testClassifierReturnsUncertainWhenFieldIsNotPositivelyConfirmed() {
        XCTAssertEqual(T3PromptFieldClassifier.assess(nil), .uncertain)

        let webArea = T3FocusedFieldMetadata(
            role: "AXWebArea",
            description: "Prompt",
            isEnabled: true,
            isValueSettable: true,
            characterCount: 0
        )
        XCTAssertEqual(T3PromptFieldClassifier.assess(webArea), .uncertain)

        let missingPromptCue = T3FocusedFieldMetadata(
            role: "AXTextArea",
            description: "Task description",
            isEnabled: true,
            isValueSettable: true,
            characterCount: 0
        )
        XCTAssertEqual(T3PromptFieldClassifier.assess(missingPromptCue), .uncertain)

        let unknownEmptiness = T3FocusedFieldMetadata(
            role: "AXTextArea",
            placeholder: "Ask anything",
            isEnabled: true,
            isValueSettable: true,
            characterCount: nil,
            hasNonEmptyValue: nil
        )
        XCTAssertEqual(T3PromptFieldClassifier.assess(unknownEmptiness), .uncertain)
    }

    // MARK: - T3VoiceAction Orchestration Tests

    func testOpenWithoutDraftActivatesOnlyWithoutInspectingOrTouchingClipboard() async throws {
        let env = MockT3VoiceEnvironment()
        let message = try await T3VoiceAction.open(draft: nil, environment: env)

        XCTAssertEqual(message, "Otwarto T3 Code (Beta).")
        XCTAssertEqual(env.openCalls, 1)
        XCTAssertEqual(env.inspectCalls, 0)
        XCTAssertTrue(env.pastedDrafts.isEmpty)
        XCTAssertTrue(env.copiedToClipboard.isEmpty)
    }

    func testOpenWithWhitespaceDraftBehavesLikeOpenOnly() async throws {
        let env = MockT3VoiceEnvironment()
        let message = try await T3VoiceAction.open(draft: "   \n ", environment: env)

        XCTAssertEqual(message, "Otwarto T3 Code (Beta).")
        XCTAssertEqual(env.inspectCalls, 0)
        XCTAssertTrue(env.pastedDrafts.isEmpty)
        XCTAssertTrue(env.copiedToClipboard.isEmpty)
    }

    func testOpenThrowsWhenAppNotFound() async {
        let env = MockT3VoiceEnvironment()
        env.openError = T3VoiceActionError.appNotFound(
            bundleID: T3VoiceAction.bundleID,
            fallbackPath: T3VoiceAction.fallbackAppPath
        )

        do {
            _ = try await T3VoiceAction.open(draft: "Sprawdź logi", environment: env)
            XCTFail("Expected appNotFound error")
        } catch let error as T3VoiceActionError {
            XCTAssertEqual(
                error,
                .appNotFound(bundleID: T3VoiceAction.bundleID, fallbackPath: T3VoiceAction.fallbackAppPath)
            )
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testDraftPastesSafelyWhenEmptyPromptFieldIsConfirmed() async throws {
        let env = MockT3VoiceEnvironment()
        env.focusedField = T3FocusedFieldMetadata(
            role: "AXTextArea",
            placeholder: "Message composer",
            isEnabled: true,
            isValueSettable: true,
            characterCount: 0
        )
        env.pasteResult = true

        let message = try await T3VoiceAction.open(draft: "Sprawdź testy jednostkowe", environment: env)

        XCTAssertEqual(env.pastedDrafts, ["Sprawdź testy jednostkowe"])
        XCTAssertTrue(env.copiedToClipboard.isEmpty)
        XCTAssertTrue(message.contains("bez wysyłania"))
    }

    func testDraftFallsBackToClipboardWhenPasteVerificationFails() async throws {
        let env = MockT3VoiceEnvironment()
        env.focusedField = T3FocusedFieldMetadata(
            role: "AXTextArea",
            placeholder: "Ask anything",
            isEnabled: true,
            isValueSettable: true,
            characterCount: 0
        )
        env.pasteResult = false

        let message = try await T3VoiceAction.open(draft: "Przejrzyj diff", environment: env)

        XCTAssertEqual(env.pastedDrafts, ["Przejrzyj diff"])
        XCTAssertEqual(env.copiedToClipboard, ["Przejrzyj diff"])
        XCTAssertTrue(message.contains("⌘V"))
    }

    func testDraftNeverOverwritesNonEmptyPromptField() async throws {
        let env = MockT3VoiceEnvironment()
        env.focusedField = T3FocusedFieldMetadata(
            role: "AXTextArea",
            placeholder: "Ask anything",
            isEnabled: true,
            isValueSettable: true,
            characterCount: 25
        )

        let message = try await T3VoiceAction.open(draft: "Nowy szkic", environment: env)

        XCTAssertTrue(env.pastedDrafts.isEmpty)
        XCTAssertEqual(env.copiedToClipboard, ["Nowy szkic"])
        XCTAssertTrue(message.contains("⌘V"))
        XCTAssertTrue(message.contains("nie nadpisywałem"))
    }

    func testDraftNeverPastesIntoTerminalAndOffersClipboard() async throws {
        let env = MockT3VoiceEnvironment()
        env.focusedField = T3FocusedFieldMetadata(
            role: "AXTextArea",
            description: "Terminal input",
            domClasses: ["xterm-helper-textarea"],
            isEnabled: true,
            isValueSettable: true,
            characterCount: 0
        )

        let message = try await T3VoiceAction.open(draft: "rm -rf test", environment: env)

        XCTAssertTrue(env.pastedDrafts.isEmpty)
        XCTAssertEqual(env.copiedToClipboard, ["rm -rf test"])
        XCTAssertTrue(message.contains("terminal"))
        XCTAssertTrue(message.contains("⌘V"))
    }

    func testDraftFallsBackToClipboardWhenFieldIsUncertainOrNotFrontmost() async throws {
        let env = MockT3VoiceEnvironment()
        env.isFrontmost = false
        env.waitFrontmostResult = false

        let notFrontmostMsg = try await T3VoiceAction.open(draft: "Szkic 1", environment: env)
        XCTAssertEqual(env.inspectCalls, 0)
        XCTAssertTrue(env.pastedDrafts.isEmpty)
        XCTAssertEqual(env.copiedToClipboard, ["Szkic 1"])
        XCTAssertTrue(notFrontmostMsg.contains("⌘V"))

        env.isFrontmost = true
        env.focusedField = T3FocusedFieldMetadata(role: "AXGroup", isEnabled: true)
        let uncertainMsg = try await T3VoiceAction.open(draft: "Szkic 2", environment: env)
        XCTAssertEqual(env.inspectCalls, 1)
        XCTAssertTrue(env.pastedDrafts.isEmpty)
        XCTAssertEqual(env.copiedToClipboard, ["Szkic 1", "Szkic 2"])
        XCTAssertTrue(uncertainMsg.contains("⌘V"))
    }
}

@MainActor
private final class MockT3VoiceEnvironment: T3VoiceEnvironment {
    var openError: Error?
    var pid: pid_t = 4242
    var isFrontmost = true
    var waitFrontmostResult = true
    var focusedField: T3FocusedFieldMetadata?
    var pasteResult = false
    var copyResult = true

    private(set) var openCalls = 0
    private(set) var inspectCalls = 0
    private(set) var pastedDrafts: [String] = []
    private(set) var copiedToClipboard: [String] = []

    func openOrActivateT3() async throws -> (pid: pid_t, isFrontmost: Bool) {
        openCalls += 1
        if let openError { throw openError }
        return (pid, isFrontmost)
    }

    func waitUntilFrontmost(pid: pid_t, timeout: TimeInterval) async -> Bool {
        waitFrontmostResult
    }

    func inspectFocusedField(pid: pid_t) async -> T3FocusedFieldMetadata? {
        inspectCalls += 1
        return focusedField
    }

    func pasteIntoConfirmedEmptyPrompt(_ draft: String, pid: pid_t) async -> Bool {
        pastedDrafts.append(draft)
        return pasteResult
    }

    func copyToClipboard(_ text: String) -> Bool {
        copiedToClipboard.append(text)
        return copyResult
    }
}
