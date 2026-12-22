import CryptoKit
import Foundation

/// What kind of operation a user consent covers.
public enum ConsentOperation: String, Sendable, Equatable, CaseIterable {
    case click
    case drag
    case scroll
    case type
    case set
    case key
    case open
    case send
    case publish
    case pay
    case delete
    case submit
    case password
    case shortcut

    public var localizedTitle: String {
        switch self {
        case .click: return L10n.tr("risk.consent.op.click")
        case .drag: return L10n.tr("risk.consent.op.drag")
        case .scroll: return L10n.tr("risk.consent.op.scroll")
        case .type: return L10n.tr("risk.consent.op.type")
        case .set: return L10n.tr("risk.consent.op.set")
        case .key: return L10n.tr("risk.consent.op.key")
        case .open: return L10n.tr("risk.consent.op.open")
        case .send: return L10n.tr("risk.consent.op.send")
        case .publish: return L10n.tr("risk.consent.op.publish")
        case .pay: return L10n.tr("risk.consent.op.pay")
        case .delete: return L10n.tr("risk.consent.op.delete")
        case .submit: return L10n.tr("risk.consent.op.submit")
        case .password: return L10n.tr("risk.consent.op.password")
        case .shortcut: return L10n.tr("risk.consent.op.shortcut")
        }
    }
}

/// Semantic category of a significant field captured for exact-effect consent.
public enum ConsentFieldKind: String, Sendable, Equatable, Hashable, CaseIterable {
    case recipient
    case amount
    case subject
    case content
    case file
    case other

    var sortOrder: Int {
        switch self {
        case .recipient: return 0
        case .amount: return 1
        case .subject: return 2
        case .content: return 3
        case .file: return 4
        case .other: return 5
        }
    }

    public var localizedLabel: String {
        switch self {
        case .recipient: return L10n.tr("risk.consent.field.recipient")
        case .amount: return L10n.tr("risk.consent.field.amount")
        case .subject: return L10n.tr("risk.consent.field.subject")
        case .content: return L10n.tr("risk.consent.field.content")
        case .file: return L10n.tr("risk.consent.field.file")
        case .other: return L10n.tr("risk.consent.field.other")
        }
    }
}

/// One significant field (or summary line) bound to a one-shot consent.
///
/// Raw values are never stored for sensitive fields (only a salted SHA-256 digest is retained),
/// and `description`/`debugDescription` always redact values so logs and crash dumps cannot leak them.
public struct ConsentField: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible {
    public var kind: ConsentFieldKind
    /// Human-readable field label (cleaned for display, max 60 characters).
    public var label: String
    /// Whether the field holds sensitive input (password, PIN, CVV, OTP, card number, token, etc.).
    public var isSensitive: Bool
    /// Whether the value was reliably read. `false` fails verification closed.
    public var isReadable: Bool
    /// Salted SHA-256 digest of the exact raw value (empty only when unreadable).
    public var valueDigest: Data
    /// Safe text to display to the user in the confirmation card; always `nil` when sensitive or unreadable.
    public var displayValue: String?

    public init(kind: ConsentFieldKind, label: String, isSensitive: Bool, isReadable: Bool,
                valueDigest: Data, displayValue: String?) {
        self.kind = kind
        self.label = ObservationFormatter.clean(label, max: 60)
        self.isSensitive = isSensitive
        self.isReadable = isReadable
        self.valueDigest = valueDigest
        self.displayValue = (isSensitive || !isReadable) ? nil : displayValue
    }

    public static func make(kind: ConsentFieldKind, label: String, rawValue: String?,
                            isSensitive: Bool, isReadable: Bool, salt: Data) -> ConsentField {
        guard isReadable, let rawValue else {
            return ConsentField(kind: kind, label: label, isSensitive: isSensitive, isReadable: false,
                                valueDigest: Data(), displayValue: nil)
        }
        let digest = ConsentGuard.digest(rawValue, salt: salt)
        let shown: String? = isSensitive ? nil : rawValue
        return ConsentField(kind: kind, label: label, isSensitive: isSensitive, isReadable: true,
                            valueDigest: digest, displayValue: shown)
    }

    public func matches(_ other: ConsentField) -> Bool {
        guard isReadable, other.isReadable else { return false }
        return kind == other.kind
            && label == other.label
            && isSensitive == other.isSensitive
            && valueDigest == other.valueDigest
    }

    public var description: String {
        "ConsentField(kind: \(kind.rawValue), sensitive: \(isSensitive), readable: \(isReadable))"
    }

    public var debugDescription: String { description }
}

/// Live identity of the target application, window/sheet, and UI element.
public struct ConsentTargetIdentity: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible {
    public var appName: String
    public var bundleID: String?
    public var pid: Int32
    public var windowTitle: String?
    /// Opaque identity token distinguishing windows/sheets that share a title.
    public var windowIdentity: String?
    public var elementRole: String?
    public var elementID: Int?
    /// Live element label (cleaned, invisible characters removed).
    public var elementLabel: String?
    /// Optional `AXIdentifier` distinguishing identical buttons in different rows or cards.
    public var elementIdentifier: String?
    /// Opaque identity token distinguishing two identical elements on screen.
    public var elementIdentityKey: String?

    public init(appName: String, bundleID: String? = nil, pid: Int32, windowTitle: String? = nil,
                windowIdentity: String? = nil, elementRole: String? = nil, elementID: Int? = nil,
                elementLabel: String? = nil, elementIdentifier: String? = nil,
                elementIdentityKey: String? = nil) {
        self.appName = ObservationFormatter.clean(appName, max: 60)
        self.bundleID = bundleID?.lowercased()
        self.pid = pid
        self.windowTitle = windowTitle.map { ObservationFormatter.clean($0, max: 80) }
        self.windowIdentity = windowIdentity
        self.elementRole = elementRole
        self.elementID = elementID
        self.elementLabel = elementLabel.map { ObservationFormatter.clean($0, max: 60) }
        self.elementIdentifier = elementIdentifier
        self.elementIdentityKey = elementIdentityKey
    }

    public func matches(_ other: ConsentTargetIdentity) -> Bool {
        guard pid == other.pid,
              appName == other.appName,
              bundleID == other.bundleID,
              windowTitle == other.windowTitle,
              windowIdentity == other.windowIdentity,
              elementRole == other.elementRole,
              elementID == other.elementID,
              elementLabel == other.elementLabel,
              elementIdentifier == other.elementIdentifier,
              elementIdentityKey == other.elementIdentityKey else {
            return false
        }
        return true
    }

    public var description: String {
        "ConsentTargetIdentity(bundle: \(bundleID ?? "?"), pid: \(pid), role: \(elementRole ?? "?"), hasWindowID: \(windowIdentity != nil), hasElementID: \(elementIdentityKey != nil))"
    }

    public var debugDescription: String { description }
}

/// Complete live snapshot bound to a single user approval.
///
/// Any change in operation, app/window/element identity, warning dialog text, or any significant field
/// (recipient, amount, subject, content, etc.) invalidates approval — even if the button label is identical.
public struct ConsentSnapshot: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible {
    public var operation: ConsentOperation
    /// Safe display detail for the user (never contains sensitive content; nil when redacted).
    public var operationDetail: String?
    /// Salted SHA-256 digest of the exact operation payload (URL, path, shortcut, typed/set text, etc.).
    public var operationDigest: Data
    public var target: ConsentTargetIdentity
    /// Significant fields sorted deterministically.
    public var fields: [ConsentField]
    /// Cleaned warning text of the active dialog/sheet, if any.
    public var dialogWarning: String?
    /// Salted SHA-256 digest of the full dialog warning text.
    public var dialogDigest: Data?
    /// Per-approval random salt reused only when re-reading the same action for verification.
    public var salt: Data
    /// False if a bounded read timed out or truncated before capturing all fields.
    public var isComplete: Bool
    /// True when triggered by a risky action (send, publish, pay, delete, shell, password, guarded shortcut).
    public var isRisky: Bool

    public init(operation: ConsentOperation, operationDetail: String? = nil, rawOperationPayload: String = "",
                target: ConsentTargetIdentity, fields: [ConsentField] = [], dialogWarning: String? = nil,
                rawDialogWarning: String? = nil, salt: Data, isComplete: Bool = true, isRisky: Bool = true) {
        self.operation = operation
        self.operationDetail = operationDetail.map { ObservationFormatter.clean($0, max: 120) }
        self.operationDigest = ConsentGuard.digest("\(operation.rawValue)|\(rawOperationPayload)", salt: salt)
        self.target = target
        // Preserve the order of identically labelled fields so swapping their values invalidates consent.
        self.fields = fields.sorted { $0.kind.sortOrder < $1.kind.sortOrder }
        let cleanedWarning = dialogWarning.map { ObservationFormatter.clean($0, max: 120) }
        self.dialogWarning = cleanedWarning
        if let rawWarning = rawDialogWarning ?? dialogWarning, !rawWarning.isEmpty {
            self.dialogDigest = ConsentGuard.digest(rawWarning, salt: salt)
        } else {
            self.dialogDigest = nil
        }
        self.salt = salt
        self.isComplete = isComplete
        self.isRisky = isRisky
    }

    /// True when verification cannot rely on this snapshot (incomplete read or any unreadable field).
    public var isUnverifiable: Bool {
        guard isComplete, !fields.contains(where: { !$0.isReadable }) else { return true }
        func has(_ kind: ConsentFieldKind) -> Bool {
            fields.contains { $0.kind == kind && $0.displayValue?.isEmpty == false }
        }
        switch operation {
        case .pay: return !has(.amount) || !has(.recipient)
        case .send: return !has(.recipient) || !has(.content)
        case .publish: return !has(.content)
        default: return false
        }
    }

    public func matches(_ other: ConsentSnapshot) -> Bool {
        guard !isUnverifiable, !other.isUnverifiable else { return false }
        guard operation == other.operation,
              operationDigest == other.operationDigest,
              target.matches(other.target),
              dialogDigest == other.dialogDigest,
              fields.count == other.fields.count else {
            return false
        }
        return zip(fields, other.fields).allSatisfy { $0.matches($1) }
    }

    public var description: String {
        "ConsentSnapshot(op: \(operation.rawValue), risky: \(isRisky), complete: \(isComplete), fields: \(fields.count))"
    }

    public var debugDescription: String { description }
}

/// Non-sensitive reason why a consent-protected action stopped without retrying.
public enum ConsentStopReason: String, Sendable, Equatable, CaseIterable {
    case changed
    case unverifiable
    case expired
    /// The text would have gone into a password field: no approval allows that.
    case password

    public var localizationKey: String {
        "risk.consent.stopped_\(rawValue)"
    }

    public var safeMessage: String {
        L10n.tr(localizationKey)
    }
}

/// Outcome of reading the live target and significant fields for consent capture or re-verification.
public enum ConsentReadResult: Sendable {
    case verified(ConsentSnapshot)
    case unverifiable(ConsentStopReason)
}

/// Pure helpers for building, verifying, formatting, and redacting exact-effect consents.
public enum ConsentGuard {
    /// Generates a fresh 32-byte salt for one consent attempt.
    public static func newSalt() -> Data {
        SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
    }

    /// Salted SHA-256 digest of a UTF-8 string.
    public static func digest(_ value: String, salt: Data) -> Data {
        var hasher = SHA256()
        hasher.update(data: salt)
        var length = UInt64(value.utf8.count).bigEndian
        withUnsafeBytes(of: &length) { hasher.update(bufferPointer: $0) }
        hasher.update(data: Data(value.utf8))
        return Data(hasher.finalize())
    }

    private static let polishFoldMap: [Character: Character] = [
        "ą": "a", "ć": "c", "ę": "e", "ł": "l", "ń": "n", "ó": "o", "ś": "s", "ź": "z", "ż": "z",
        "Ą": "a", "Ć": "c", "Ę": "e", "Ł": "l", "Ń": "n", "Ó": "o", "Ś": "s", "Ź": "z", "Ż": "z",
    ]

    /// Removes invisible format characters, folds Polish diacritics, and lowercases.
    public static func foldPolishAndLower(_ text: String) -> String {
        let visible = text.unicodeScalars.filter { $0.properties.generalCategory != .format }
        var result = String()
        result.reserveCapacity(text.utf8.count)
        for ch in String(String.UnicodeScalarView(visible)) {
            if let mapped = polishFoldMap[ch] {
                result.append(mapped)
            } else {
                result.append(contentsOf: String(ch).folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased())
            }
        }
        return result
    }

    /// Whether an action requires confirmation under the current risk and `confirmEveryChange` settings.
    public static func shouldConfirm(action: Action, isRisky: Bool, confirmEveryChange: Bool) -> Bool {
        isRisky || (confirmEveryChange && action.isExternalChange)
    }

    /// Verifies a live re-read against an approved snapshot before the side effect happens.
    /// Returns `nil` when safe to execute, or the non-sensitive stop reason.
    public static func verify(approved: ConsentSnapshot, live: ConsentReadResult,
                              approvedAt: TimeInterval, now: TimeInterval,
                              window: TimeInterval = 15) -> ConsentStopReason? {
        guard now >= approvedAt, now - approvedAt < window else {
            return .expired
        }
        switch live {
        case .unverifiable(let reason):
            return reason
        case .verified(let current):
            if approved.isUnverifiable || current.isUnverifiable {
                return .unverifiable
            }
            return approved.matches(current) ? nil : .changed
        }
    }

    /// Safe, localized, non-sensitive stop message for both user display and controller handling.
    public static func stopMessage(for reason: ConsentStopReason) -> String {
        reason.safeMessage
    }

    /// Recognizes a consent stop message in either English or Polish so the agent loop never retries it.
    public static func isConsentStop(_ message: String) -> Bool {
        // A second line may say how much text had already gone in.
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines).prefix { !$0.isNewline }
        guard !trimmed.isEmpty else { return false }
        for reason in ConsentStopReason.allCases {
            for language in ResolvedInterfaceLanguage.allCases {
                let candidate = L10n.tr(reason.localizationKey, language: language)
                if trimmed == candidate { return true }
            }
        }
        return false
    }

    // MARK: - Field Classification & Redaction

    private static let sensitiveTerms: [String] = [
        "password", "passcode", "pin", "cvv", "cvc", "csc", "otp", "2fa", "mfa",
        "token", "secret", "api key", "apikey", "private key", "card number", "credit card",
        "debit card", "haslo", "hasla", "kod sms", "kod blik", "blik", "kod weryfikacyjny",
        "sekret", "klucz api", "klucz prywatny", "numer karty", "nr karty", "pesel", "kod dostepu",
        "verification code", "security code", "one time code", "recovery key", "seed phrase",
    ]

    private static let recipientTerms: [String] = [
        "to", "recipient", "recipients", "cc", "bcc", "email", "e-mail", "mail", "address",
        "phone", "mobile", "contact", "channel", "dm", "user", "username", "handle",
        "receiver", "payee", "beneficiary", "account", "iban", "destination", "send to", "share with",
        "do", "odbiorca", "odbiorcy", "adresat", "dw", "udw", "adres", "telefon", "nr telefonu",
        "numer telefonu", "kontakt", "kanal", "uzytkownik", "odbierajacy", "beneficjent",
        "rachunek", "konto", "nr konta", "numer konta", "odbiorca przelewu", "wyslij do", "udostepnij dla",
    ]

    private static let amountTerms: [String] = [
        "amount", "total", "price", "sum", "cost", "subtotal", "payment", "value",
        "fee", "tax", "tip", "charge", "transfer", "balance", "currency",
        "order total", "grand total", "you pay", "to pay",
        "kwota", "suma", "razem", "lacznie", "cena", "koszt", "wartosc", "platnosc",
        "do zaplaty", "przelew", "oplata", "podatek", "napiwek", "waluta", "saldo",
        "kwota przelewu", "calosc", "naleznosc",
    ]

    private static let subjectTerms: [String] = [
        "subject", "title", "topic", "headline", "heading",
        "temat", "tytul", "tytul przelewu", "naglowek",
    ]

    private static let contentTerms: [String] = [
        "message", "body", "content", "comment", "post", "reply", "text", "note",
        "description", "compose", "draft", "reason", "memo", "caption", "tweet", "details",
        "wiadomosc", "tresc", "komentarz", "odpowiedz", "tekst", "notatka", "opis", "wpis",
        "uwagi", "uzasadnienie", "szczegoly", "powod",
    ]

    private static func matchesAnyTerm(_ foldedLabel: String, terms: [String]) -> Bool {
        let words = foldedLabel.split { !$0.isLetter && !$0.isNumber && $0 != "-" }.map(String.init)
        guard !words.isEmpty else { return false }
        let joined = words.joined(separator: " ")
        return terms.contains { term in
            if term.contains(" ") {
                return joined == term || joined.hasPrefix(term + " ") || joined.hasSuffix(" " + term)
                    || joined.contains(" " + term + " ")
            }
            return words.contains(term)
        }
    }

    /// Labels of password fields only. PINs, card data and one-time codes are sensitive, not passwords.
    private static let passwordTerms: [String] = [
        "password", "passcode", "passphrase", "pass phrase", "pass word", "pass code", "passwd", "pwd",
        "passwordconfirmation", "passwordconfirm", "passwordfield", "passwordinput",
        "haslo", "hasla", "haslu", "haslem", "hasle", "hasel", "haslom", "haslami", "haslach",
    ]
    /// Words that also count at the end of a longer one ("newpassword", "confirmhasla").
    private static let passwordEndings = ["password", "passcode", "passphrase", "passwd", "pwd", "haslo", "hasla"]
    /// Names of one-time codes that contain a password word. They are codes, with the rules codes have.
    private static let oneTimeCodeNames: Set<String> = [
        "one time password", "one time passcode", "one time pass code", "onetime password", "onetime passcode",
        "onetimepassword", "onetimepasscode", "otp password", "otp passcode", "sms password", "sms passcode",
        "haslo jednorazowe", "hasla jednorazowe", "hasla jednorazowego", "haslem jednorazowym", "jednorazowe haslo",
        "jednorazowego hasla", "haslo sms", "hasla sms", "haslo z sms", "hasla z sms", "sms haslo",
    ]

    /// Whether a field's label names a password. The model may never enter text there, with or without
    /// approval; the other sensitive labels (`isSensitiveLabel`) keep their own rules. Only a label that is
    /// nothing but the name of a one-time code (`isOneTimeCodeLabel`) is exempt; any other mention of a password counts.
    public static func isPasswordLabel(_ label: String) -> Bool {
        guard !isOneTimeCodeLabel(label) else { return false }
        // As written, and with "loginPassword" and "password2" split into words.
        return [label, splittingCompounds(label)].map(paddedWords).contains { words in
            passwordTerms.contains { words.contains(" \($0) ") }
                || words.split(separator: " ").contains { word in passwordEndings.contains { word.hasSuffix($0) } }
        }
    }

    /// What may stand around the name of a one-time code: an instruction before it and its length after it.
    /// Nothing else, so a label that says anything more about a password is a password field.
    private static let codeInstruction = #"^(?:wpisz|podaj|wprowadz|enter|type|provide) (?:(?:your|the|swoj|swoje) )?"#
    private static let codeLength = #" (?:\([0-9]{1,2}[ -](?:cyfry?|digits?)\)|[0-9]{1,2}[ -](?:cyfry?|digits?))$"#

    /// Whether the whole label is the name of a one-time code that has a password word in it ("one-time
    /// password", "Wpisz hasło SMS (6 cyfr):"). Other punctuation, a line break or any further word makes it
    /// something else.
    private static func isOneTimeCodeLabel(_ label: String) -> Bool {
        var name = foldPolishAndLower(label).trimmingCharacters(in: .whitespacesAndNewlines)
        while let last = name.last, last == ":" || last == "*" || last == " " { name.removeLast() }
        for addition in [codeInstruction, codeLength] {
            name = name.replacingOccurrences(of: addition, with: "", options: .regularExpression)
        }
        guard name.allSatisfy({ $0.isLetter || $0.isNumber || $0 == " " || $0 == "-" || $0 == "_" }),
              !name.contains(" -"), !name.contains("- ") else { return false }
        return oneTimeCodeNames.contains(name.split { !$0.isLetter && !$0.isNumber }.joined(separator: " "))
    }

    /// Whether a field with this label follows the rules for PINs, cards and codes: every sensitive label,
    /// and every name `isPasswordLabel` lets through as a one-time code.
    public static func hasCodeRules(_ label: String) -> Bool {
        isSensitiveLabel(label) || isOneTimeCodeLabel(label)
    }

    /// The label's words, folded, with single spaces and one at each end.
    private static func paddedWords(_ text: String) -> String {
        " " + foldPolishAndLower(text).split { !$0.isLetter && !$0.isNumber }.joined(separator: " ") + " "
    }

    private static func splittingCompounds(_ text: String) -> String {
        var result = ""
        var previous: Character?
        for character in text {
            if let previous, (previous.isLowercase && character.isUppercase)
                || (previous.isLetter && character.isNumber) || (previous.isNumber && character.isLetter) {
                result.append(" ")
            }
            result.append(character)
            previous = character
        }
        return result
    }

    public static func isSensitiveLabel(_ label: String) -> Bool {
        let folded = foldPolishAndLower(label)
        guard !folded.isEmpty else { return false }
        return matchesAnyTerm(folded, terms: sensitiveTerms)
    }

    public static func classifyField(label: String, role: String, subrole: String?) -> (kind: ConsentFieldKind, isSensitive: Bool) {
        let secureRole = role == "AXSecureTextField" || subrole == "AXSecureTextField"
        let sensitive = secureRole || isSensitiveLabel(label)
        let folded = foldPolishAndLower(label)
        if matchesAnyTerm(folded, terms: recipientTerms) { return (.recipient, sensitive) }
        if matchesAnyTerm(folded, terms: amountTerms) { return (.amount, sensitive) }
        if matchesAnyTerm(folded, terms: subjectTerms) { return (.subject, sensitive) }
        if matchesAnyTerm(folded, terms: contentTerms) { return (.content, sensitive) }
        return (.other, sensitive)
    }

    private static let emailPattern = #"[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}"#
    private static let currencyPattern = #"(?:[$€£]\s*\d{1,3}(?:[ ,.\x{00A0}]\d{3})*(?:[.,]\d{1,2})?|\d{1,3}(?:[ ,.\x{00A0}]\d{3})*(?:[.,]\d{1,2})?\s*(?:PLN|EUR|USD|GBP|CHF|zł|zl|€|\$|£))"#

    private static let emailRegex = try? NSRegularExpression(pattern: emailPattern)
    private static let currencyRegex = try? NSRegularExpression(pattern: currencyPattern, options: [.caseInsensitive])

    /// Extracts significant fields from static texts (key-value lines, all emails, all currency amounts).
    /// Sensitive key-value lines are redacted (`isSensitive = true`, `displayValue = nil`).
    public static func extractStaticFields(from texts: [String], salt: Data) -> [ConsentField] {
        var fields: [ConsentField] = []
        var seen = Set<String>()

        func addUnique(_ field: ConsentField, dedupeKey: String) {
            if seen.insert(dedupeKey).inserted {
                fields.append(field)
            }
        }

        for raw in texts {
            let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty else { continue }
            var sensitiveLine = false
            // Key-value summary line ("To: alice@example.com", "Do zapłaty: 199,00 zł", "Kwota: 50 PLN")
            if let colon = cleaned.firstIndex(of: ":") {
                let rawKey = String(cleaned[..<colon]).trimmingCharacters(in: .whitespaces)
                let rawValue = String(cleaned[cleaned.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
                if !rawKey.isEmpty, rawKey.count <= 40, !rawValue.isEmpty {
                    let classification = classifyField(label: rawKey, role: "AXStaticText", subrole: nil)
                    if classification.kind != .other || classification.isSensitive {
                        let field = ConsentField.make(kind: classification.kind, label: rawKey, rawValue: rawValue,
                                                      isSensitive: classification.isSensitive, isReadable: true, salt: salt)
                        addUnique(field, dedupeKey: "kv:\(classification.kind.rawValue):\(foldPolishAndLower(rawKey)):\(field.valueDigest.base64EncodedString())")
                        sensitiveLine = classification.isSensitive
                    }
                }
            }
            if sensitiveLine { continue }
            let fullRange = NSRange(cleaned.startIndex..., in: cleaned)
            // All email addresses on the line
            if let emailRegex {
                for match in emailRegex.matches(in: cleaned, range: fullRange) {
                    guard let range = Range(match.range, in: cleaned) else { continue }
                    let email = String(cleaned[range])
                    let field = ConsentField.make(kind: .recipient, label: "", rawValue: email,
                                                  isSensitive: false, isReadable: true, salt: salt)
                    addUnique(field, dedupeKey: "email:\(field.valueDigest.base64EncodedString())")
                }
            }
            // All currency amounts on the line
            if let currencyRegex {
                for match in currencyRegex.matches(in: cleaned, range: fullRange) {
                    guard let range = Range(match.range, in: cleaned) else { continue }
                    let amount = String(cleaned[range]).trimmingCharacters(in: .whitespaces)
                    let field = ConsentField.make(kind: .amount, label: "", rawValue: amount,
                                                  isSensitive: false, isReadable: true, salt: salt)
                    addUnique(field, dedupeKey: "amount:\(field.valueDigest.base64EncodedString())")
                }
            }
        }
        return fields
    }

    /// True when the screen observation carries concrete form data (recipient, amount, subject,
    /// content, email, currency amount, or warning dialog text) that a model-written `confirm`
    /// must never gloss over.
    public static func hasSignificantContext(in screen: ScreenObservation) -> Bool {
        for element in screen.elements {
            if element.dialog != nil { return true }
            if element.isTextInput {
                let hasValue = !(element.value?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
                let classification = classifyField(label: element.label, role: element.role, subrole: element.subrole)
                if element.isSecure || classification.isSensitive { return true }
                if hasValue && (classification.kind != .other || element.role == "AXTextArea" || element.role == "AXTextField") {
                    return true
                }
            }
            if element.role == "AXStaticText" || element.role == "AXHeading" {
                let combined = [element.label, element.value ?? ""].joined(separator: " ")
                if !extractStaticFields(from: [combined], salt: Data()).isEmpty { return true }
            }
        }
        return false
    }

    // MARK: - Formatting

    /// Builds a structured PL/EN confirmation prompt for the user showing operation, app/window/element
    /// identity, warning text, and significant fields (with sensitive values redacted).
    public static func formatPrompt(for snapshot: ConsentSnapshot) -> String {
        var lines: [String] = []
        lines.append(L10n.format("risk.consent.header", snapshot.operation.localizedTitle))
        if let detail = snapshot.operationDetail, !detail.isEmpty {
            lines.append(L10n.format("risk.consent.line.detail", detail))
        }
        lines.append(L10n.format("risk.consent.line.app", snapshot.target.appName))
        let windowName = snapshot.target.windowTitle.flatMap { $0.isEmpty ? nil : $0 }
        if let windowName {
            lines.append(L10n.format("risk.consent.line.window", windowName))
        } else if snapshot.target.windowIdentity != nil {
            lines.append(L10n.format("risk.consent.line.window", L10n.tr("risk.consent.unnamed_window")))
        }
        if let label = snapshot.target.elementLabel, !label.isEmpty {
            lines.append(L10n.format("risk.consent.line.element", "“\(label)”"))
        } else if snapshot.target.elementRole != nil {
            lines.append(L10n.format("risk.consent.line.element", L10n.tr("risk.consent.unnamed_element")))
        }
        for field in snapshot.fields {
            let valueText = field.isSensitive
                ? L10n.tr("risk.consent.redacted")
                : (field.displayValue ?? L10n.tr("risk.consent.redacted"))
            if field.label.isEmpty {
                lines.append(L10n.format("risk.consent.line.field", field.kind.localizedLabel, valueText))
            } else {
                lines.append(L10n.format("risk.consent.line.field_labeled", field.kind.localizedLabel, field.label, valueText))
            }
        }
        if let warning = snapshot.dialogWarning, !warning.isEmpty {
            lines.append(L10n.format("risk.consent.line.warning", warning))
        }
        return lines.joined(separator: "\n")
    }
}

public extension Action {
    /// True for actions that can change external application state or trigger side effects.
    /// Used when `confirmEveryChange` is enabled. Pure cursor hover (`move`), annotations,
    /// `say`, `wait`, `look`, `done` and `confirm` itself are not external changes.
    var isExternalChange: Bool {
        switch self {
        case .click, .drag, .scroll, .type, .set, .key, .open:
            return true
        case .move, .wait, .look, .say, .annotate, .clearAnnotations, .confirm, .done:
            return false
        }
    }
}
