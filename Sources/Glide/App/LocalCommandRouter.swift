import Foundation
import GlideCore

/// A short spoken command Glide runs itself, without the model.
enum LocalCommand: Equatable, Sendable {
    case glide(GlideVoiceCommand)
    case screenStudio(ScreenStudioCommand)
    case help, settings

    /// The local command `text` is, or nil for free-form text meant for the agent.
    static func recognize(_ text: String) -> LocalCommand? {
        let phrase = ProductName.canonicalized(ScreenStudioCommand.normalizedWords(text)).joined(separator: " ")
        if helpPhrases.contains(phrase) { return .help }
        if ["ustawienia hyperglide", "otworz ustawienia hyperglide", "pokaz ustawienia hyperglide"].contains(phrase) {
            return .settings
        }
        if let command = GlideVoiceCommand.parse(text) { return .glide(command) }
        if let command = ScreenStudioCommand.parse(text) { return .screenStudio(command) }
        return nil
    }

    private static let helpPhrases: Set<String> = [
        "pokaz komendy", "pokaz polecenia", "pokaz komendy glosowe", "pokaz polecenia glosowe",
        "pomoc glosowa", "komendy glosowe", "polecenia glosowe", "lista komend", "jakie sa komendy",
    ]
}

/// The side effects that leave Glide: T3 Code and Screen Studio. Tests pass closures; `live()` uses the real apps.
struct LocalCommandActions {
    /// Opens T3 Code and, with a draft, prepares it in the prompt field without sending. Returns Polish feedback.
    var openT3: @MainActor (_ draft: String?) async throws -> String
    /// Runs one Screen Studio command once (never retried). Returns Polish feedback.
    var screenStudio: @MainActor (ScreenStudioCommand) async throws -> String
    var note: @MainActor (NoteCommand) async throws -> String

    @MainActor
    static func live(screenStudio: ScreenStudioControl? = nil, notes: NoteShelf) -> LocalCommandActions {
        let control = screenStudio ?? ScreenStudioControl()
        return LocalCommandActions(
            openT3: { draft in try await T3VoiceAction.open(draft: draft) },
            screenStudio: { command in try await control.perform(command) },
            note: { try await notes.perform($0) }
        )
    }
}

/// Routes recognized voice commands to local actions; everything else goes to the agent.
///
/// `handle` answers synchronously: true when the text was a local command (or was held back because a
/// local command is still running), false when it should go to the agent. A recognized command that
/// fails is reported through `feedback(_, true)` and never handed to the model. One local command runs
/// at a time. While the agent works, commands that would change the model, take a window or ask for a
/// confirmation are refused.
@MainActor
final class LocalCommandRouter {
    private enum Stage { case idle, confirming, running }

    private let settings: AppSettings
    private let confirm: @MainActor (String) async -> Bool
    private let hideBar: @MainActor () -> Void
    private let openSettings: @MainActor () -> Void
    private let clearDrawings: @MainActor () -> Void
    private let newConversation: @MainActor () -> Void
    private let setRecording: @MainActor (Bool) -> Void
    private let setConversation: @MainActor (Bool) -> Void
    private let feedback: @MainActor (String, Bool) -> Void
    private let actions: LocalCommandActions
    private let perf: PerfTrace
    private let modelSwitchBlocker: (@MainActor (String) -> String?)?
    private let shouldHideBarOnRecordingStart: @MainActor () -> Bool

    private var stage: Stage = .idle
    /// Bumped by every start and by `cancel()`: a confirmation answered after a cancel is ignored.
    private var generation = 0
    /// The running async command, for tests to await.
    private(set) var currentTask: Task<Void, Never>?
    /// The running command's timings.
    private var trace: PerfTrace.ID?

    var isBusy: Bool { stage != .idle }

    init(settings: AppSettings,
         confirm: @escaping @MainActor (String) async -> Bool,
         hideBar: @escaping @MainActor () -> Void,
         openSettings: @escaping @MainActor () -> Void,
         clearDrawings: @escaping @MainActor () -> Void,
         newConversation: @escaping @MainActor () -> Void = {},
         setRecording: @escaping @MainActor (Bool) -> Void,
         setConversation: @escaping @MainActor (Bool) -> Void,
         feedback: @escaping @MainActor (String, Bool) -> Void,
         actions: LocalCommandActions? = nil,
         perf: PerfTrace = .shared,
         modelSwitchBlocker: (@MainActor (String) -> String?)? = nil,
         shouldHideBarOnRecordingStart: (@MainActor () -> Bool)? = nil) {
        self.perf = perf
        self.modelSwitchBlocker = modelSwitchBlocker
        self.shouldHideBarOnRecordingStart = shouldHideBarOnRecordingStart ?? { !GlideStudioMode.shared.showCommandBarInCapture }
        self.settings = settings
        self.confirm = confirm
        self.hideBar = hideBar
        self.openSettings = openSettings
        self.clearDrawings = clearDrawings
        self.newConversation = newConversation
        self.setRecording = setRecording
        self.setConversation = setConversation
        self.feedback = feedback
        self.actions = actions ?? .live(notes: NoteShelf(settings: settings))
    }

    // MARK: Entry points

    func handle(_ text: String, agentBusy: Bool) -> Bool {
        let parse = perf.begin(.localCommandParse)
        let recognized = LocalCommand.recognize(text)
        perf.end(parse)
        guard let command = recognized else {
            guard isBusy else { return false }
            feedback(stage == .confirming ? Messages.busyConfirming : Messages.busyFreeText, true)
            perf.finish(perf.takeSubmitted(.local), .refused)
            return true
        }
        let request = perf.takeSubmitted(.local)
        if command == .help {
            feedback(Messages.help, false)
            perf.finish(request, .done)
            return true
        }
        if isBusy {
            feedback(stage == .confirming ? Messages.busyConfirming : Messages.busy, true)
            perf.finish(request, .refused)
            return true
        }
        if agentBusy, let reason = Self.refusalDuringAgent(command) {
            feedback(reason, true)
            perf.finish(request, .refused)
            return true
        }
        trace = request
        perf.runsLocally(request)
        run(command)
        if !isBusy { perf.finish(request, .done) } // Otherwise the command's task finishes it.
        return true
    }

    /// Cancels a command waiting for confirmation. A command already sent to T3 Code or Screen Studio is
    /// not torn in half: its result is still reported.
    func cancel() {
        switch stage {
        case .idle:
            return
        case .confirming:
            generation += 1
            stage = .idle
            currentTask?.cancel()
            feedback(Messages.cancelled, false)
            perf.finish(trace, .stopped)
        case .running:
            feedback(Messages.cannotCancel, false)
        }
    }

    // MARK: Commands

    private func run(_ command: LocalCommand) {
        switch command {
        case .help:
            feedback(Messages.help, false)
        case .settings:
            openSettings()
        case .glide(.hideBar):
            hideBar()
            feedback(L10n.tr("local_cmd.hide_bar"), false)
        case .glide(.clearDrawings):
            clearDrawings()
            feedback(L10n.tr("local_cmd.clear_drawings"), false)
        case .glide(.newConversation):
            newConversation()
        case .glide(.conversation(let on)):
            setConversation(on)
            if !on { feedback(L10n.tr("local_cmd.conversation_ended"), false) } // Started, the bar shows that it listens.
        case .glide(.selectModel(let id)):
            selectModel(id)
        case .glide(.effort(let level)):
            setEffort(level)
        case .glide(.openT3):
            runAsync { try await $0.actions.openT3(nil) }
        case .glide(.draftT3(let draft)):
            runAsync { try await $0.actions.openT3(draft) }
        case .glide(.note(let note)):
            runAsync { try await $0.actions.note(note) }
        case .screenStudio(.start):
            startRecording()
        case .screenStudio(let ssCommand):
            runAsync { router in
                let message = try await router.actions.screenStudio(ssCommand)
                switch ssCommand {
                case .finish: router.setRecording(false)
                case .pause, .resume, .marker: router.setRecording(true)
                case .start, .status, .openControls: break
                }
                return message
            }
        }
    }

    private func selectModel(_ id: String) {
        if let blocker = modelSwitchBlocker?(id) {
            feedback(blocker, true)
            perf.finish(trace, .refused)
            return
        }
        let name = ModelChoice.displayName(for: id)
        var message = settings.isAIActivated && settings.model == id
            ? L10n.format("local_cmd.model_already", name)
            : L10n.format("local_cmd.model_selected", name)
        if !settings.isAIActivated || settings.model != id {
            settings.activateAI(model: id)
        }
        // Consent for Astra clips stays the user's own choice in Settings.
        if id == AppSettings.astraClipModelID, !settings.astraClipConsent {
            message += L10n.tr("local_cmd.astra_consent_hint")
        }
        feedback(message, false)
    }

    private func setEffort(_ level: String) {
        guard settings.isAIActivated else {
            feedback(L10n.tr("local_cmd.effort.no_ai"), true)
            perf.finish(trace, .refused)
            return
        }
        let name = ModelChoice.displayName(for: settings.model)
        let options = settings.effortOptions
        guard !options.isEmpty else {
            feedback(L10n.format("local_cmd.effort.none", name), true)
            perf.finish(trace, .refused)
            return
        }
        guard options.contains(level) else {
            let list = options.map(Self.effortLabel).joined(separator: ", ")
            feedback(L10n.format("local_cmd.effort.unsupported", name, Self.effortLabel(level), list), true)
            perf.finish(trace, .refused)
            return
        }
        settings.selectedEffort = level
        feedback(L10n.format("local_cmd.effort.set", Self.effortLabel(level), name), false)
    }

    /// Asks first, then hides the bar (unless bar capture is allowed) and marks recording before Screen Studio starts; undone on failure.
    private func startRecording() {
        stage = .confirming
        generation += 1
        let token = generation
        currentTask = Task { [weak self] in
            guard let self else { return }
            let approved = await self.confirm(Messages.startConfirmation)
            guard token == self.generation, !Task.isCancelled else { return }
            guard approved else {
                self.stage = .idle
                self.feedback(L10n.tr("local_cmd.recording_declined"), false)
                self.perf.finish(self.trace, .stopped)
                return
            }
            self.stage = .running
            if self.shouldHideBarOnRecordingStart() {
                self.hideBar()
            }
            self.setRecording(true)
            do {
                let message = try await self.actions.screenStudio(.start)
                self.stage = .idle
                self.feedback(message, false)
                self.perf.finish(self.trace, .done)
            } catch {
                self.setRecording(false)
                self.stage = .idle
                self.feedback(Self.describe(error), true)
                self.perf.finish(self.trace, .error)
            }
        }
    }

    private func runAsync(_ body: @escaping @MainActor (LocalCommandRouter) async throws -> String) {
        stage = .running
        generation += 1
        currentTask = Task { [weak self] in
            guard let self else { return }
            do {
                let message = try await body(self)
                self.stage = .idle
                self.feedback(message, false)
                self.perf.finish(self.trace, .done)
            } catch {
                self.stage = .idle
                self.feedback(Self.describe(error), true)
                self.perf.finish(self.trace, .error)
            }
        }
    }

    // MARK: Rules and texts

    /// Why `command` can't run while the agent works, or nil when it can.
    private static func refusalDuringAgent(_ command: LocalCommand) -> String? {
        switch command {
        case .glide(.selectModel), .glide(.effort):
            return L10n.tr("local_cmd.refusal.model_effort")
        case .glide(.newConversation):
            return Messages.busyNewConversation
        case .settings:
            return L10n.tr("local_cmd.refusal.settings")
        case .glide(.note(.save)): return nil
        case .glide(.note(.show)), .glide(.note(.copyLatest)):
            return L10n.tr("local_cmd.refusal.notes")
        case .glide(.openT3), .glide(.draftT3):
            return L10n.tr("local_cmd.refusal.t3")
        case .screenStudio(.start):
            return L10n.tr("local_cmd.refusal.ss_start")
        case .screenStudio(.finish), .screenStudio(.openControls):
            return L10n.tr("local_cmd.refusal.ss_window")
        case .help, .glide(.hideBar), .glide(.clearDrawings), .glide(.conversation),
             .screenStudio(.pause), .screenStudio(.resume), .screenStudio(.marker), .screenStudio(.status):
            return nil
        }
    }

    static func effortLabel(_ level: String) -> String {
        switch level {
        case "low": return L10n.tr("local_cmd.effort.low")
        case "medium": return L10n.tr("local_cmd.effort.medium")
        case "high": return L10n.tr("local_cmd.effort.high")
        case "xhigh": return L10n.tr("local_cmd.effort.xhigh")
        case "max": return L10n.tr("local_cmd.effort.max")
        default: return level
        }
    }

    private static func describe(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }

    enum Messages {
        static var startConfirmation: String { L10n.tr("local_cmd.msg.start_confirmation") }
        static var busy: String { L10n.tr("local_cmd.msg.busy") }
        static var busyFreeText: String { L10n.tr("local_cmd.msg.busy_free_text") }
        static var busyConfirming: String { L10n.tr("local_cmd.msg.busy_confirming") }
        static var cancelled: String { L10n.tr("local_cmd.msg.cancelled") }
        static var cannotCancel: String { L10n.tr("local_cmd.msg.cannot_cancel") }
        static var busyNewConversation: String { L10n.tr("local_cmd.msg.busy_new_conversation") }
        static var help: String { L10n.tr("local_cmd.msg.help") }
    }
}
