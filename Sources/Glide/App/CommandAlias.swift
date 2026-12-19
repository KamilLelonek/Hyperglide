import Foundation
import GlideCore

/// A phrase expands once. The result goes through the same parser and approvals as typed input.
struct CommandAlias: Identifiable, Codable, Equatable, Sendable {
    var id = UUID()
    var phrase = ""
    var targetID = "effort"
    var instruction = ""

    static let agent = "agent"
    var target: SettingsCommandEntry? { SettingsCommandCatalog.targets.first { $0.id == targetID } }
    var acceptsText: Bool { target.map { $0.phrase != $0.copyText } ?? false }
    var title: String { target?.phrase ?? instruction }

    private var words: [String] { GlideVoiceCommand.tokenize(phrase).map(\.normalized) }

    func problem(among aliases: [CommandAlias]) -> String? {
        let key = words
        guard !key.isEmpty, phrase.count <= 80, key.joined().count >= 3 else {
            return L10n.tr("alias.problem.length")
        }
        guard !GlideVoiceCommand.containsNegation(key),
              !["tak", "ok", "okej", "yes", "potwierdzam", "zatwierdz", "anuluj"].contains(key.joined(separator: " "))
        else { return L10n.tr("alias.problem.ambiguous") }
        guard LocalCommand.recognize(phrase) == nil else { return L10n.tr("alias.problem.builtin") }
        if aliases.contains(where: {
            $0.id != id && ($0.words == key || ($0.acceptsText && key.starts(with: $0.words))
                              || (acceptsText && $0.words.starts(with: key)))
        }) { return L10n.tr("alias.problem.conflict") }
        if targetID == Self.agent {
            let text = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, text.count <= 1200 else { return L10n.tr("alias.problem.instruction") }
            if LocalCommand.recognize(text) != nil { return L10n.tr("alias.problem.local_target") }
        } else if target == nil {
            return L10n.tr("alias.problem.invalid_target")
        }
        return nil
    }

    func expansion(for text: String, tokens: [GlideVoiceCommand.Token]) -> String? {
        let key = words
        guard !key.isEmpty, tokens.count >= key.count,
              tokens.prefix(key.count).map(\.normalized) == key else { return nil }
        if acceptsText, let target {
            let tail = GlideVoiceCommand.cleanDraftPayload(text[tokens[key.count - 1].range.upperBound...])
            guard !tail.isEmpty, tail != "." else { return nil }
            let expanded = target.copyText + tail
            guard LocalCommand.recognize(expanded) != nil else { return nil }
            return expanded
        }
        guard tokens.count == key.count else { return nil }
        if targetID == Self.agent { return instruction.trimmingCharacters(in: .whitespacesAndNewlines) }
        return target?.copyText
    }
}

extension AppSettings {
    func expandedCommand(_ input: String) -> String {
        guard !commandAliases.isEmpty, LocalCommand.recognize(input) == nil else { return input }
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let tokens = GlideVoiceCommand.tokenize(text)
        guard tokens.first?.range.lowerBound == text.startIndex else { return input }
        for alias in commandAliases {
            if let expansion = alias.expansion(for: text, tokens: tokens),
               alias.problem(among: commandAliases) == nil { return expansion }
        }
        return input
    }

    func saveAlias(_ alias: CommandAlias) {
        guard alias.problem(among: commandAliases) == nil else { return }
        var copy = alias
        copy.phrase = alias.phrase.trimmingCharacters(in: .whitespacesAndNewlines)
        if copy.targetID != CommandAlias.agent { copy.instruction = "" }
        if let index = commandAliases.firstIndex(where: { $0.id == alias.id }) {
            commandAliases[index] = copy
        } else {
            commandAliases.append(copy)
        }
    }

    /// Recognition only. No actions, model request, screen or clipboard access.
    func commandPreview(for input: String) -> String {
        let text = expandedCommand(input)
        guard let command = LocalCommand.recognize(text) else {
            return text == input ? L10n.tr("alias.preview.assistant") : L10n.format("alias.preview.expanded_assistant", text)
        }
        if case .glide(.effort(let level)) = command {
            if effortOptions.contains(level) { return L10n.format("alias.preview.effort", LocalCommandRouter.effortLabel(level)) }
            return L10n.format("alias.preview.effort_unsupported", effortOptions.joined(separator: ", "))
        }
        if let entry = SettingsCommandCatalog.allEntries.first(where: { $0.expected == command }) {
            return entry.needsConfirmation
                ? L10n.format("alias.preview.requires_confirmation", entry.phrase)
                : entry.phrase
        }
        return L10n.format("alias.preview.local", text)
    }
}
