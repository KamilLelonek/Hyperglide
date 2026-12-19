import Foundation
import GlideCore

/// Short, anchored Polish voice commands handled directly by Glide without invoking the AI model.
///
/// Matches exact command phrases (tolerating Polish STT capitalization, punctuation, diacritics,
/// declensions, and common phonetic mishearings like "te trzy kod" / "T trzy Code"), respects
/// negation, avoids mid-sentence matching, and preserves original dictated text for `draftT3`.
enum GlideVoiceCommand: Equatable, Sendable {
    case selectModel(String)
    case effort(String)
    case openT3
    case draftT3(String)
    case note(NoteCommand)
    case hideBar
    case clearDrawings
    case newConversation
    /// Starts (true) or ends the hands-free conversation.
    case conversation(Bool)

    /// Parses `text` into a direct Glide voice command, or returns `nil` when the utterance
    /// is free-form, negated, or outside the exact command aliases so the model handles it normally.
    static func parse(_ text: String) -> GlideVoiceCommand? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let tokens = tokenize(trimmed)
        guard !tokens.isEmpty else { return nil }

        if let draft = parseDraftT3(tokens: tokens, original: trimmed) {
            return .draftT3(draft)
        }

        let words = tokens.map(\.normalized)
        if let note = parseNote(words, tokens: tokens, original: trimmed) { return .note(note) }
        if containsNegation(words) {
            return nil
        }

        // Every spoken form of the app's name counts as the one the phrase tables use.
        let named = ProductName.canonicalized(words)
        let phrase = named.joined(separator: " ")

        if hideBarPhrases.contains(phrase) {
            return .hideBar
        }
        if clearDrawingsPhrases.contains(phrase) {
            return .clearDrawings
        }
        if newConversationPhrases.contains(strippedPolitePhrase(named)) {
            return .newConversation
        }
        if let on = conversationPhrases[phrase] {
            return .conversation(on)
        }
        if let model = parseSelectModel(phrase) {
            return .selectModel(model)
        }
        if let effort = parseEffort(phrase) {
            return .effort(effort)
        }
        if parseOpenT3(phrase) {
            return .openT3
        }
        return nil
    }

    // Keep the user's original punctuation and wording, including "nie" inside the note.
    private static func parseNote(_ words: [String], tokens: [Token], original: String) -> NoteCommand? {
        guard tokens.first?.range.lowerBound == original.startIndex else { return nil }
        switch words.joined(separator: " ") {
        case "pokaz notatki", "otworz notatki", "pokaz schowek", "otworz schowek z notatkami": return .show
        case "skopiuj ostatnia notatke": return .copyLatest
        default: break
        }
        let commands: [([String], ClipNote.Kind)] = [
            (["zapisz", "zaznaczenie"], .selection), (["zapisz", "zaznaczony", "tekst"], .selection),
            (["zapisz", "schowek"], .clipboard), (["zapisz", "ze", "schowka"], .clipboard),
            (["zapisz", "to"], .screen), (["zapisz", "ekran"], .screen),
            (["zapisz", "notatke"], .text), (["dodaj", "notatke"], .text), (["notatka"], .text)
        ]
        for (prefix, kind) in commands where words.starts(with: prefix) {
            var count = prefix.count
            let tail = original[tokens[count - 1].range.upperBound...]
            if kind != .text {
                if words.count == count { return .save(kind, "") }
                if words.count >= count + 2, words[count] == "z",
                   ["notatka", "notatku", "opisem"].contains(words[count + 1]) {
                    count += 2
                } else if !tail.trimmingCharacters(in: .whitespaces).hasPrefix(":") { return nil }
            }
            let payload = cleanDraftPayload(original[tokens[count - 1].range.upperBound...])
            return .save(kind, payload == "." ? "" : payload)
        }
        return nil
    }

    // MARK: - Tokenization & Normalization

    struct Token {
        let range: Range<String.Index>
        let normalized: String
    }

    /// Splits `text` into normalized word tokens while keeping original `String.Index` ranges
    /// so `draftT3` can slice the dictated payload verbatim. Decimal separators between digits
    /// (e.g. "6.3", "6,3") stay inside one token normalized with `.`.
    static func tokenize(_ text: String) -> [Token] {
        var result: [Token] = []
        var tokenStart: String.Index?
        var index = text.startIndex

        while index < text.endIndex {
            let ch = text[index]
            let isDecimalSeparator = (ch == "." || ch == ",")
                && tokenStart != nil
                && isDigitBefore(index, in: text)
                && isDigitAfter(index, in: text)

            if isWordCharacter(ch) || isDecimalSeparator {
                if tokenStart == nil {
                    tokenStart = index
                }
            } else if let start = tokenStart {
                let slice = text[start..<index]
                result.append(Token(range: start..<index, normalized: normalizeToken(slice)))
                tokenStart = nil
            }
            index = text.index(after: index)
        }

        if let start = tokenStart {
            let slice = text[start..<text.endIndex]
            result.append(Token(range: start..<text.endIndex, normalized: normalizeToken(slice)))
        }
        return result
    }

    private static func isWordCharacter(_ ch: Character) -> Bool {
        ch.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) }
    }

    private static func isDigitBefore(_ index: String.Index, in text: String) -> Bool {
        guard index > text.startIndex else { return false }
        let prev = text[text.index(before: index)]
        return prev.isASCII && prev.isNumber
    }

    private static func isDigitAfter(_ index: String.Index, in text: String) -> Bool {
        let next = text.index(after: index)
        guard next < text.endIndex else { return false }
        let ch = text[next]
        return ch.isASCII && ch.isNumber
    }

    private static func normalizeToken(_ slice: Substring) -> String {
        let folded = String(slice)
            .replacingOccurrences(of: "ł", with: "l")
            .replacingOccurrences(of: "Ł", with: "l")
            .replacingOccurrences(of: ",", with: ".")
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "pl_PL"))
        return folded.lowercased()
    }

    private static let negationTokens: Set<String> = [
        "nie", "bez", "anuluj", "odwolaj", "przestan", "zostaw", "niech", "nigdy", "stop"
    ]

    static func containsNegation(_ words: [String]) -> Bool {
        words.contains { negationTokens.contains($0) }
    }

    // MARK: - Simple Commands

    private static let hideBarPhrases: Set<String> = [
        "ukryj pasek",
        "ukryj pasek hyperglide",
        "schowaj pasek",
        "schowaj pasek hyperglide",
        "zwin pasek",
        "zwin pasek hyperglide",
    ]

    private static let clearDrawingsPhrases: Set<String> = [
        "wyczysc adnotacje",
        "wyczysc adnotacje hyperglide",
        "usun adnotacje",
        "usun adnotacje hyperglide",
        "skasuj adnotacje",
        "skasuj adnotacje hyperglide",
        "wyczysc rysunki",
        "wyczysc rysunki hyperglide",
    ]

    private static let conversationPhrases: [String: Bool] = {
        var phrases: [String: Bool] = [:]
        for (verb, on) in ["wlacz": true, "rozpocznij": true, "wylacz": false, "zakoncz": false] {
            phrases["\(verb) rozmowe"] = on
            phrases["\(verb) rozmowe z hyperglide"] = on
        }
        return phrases
    }()

    private static func strippedPolitePhrase(_ words: [String]) -> String {
        var slice = words[...]
        if slice.count > 1, slice.first == "prosze" { slice = slice.dropFirst() }
        if slice.count > 1, slice.last == "prosze" { slice = slice.dropLast() }
        return slice.joined(separator: " ")
    }

    private static let newConversationPhrases: Set<String> = {
        var phrases: Set<String> = []
        let nameSuffixes = ["", " \(ProductName.spoken)", " z \(ProductName.spoken)"]

        for base in ["nowy watek", "nowy wontek", "nowy wotek"] {
            for suffix in nameSuffixes { phrases.insert(base + suffix) }
            for verb in ["otworz", "uruchom", "wlacz", "zacznij", "rozpocznij", "zrob", "utworz", "stworz", "daj"] {
                phrases.insert("\(verb) \(base)")
            }
        }
        phrases.formUnion(["przelacz na nowy watek", "przejdz na nowy watek", "przejdz do nowego watku"])

        for base in ["nowa rozmowa", "nowa rozmowe", "nowa rozmowo"] {
            for suffix in nameSuffixes { phrases.insert(base + suffix) }
        }
        for target in ["nowa rozmowa", "nowa rozmowe"] {
            for verb in ["otworz", "uruchom", "wlacz", "zacznij", "rozpocznij", "zrob"] {
                phrases.insert("\(verb) \(target)")
            }
        }

        for noun in ["historie", "historje", "historia", "historie rozmowy", "historie rozmow",
                     "historie czatu", "historie hyperglide", "historie z hyperglide", "historie paska",
                     "konwersacje", "rozmowe", "watek"] {
            for verb in ["wyczysc", "usun", "skasuj", "zresetuj", "resetuj"] {
                phrases.insert("\(verb) \(noun)")
            }
        }
        phrases.formUnion(["wyczysc historie rozmowy z hyperglide", "wyczysc historie rozmowy hyperglide"])

        for base in ["zacznij od nowa", "zacznijmy od nowa", "zaczynamy od nowa",
                     "zacznij rozmowe od nowa", "zacznij watek od nowa",
                     "zacznij od nowa rozmowe", "zacznij od nowa watek"] {
            for suffix in nameSuffixes { phrases.insert(base + suffix) }
        }

        return phrases
    }()

    // MARK: - Model Selection

    private static let modelVerbPrefixes: [String] = [
        "zmien model na ",
        "zmien model do ",
        "zmien model ",
        "zmien na ",
        "zmien do ",
        "przelacz model na ",
        "przelacz model do ",
        "przelacz sie na ",
        "przelacz na ",
        "przylacz na ",
        "przelacz do ",
        "ustaw model na ",
        "ustaw model ",
        "ustaw na ",
        "wroc do ",
        "wroc na ",
        "wracaj do ",
        "wracaj na ",
        "powrot do ",
        "wlacz model ",
        "wlacz ",
        "uruchom model ",
        "odpal model ",
        "wybierz model ",
        "wybierz ",
        "uzyj modelu ",
        "uzyj ",
    ]

    private static let astraSuffixes: [String] = [
        "",
        " do analizy wideo",
        " do analizy dzwieku",
        " do analizy audio",
        " do analizy obrazu",
        " do analizy wideo i dzwieku",
        " do analizy dzwieku i wideo",
        " do analizy wideo oraz dzwieku",
        " do analizy dzwieku oraz wideo",
        " do analizy wideo dzwieku",
        " do analizy dzwieku wideo",
        " do analizy wideo i audio",
        " do analizy audio i wideo",
        " do analizy wideo audio",
        " pod analize wideo",
        " pod analize dzwieku",
        " pod analize audio",
        " pod analize obrazu",
        " pod analize wideo i dzwieku",
        " pod analize dzwieku i wideo",
        " pod analize wideo oraz dzwieku",
        " pod analize dzwieku oraz wideo",
        " pod analize wideo dzwieku",
        " pod analize dzwieku wideo",
        " pod analize wideo i audio",
        " pod analize audio i wideo",
        " pod analize wideo audio",
    ]

    private static let astra63Bases: [String] = [
        "astra", "astre", "astry", "astro",
        "gpt 6.3 astra", "gpt 6.3 astre", "gpt 6.3 astry",
        "gpt 6 3 astra", "gpt 6 3 astre", "gpt 6 3 astry",
        "gpt6.3 astra", "gpt6.3 astre",
        "6.3 astra", "6.3 astre",
        "astra 6.3", "astre 6.3",
        "codex gpt 6.3 astra", "codex gpt 6.3 astre",
        "codex astra", "codex astre",
    ]

    private static let exactModelTargets: [String: String] = {
        var map: [String: String] = [:]

        for base in astra63Bases {
            for suffix in astraSuffixes {
                map[base + suffix] = "codex/gpt-6.3-astra"
            }
        }

        // GPT-6.2 Sol and GPT-6.2 Astra require an explicit 6.2 qualifier.
        for sol in [
            "gpt 6.2 sol", "gpt 6.2 sola", "gpt 6.2 solowi",
            "gpt 6 2 sol", "gpt 6 2 sola",
            "gpt6.2 sol", "gpt6.2 sola",
            "6.2 sol", "6.2 sola",
            "sol 6.2", "sola 6.2",
            "codex gpt 6.2 sol", "codex gpt 6.2 sola",
        ] {
            map[sol] = "codex/gpt-6.2-sol"
        }

        for astra62 in [
            "gpt 6.2 astra", "gpt 6.2 astre", "gpt 6.2 astry",
            "gpt 6 2 astra", "gpt 6 2 astre", "gpt 6 2 astry",
            "gpt6.2 astra", "gpt6.2 astre",
            "6.2 astra", "6.2 astre",
            "astra 6.2", "astre 6.2",
            "codex gpt 6.2 astra", "codex gpt 6.2 astre",
        ] {
            map[astra62] = "codex/gpt-6.2-astra"
        }

        for sonnet in [
            "sonnet", "sonneta", "sonnetem", "sonnetu",
            "sonet", "soneta", "sonetem", "sonetu",
            "claude sonnet", "claude sonneta", "claude sonet", "claude soneta",
        ] {
            map[sonnet] = "sonnet"
        }

        for opus in [
            "opus", "opusa", "opusem", "opusie",
            "claude opus", "claude opusa",
        ] {
            map[opus] = "opus"
        }

        for haiku in [
            "haiku", "hajku",
            "claude haiku", "claude hajku",
        ] {
            map[haiku] = "haiku"
        }

        return map
    }()

    private static func parseSelectModel(_ phrase: String) -> String? {
        for prefix in modelVerbPrefixes where phrase.hasPrefix(prefix) {
            let target = String(phrase.dropFirst(prefix.count))
            if let modelID = exactModelTargets[target] {
                return modelID
            }
        }
        return nil
    }

    // MARK: - Effort

    private static let effortAliases: [String: String] = [
        "low": "low", "niski": "low", "niska": "low", "niskie": "low", "nisko": "low",
        "maly": "low", "mala": "low", "male": "low", "lekki": "low", "minimalny": "low", "minimum": "low", "minimalne": "low",
        "lo": "low", "lou": "low", "love": "low",
        "medium": "medium", "sredni": "medium", "srednia": "medium", "srednie": "medium",
        "sredniej": "medium", "srednio": "medium", "umiarkowany": "medium", "normalny": "medium", "standardowy": "medium",
        "high": "high", "wysoki": "high", "wysoka": "high", "wysokie": "high", "wysoko": "high",
        "duzy": "high", "gleboki": "high", "haj": "high", "hai": "high",
        "hik": "high", "hikch": "high", "hikach": "high", "hitch": "high",
        "xhigh": "xhigh", "x high": "xhigh", "extra high": "xhigh", "ekstra high": "xhigh",
        "bardzo wysoki": "xhigh", "bardzo wysoka": "xhigh", "bardzo wysokie": "xhigh",
        "ekstra wysoki": "xhigh", "ekstra haj": "xhigh", "extra haj": "xhigh",
        "x haj": "xhigh", "iks haj": "xhigh", "iks high": "xhigh",
        "ultra": "ultra", "persistent": "persistent", "ciagly": "persistent",
        "max": "max", "maks": "max", "maksymalny": "max", "maksymalna": "max",
        "maksymalne": "max", "maksimum": "max",
    ]

    private static let effortNouns: Set<String> = [
        "effort", "efort", "eford", "efford", "effortu", "efortu", "wysilek", "wysilku",
        "rozumowanie", "rozumowania", "myslenie", "myslenia", "reasoning"
    ]

    private static func parseEffort(_ phrase: String) -> String? {
        var parts = phrase.split(separator: " ").map(String.init)[...]
        if parts.first == "prosze" { parts = parts.dropFirst() }
        if parts.last == "prosze" { parts = parts.dropLast() }
        if parts.starts(with: ["zmienie", "fort"]) || parts.starts(with: ["zmienie", "fortna"]) {
            // Polish speech recognition sometimes splits “zmień effort” at the wrong syllable.
            parts = parts.dropFirst(2)
        } else {
            if let verb = parts.first, ["ustaw", "zmien", "wlacz", "przelacz", "przylacz", "zwieksz",
                                         "zwiekszy", "zmniejsz", "przestaw", "daj"].contains(verb) {
                parts = parts.dropFirst()
                if parts.first == "mi" || parts.first == "mnie" { parts = parts.dropFirst() }
            }
            if parts.first == "poziom" { parts = parts.dropFirst() }
            if let noun = parts.first, effortNouns.contains(noun) {
                parts = parts.dropFirst()
            } else if let noun = parts.last, effortNouns.contains(noun) {
                parts = parts.dropLast()
                if parts.last == "poziom" { parts = parts.dropLast() }
            } else {
                return nil
            }
        }
        if parts.first == "na" || parts.first == "do" { parts = parts.dropFirst() }
        if parts.first == "poziom" { parts = parts.dropFirst() }
        return effortAliases[parts.joined(separator: " ")]
    }

    /// The local decoder sometimes hears “efekt” (a video effect). Only an explicit effort
    /// request in the live transcript can disambiguate it, never a guess about an unrelated word.
    static func reconciledTranscript(apple: String, final: String) -> String {
        guard apple != final, final.count < 90, apple.count < 90,
              case .effort(let requested) = parse(apple) else { return final }
        var words = tokenize(final).map(\.normalized)
        guard !containsNegation(words), let i = words.firstIndex(of: "efekt") else { return final }
        words[i] = "effort"
        return parseEffort(words.joined(separator: " ")) == requested ? apple : final
    }

    // MARK: - T3 Code Open & Draft

    /// Normalized token sequences representing "T3 Code (Beta)" and common Polish STT forms.
    private static let t3AppTokenSequences: [[String]] = [
        ["t3", "code", "beta"],
        ["t3", "code"],
        ["t3", "kod", "beta"],
        ["t3", "kod"],
        ["t3code", "beta"],
        ["t3code"],
        ["t", "3", "code", "beta"],
        ["t", "3", "code"],
        ["t", "3", "kod", "beta"],
        ["t", "3", "kod"],
        ["t", "trzy", "code", "beta"],
        ["t", "trzy", "code"],
        ["t", "trzy", "kod", "beta"],
        ["t", "trzy", "kod"],
        ["te", "trzy", "code", "beta"],
        ["te", "trzy", "code"],
        ["te", "trzy", "kod", "beta"],
        ["te", "trzy", "kod"],
        ["te", "3", "code", "beta"],
        ["te", "3", "code"],
        ["te", "3", "kod", "beta"],
        ["te", "3", "kod"],
        ["t3", "beta"],
        ["t3"],
    ]

    private static let openT3Verbs: [[String]] = [
        ["otworz"],
        ["odpal"],
        ["uruchom"],
        ["wlacz"],
        ["pokaz"],
        ["przelacz", "na"],
        ["przejdz", "do"],
        ["wroc", "do"],
    ]

    private static func parseOpenT3(_ phrase: String) -> Bool {
        for verb in openT3Verbs {
            let verbPrefix = verb.joined(separator: " ") + " "
            guard phrase.hasPrefix(verbPrefix) else { continue }
            let target = String(phrase.dropFirst(verbPrefix.count))
            if t3AppTokenSequences.contains(where: { $0.joined(separator: " ") == target }) {
                return true
            }
        }
        return false
    }

    private static let draftT3Prefixes: [[String]] = {
        var patterns: [[String]] = []
        let prepVerbs = ["przygotuj", "wpisz", "wstaw", "napisz", "wrzuc", "wklej"]
        let prepositions = ["w", "do"]
        let tailLabels: [[String]] = [["prompt"], ["tekst"], ["wiadomosc"], []]

        for verb in prepVerbs {
            for prep in prepositions {
                for app in t3AppTokenSequences {
                    for label in tailLabels {
                        patterns.append([verb, prep] + app + label)
                    }
                }
            }
        }

        // "przygotuj prompt w T3 Code ..."
        for app in t3AppTokenSequences {
            patterns.append(["przygotuj", "prompt", "w"] + app)
            patterns.append(["przygotuj", "prompt", "do"] + app)
        }

        // "otwórz/odpal/uruchom/włącz T3 Code [i] wpisz/przygotuj/napisz/wstaw [tam|w nim] [prompt|tekst]: ..."
        let openVerbs = ["otworz", "odpal", "uruchom", "wlacz"]
        let connectors: [[String]] = [["i"], []]
        let writeVerbs = ["wpisz", "przygotuj", "napisz", "wstaw"]
        let optionalPlaces: [[String]] = [["tam"], ["w", "nim"], []]

        for openVerb in openVerbs {
            for app in t3AppTokenSequences {
                for conn in connectors {
                    for writeVerb in writeVerbs {
                        for place in optionalPlaces {
                            for label in tailLabels {
                                patterns.append([openVerb] + app + conn + [writeVerb] + place + label)
                            }
                        }
                    }
                }
            }
        }

        // Longest prefix wins so optional "prompt" / "beta" / "tam" tokens are consumed as part of the command.
        return patterns.sorted { $0.count > $1.count }
    }()

    private static func parseDraftT3(tokens: [Token], original: String) -> String? {
        let words = tokens.map(\.normalized)
        for prefix in draftT3Prefixes {
            guard words.count >= prefix.count else { continue }
            guard Array(words.prefix(prefix.count)) == prefix else { continue }

            let endOfPrefix = tokens[prefix.count - 1].range.upperBound
            let rawTail = original[endOfPrefix...]
            let payload = cleanDraftPayload(rawTail)
            return payload.isEmpty ? nil : payload
        }
        return nil
    }

    /// Strips leading command-separator punctuation (`:`, `,`, `-`, `—`, `–`) and outer whitespace
    /// while preserving all dictated wording, casing, Polish diacritics, and inner punctuation.
    static func cleanDraftPayload(_ tail: Substring) -> String {
        // Dictation often inserts a full stop after the command. Keep ".git" and similar payloads intact.
        if tail.hasPrefix(". ") { return String(tail.dropFirst(2)).trimmingCharacters(in: .whitespacesAndNewlines) }
        let separatorScalars = CharacterSet.whitespacesAndNewlines
            .union(CharacterSet(charactersIn: ":,-–—"))
        var start = tail.startIndex
        while start < tail.endIndex,
              tail[start].unicodeScalars.allSatisfy({ separatorScalars.contains($0) }) {
            start = tail.index(after: start)
        }
        return String(tail[start...]).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
