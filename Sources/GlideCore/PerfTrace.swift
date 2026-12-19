import Foundation
import os

/// Times the stages of one interaction (a held shortcut, a ⌘D utterance, a typed request) and writes them as
/// one JSON line when it ends, plus the same stages as `OSSignposter` intervals for Instruments.
///
/// Off unless `defaults write app.hyperglide.mac perfLogEnabled -bool YES`; the flag is read when an interaction
/// begins. While it is off no interaction exists, so every call returns after one lock and a nil check.
/// Only numbers and fixed labels are recorded: there is no parameter that takes the user's words, a prompt, a
/// reply or a window title. See docs/PERFORMANCE.md for the fields.
///
/// Several interactions can be open at once (one utterance decodes while the next is spoken, a local command
/// runs while the agent works), so each is in one *slot* at a time: the capture being spoken, the request being
/// routed, the running local command, the running agent task. Marks and stages know their slot; pass `in:` only
/// where the interaction is between slots (a committed utterance waiting for its transcript).
///
/// Thread-safe. Marks may come from the audio thread.
public final class PerfTrace: @unchecked Sendable {

    // MARK: Vocabulary

    public struct ID: Hashable, Sendable { fileprivate let number: UInt64 }

    public enum Mode: String, Sendable { case ptt, conversation, text }
    public enum Route: String, Sendable { case local, instant, llm }
    public enum Outcome: String, Sendable { case done, error, stopped, steered, refused }

    /// Who an interaction belongs to right now.
    public enum Slot: Sendable { case capture, submitted, local, agent }

    /// A moment. The first one of each kind counts.
    public enum Mark: Sendable {
        case hotkeyDown, holdElapsed, micRunning, audioFirstSample, audioFirstBuffer, hotkeyUp, transcriptReady
        case firstThinking, firstText, firstVisibleSay
        // Set by the methods below.
        case voiceStart, utteranceEnd, submitted, send, turnEnd

        var slot: Slot? {
            switch self {
            case .hotkeyDown, .holdElapsed, .micRunning, .audioFirstSample, .audioFirstBuffer, .hotkeyUp, .voiceStart,
                 .utteranceEnd: return .capture
            case .transcriptReady: return nil
            case .submitted: return .submitted
            case .firstThinking, .firstText, .firstVisibleSay, .send, .turnEnd: return .agent
            }
        }
    }

    /// Work with a beginning and an end; its field is `<name>Ms`. Repeated work in one interaction adds up.
    public enum Stage: String, Sendable {
        case micStart, recognizerSetup, engineStart, micStop
        // The parts of `engineStart`, in order. Only `engineRun` starts the hardware.
        case engineQueue, engineCreate, engineInput, engineDevice, engineTap, enginePrepare, engineRun
        case asrDecode
        case localCommandParse, instantParse
        case perceptionAxRead, perceptionAxWalk, perceptionScreenshot, jpegEncode
        case noteCapture
        case voiceModelLoad, voiceModelSwitch

        var slot: Slot? {
            switch self {
            case .micStart, .recognizerSetup, .engineStart, .micStop: return .capture
            case .engineQueue, .engineCreate, .engineInput, .engineDevice, .engineTap, .enginePrepare, .engineRun:
                return .capture
            case .localCommandParse: return .submitted
            case .instantParse, .perceptionAxRead, .perceptionAxWalk, .perceptionScreenshot, .jpegEncode: return .agent
            case .noteCapture: return .local
            case .asrDecode, .voiceModelLoad, .voiceModelSwitch: return nil
            }
        }

        /// Happens outside any interaction: gets a line of its own (`"kind":"event"`).
        var isEvent: Bool { self == .voiceModelLoad || self == .voiceModelSwitch }
        /// Latencies describe the first turn, so looks after the first message don't count.
        var endsWithFirstSend: Bool { slot == .agent }

        var signpost: StaticString {
            switch self {
            case .micStart: return "micStart"
            case .recognizerSetup: return "recognizerSetup"
            case .engineStart: return "engineStart"
            case .micStop: return "micStop"
            case .engineQueue: return "engineQueue"
            case .engineCreate: return "engineCreate"
            case .engineInput: return "engineInput"
            case .engineDevice: return "engineDevice"
            case .engineTap: return "engineTap"
            case .enginePrepare: return "enginePrepare"
            case .engineRun: return "engineRun"
            case .asrDecode: return "asrDecode"
            case .localCommandParse: return "localCommandParse"
            case .instantParse: return "instantParse"
            case .perceptionAxRead: return "perceptionAxRead"
            case .perceptionAxWalk: return "perceptionAxWalk"
            case .perceptionScreenshot: return "perceptionScreenshot"
            case .jpegEncode: return "jpegEncode"
            case .noteCapture: return "noteCapture"
            case .voiceModelLoad: return "voiceModelLoad"
            case .voiceModelSwitch: return "voiceModelSwitch"
            }
        }
    }

    /// A stage under way, from `begin` to `end`.
    public struct Span: @unchecked Sendable {
        fileprivate let stage: Stage
        fileprivate let interaction: ID?
        fileprivate let startedAt: UInt64
        fileprivate let signpost: OSSignpostIntervalState
    }

    /// Signpost intervals between two marks.
    private static let intervals: [(name: StaticString, from: [Mark], to: Mark)] = [
        ("hotkeyHold", [.hotkeyDown], .holdElapsed),
        ("audioFirstBuffer", [.hotkeyDown, .voiceStart], .audioFirstBuffer),
        ("transcriptReady", [.hotkeyUp, .utteranceEnd], .transcriptReady),
        ("sendToFirstThinking", [.send], .firstThinking),
        ("sendToFirstText", [.send], .firstText),
        ("firstTextToFirstVisibleSay", [.firstText], .firstVisibleSay),
        ("turn", [.send], .turnEnd),
    ]

    // MARK: State

    private struct Interaction {
        let uuid = UUID().uuidString
        let mode: Mode
        var route: Route?
        var model: String?
        var effort: String?
        var transcript: String?
        var commitReason: String?
        var marks: [Mark: UInt64] = [:]
        var stages: [Stage: UInt64] = [:]
        /// Finished values (milliseconds, characters, tokens).
        var numbers: [String: Double] = [:]
        var turns = 0
        var allTurns: UInt64 = 0
        var turnSentAt: UInt64?
        var turnFirstTextAt: UInt64?
        var open: [Int: OSSignpostIntervalState] = [:]
    }

    private struct State {
        var nextID: UInt64 = 0
        var live: [ID: Interaction] = [:]
        var slots: [Slot: ID] = [:]
        /// The utterance whose words are being handed over (`deliver`).
        var delivering: ID?
    }

    public static let shared = PerfTrace()
    public static let standardMaxBytes = 5_000_000
    public static var standardFile: URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return caches.appendingPathComponent("Hyperglide/perf-metrics.jsonl")
    }

    private let lock = NSLock()
    private var state = State()
    private let signposter = OSSignposter(subsystem: "app.hyperglide", category: "perf")
    private let isEnabled: @Sendable () -> Bool
    private let now: @Sendable () -> UInt64
    private let version: String
    private let file: URL
    private let maxBytes: Int
    private let writer = DispatchQueue(label: "app.hyperglide.perf", qos: .utility)

    /// - Parameter now: Uptime in nanoseconds.
    public init(file: URL = PerfTrace.standardFile, maxBytes: Int = PerfTrace.standardMaxBytes,
                version: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev",
                isEnabled: @escaping @Sendable () -> Bool = { UserDefaults.standard.bool(forKey: "perfLogEnabled") },
                now: @escaping @Sendable () -> UInt64 = { DispatchTime.now().uptimeNanoseconds }) {
        self.file = file
        self.maxBytes = maxBytes
        self.version = version
        self.isEnabled = isEnabled
        self.now = now
    }

    // MARK: Marks and stages

    /// The capture under way. Work that may outlive it (a microphone still opening after a tap) keeps this and
    /// passes it on, so that it doesn't count for the next one.
    public var capture: ID? { lock.withLock { state.slots[.capture] } }

    /// `id` overrides the mark's own slot. Nothing happens when no interaction is there.
    /// - Parameter time: When it happened (uptime in nanoseconds), if that was before now.
    public func mark(_ mark: Mark, in id: ID? = nil, at time: UInt64? = nil) {
        lock.withLock {
            guard let id = id ?? mark.slot.flatMap({ state.slots[$0] }) else { return }
            record(mark, id, at: time)
        }
    }

    /// Starts timing `stage` for the interaction in its slot (or `slot`, or `id`). nil when there is none.
    public func begin(_ stage: Stage, slot: Slot? = nil, in id: ID? = nil) -> Span? {
        if stage.isEvent {
            guard isEnabled() else { return nil }
            return Span(stage: stage, interaction: nil, startedAt: now(), signpost: signposter.beginInterval(stage.signpost, id: signposter.makeSignpostID()))
        }
        return lock.withLock {
            guard let id = id ?? (slot ?? stage.slot).flatMap({ state.slots[$0] }), state.live[id] != nil else { return nil }
            return Span(stage: stage, interaction: id, startedAt: now(), signpost: signposter.beginInterval(stage.signpost, id: signposter.makeSignpostID()))
        }
    }

    public func end(_ span: Span?) {
        guard let span else { return }
        let elapsed = now() &- span.startedAt
        signposter.endInterval(span.stage.signpost, span.signpost)
        guard let id = span.interaction else {
            write(["kind": "event", "\(span.stage.rawValue)Ms": Self.number(Self.ms(elapsed))])
            return
        }
        lock.withLock {
            guard let interaction = state.live[id],
                  !(span.stage.endsWithFirstSend && interaction.marks[.send] != nil) else { return }
            state.live[id]?.stages[span.stage, default: 0] += elapsed
        }
    }

    // MARK: Voice, until the words are known

    /// The user starts speaking (or may be about to: the shortcut went down). Replaces a capture that came to nothing.
    public func beginCapture(_ mode: Mode) {
        let enabled = isEnabled()
        lock.withLock {
            drop(state.slots[.capture])
            guard enabled else { return }
            let id = create(mode)
            state.slots[.capture] = id
            if mode == .conversation { record(.voiceStart, id) }
        }
    }

    /// The capture was a tap, was cancelled, or had no speech: no line.
    public func discardCapture() {
        lock.withLock { drop(state.slots[.capture]) }
    }

    /// The utterance is over and its transcript comes next. Takes the capture out of its slot, so the next one can
    /// begin; a later utterance of the same conversation has no capture of its own and starts here.
    /// - Parameters:
    ///   - silence: Seconds since the microphone last heard a voice (how long the commit waited).
    ///   - reason: What ended it, when the user didn't.
    public func utteranceEnded(_ mode: Mode, silence: TimeInterval? = nil, reason: UtteranceEnd.Reason? = nil) -> ID? {
        let enabled = isEnabled()
        return lock.withLock {
            let id: ID
            if let capture = state.slots[.capture], state.live[capture]?.mode == mode {
                id = capture
                state.slots[.capture] = nil
            } else {
                guard enabled else { return nil }
                id = create(mode)
            }
            record(.utteranceEnd, id)
            if let silence, silence.isFinite { state.live[id]?.numbers["commitWaitMs"] = silence * 1000 }
            state.live[id]?.commitReason = reason?.rawValue
            return id
        }
    }

    /// Which recognizer's text is used: a model's name, or "apple".
    public func transcript(from source: String, in id: ID?) {
        guard let id else { return }
        lock.withLock { state.live[id]?.transcript = source }
    }

    /// Runs `body`, which hands the utterance's words over: `submitted(voice:)` inside it continues this interaction.
    /// If nothing took the words there is no line.
    @MainActor
    public func deliver(_ id: ID?, _ body: () -> Void) {
        guard let id else { return body() }
        lock.withLock { state.delivering = id }
        body()
        lock.withLock {
            guard state.delivering == id else { return }
            state.delivering = nil
            drop(id)
        }
    }

    public func discard(_ id: ID?) {
        lock.withLock { drop(id) }
    }

    // MARK: Routing

    /// A request enters the app, before anything decides who runs it.
    public func submitted(voice: Bool, characters: Int) {
        let enabled = isEnabled()
        lock.withLock { _ = submit(voice: voice, characters: characters, enabled: enabled) }
    }

    /// The local router (`.local`) or the agent takes the submitted request and finishes it with the returned id.
    public func takeSubmitted(_ route: Route) -> ID? {
        lock.withLock {
            guard let id = state.slots.removeValue(forKey: .submitted) else { return nil }
            state.live[id]?.route = route
            return id
        }
    }

    /// The local command now running, so work inside it (`noteCapture`, its `jpegEncode`) finds it.
    public func runsLocally(_ id: ID?) {
        lock.withLock { state.slots[.local] = id }
    }

    /// The agent accepted a request. One already running ends as steered.
    public func agentAccepted(voice: Bool, characters: Int) {
        let enabled = isEnabled()
        let steered = lock.withLock { () -> [String: Any]? in
            let previous = close(state.slots[.agent], .steered)
            let id = state.slots[.submitted] ?? submit(voice: voice, characters: characters, enabled: enabled)
            state.slots[.submitted] = nil
            state.slots[.agent] = id
            if let id { state.live[id]?.route = .llm }
            return previous
        }
        write(steered)
    }

    /// The request runs as an instant command (until a message goes to the model after all).
    public func agentRunsInstantly() {
        lock.withLock {
            guard let id = state.slots[.agent] else { return }
            state.live[id]?.route = .instant
        }
    }

    // MARK: Model turns

    /// A message went to the model. Labels and perception are those of the first one.
    public func sent(model: String, effort: String, perceptionMs: Int) {
        lock.withLock {
            guard let id = state.slots[.agent], let interaction = state.live[id] else { return }
            if interaction.marks[.send] == nil {
                state.live[id]?.route = .llm
                state.live[id]?.model = model
                state.live[id]?.effort = effort.isEmpty ? nil : effort
                state.live[id]?.numbers["perceptionMs"] = Double(perceptionMs)
            }
            record(.send, id)
        }
    }

    /// The turn's result arrived. Its numbers are kept for the first turn; later ones only add to the totals.
    public func turnEnded(_ result: TurnResult) {
        lock.withLock {
            guard let id = state.slots[.agent], state.live[id]?.turnSentAt != nil else { return }
            if state.live[id]?.turns == 0 {
                let values = ["durationMs": result.durationMs, "apiDurationMs": result.apiDurationMs,
                              "inputTokens": result.inputTokens, "outputTokens": result.outputTokens,
                              "cacheReadTokens": result.cacheReadTokens, "cacheCreationTokens": result.cacheCreationTokens]
                for (key, value) in values { state.live[id]?.numbers[key] = value.map(Double.init) }
            }
            record(.turnEnd, id)
        }
    }

    // MARK: The end

    /// Writes the interaction's line. Does nothing for one already finished.
    public func finish(_ id: ID?, _ outcome: Outcome) {
        write(lock.withLock { close(id, outcome) })
    }

    public func finishAgent(_ outcome: Outcome) {
        write(lock.withLock { close(state.slots[.agent], outcome) })
    }

    /// Waits for lines still being written.
    public func flush() { writer.sync {} }

    // MARK: With `lock` held

    private func create(_ mode: Mode) -> ID {
        state.nextID += 1
        let id = ID(number: state.nextID)
        state.live[id] = Interaction(mode: mode)
        return id
    }

    private func submit(voice: Bool, characters: Int, enabled: Bool) -> ID? {
        var id: ID?
        if voice, let delivering = state.delivering {
            id = delivering
            state.delivering = nil
        } else if enabled {
            id = create(voice ? .conversation : .text)
        }
        drop(state.slots[.submitted])
        state.slots[.submitted] = id
        if let id {
            state.live[id]?.numbers["textChars"] = Double(characters)
            record(.submitted, id)
        }
        return id
    }

    private func record(_ mark: Mark, _ id: ID, at time: UInt64? = nil) {
        guard var interaction = state.live[id] else { return }
        let time = time ?? now()
        switch mark {
        case .send:
            interaction.turnSentAt = time
            interaction.turnFirstTextAt = nil
        case .firstThinking where interaction.turns > 0:
            return
        case .firstText:
            guard interaction.turnFirstTextAt == nil else { return }
            interaction.turnFirstTextAt = time
            guard interaction.turns == 0 else {
                state.live[id] = interaction
                return
            }
        case .firstVisibleSay where interaction.marks[mark] == nil:
            if let text = interaction.turnFirstTextAt {
                interaction.numbers["firstTextToFirstVisibleSayMs"] = Self.ms(time &- text)
            }
        case .turnEnd:
            interaction.turns += 1
            if let sent = interaction.turnSentAt { interaction.allTurns += time &- sent }
        default:
            break
        }
        if interaction.marks[mark] == nil {
            interaction.marks[mark] = time
            for (index, interval) in Self.intervals.enumerated() {
                if interval.to == mark, let open = interaction.open.removeValue(forKey: index) {
                    signposter.endInterval(interval.name, open)
                } else if interval.from.contains(mark), interaction.marks[interval.to] == nil, interaction.open[index] == nil {
                    interaction.open[index] = signposter.beginInterval(interval.name, id: signposter.makeSignpostID())
                }
            }
        }
        state.live[id] = interaction
    }

    /// Forgets an interaction without a line.
    private func drop(_ id: ID?) { _ = remove(id) }

    private func remove(_ id: ID?) -> Interaction? {
        guard let id, let interaction = state.live.removeValue(forKey: id) else { return nil }
        state.slots = state.slots.filter { $0.value != id }
        for (index, open) in interaction.open { signposter.endInterval(Self.intervals[index].name, open) }
        return interaction
    }

    /// Forgets an interaction and returns its line.
    private func close(_ id: ID?, _ outcome: Outcome) -> [String: Any]? {
        guard let interaction = remove(id) else { return nil }
        let marks = interaction.marks
        var row: [String: Any] = ["kind": "interaction", "id": interaction.uuid, "mode": interaction.mode.rawValue,
                                  "outcome": outcome.rawValue]
        row["route"] = interaction.route?.rawValue
        row["model"] = interaction.model
        row["effort"] = interaction.effort
        row["transcript"] = interaction.transcript
        row["commitReason"] = interaction.commitReason

        var numbers = interaction.numbers
        func put(_ key: String, from: UInt64?, to: UInt64?) {
            if let from, let to, to >= from { numbers[key] = Self.ms(to - from) }
        }
        for (stage, elapsed) in interaction.stages { numbers["\(stage.rawValue)Ms"] = Self.ms(elapsed) }
        let began = marks[.hotkeyDown] ?? marks[.voiceStart]
        let inputEnd = marks[.hotkeyUp] ?? marks[.utteranceEnd] ?? marks[.submitted]
        put("holdElapsedMs", from: marks[.hotkeyDown], to: marks[.holdElapsed])
        put("micRunningMs", from: began, to: marks[.micRunning])
        put("audioFirstSampleMs", from: began, to: marks[.audioFirstSample])
        put("audioFirstBufferMs", from: began, to: marks[.audioFirstBuffer])
        put("hotkeyUpMs", from: marks[.hotkeyDown], to: marks[.hotkeyUp])
        put("transcriptReadyMs", from: inputEnd, to: marks[.transcriptReady])
        put("sendToFirstThinkingMs", from: marks[.send], to: marks[.firstThinking])
        put("sendToFirstTextMs", from: marks[.send], to: marks[.firstText])
        put("thinkingMs", from: marks[.firstThinking], to: marks[.firstText])
        put("turnMs", from: marks[.send], to: marks[.turnEnd])
        put("inputEndToFirstVisibleSayMs", from: inputEnd, to: marks[.firstVisibleSay])
        put("totalMs", from: inputEnd, to: now())
        if interaction.turns > 0 {
            numbers["turns"] = Double(interaction.turns)
            numbers["allTurnsMs"] = Self.ms(interaction.allTurns)
        }
        for (key, value) in numbers { row[key] = Self.number(value) }
        return row
    }

    // MARK: Writing

    private static func ms(_ nanos: UInt64) -> Double { Double(nanos) / 1_000_000 }

    /// Two decimals, written as such ("0.25", not "0.25000000000000001").
    private static func number(_ value: Double) -> NSDecimalNumber {
        NSDecimalNumber(string: String(format: "%.2f", value), locale: Locale(identifier: "en_US_POSIX"))
    }

    private func write(_ fields: [String: Any]?) {
        guard var row = fields else { return }
        row["v"] = 1
        row["version"] = version
        row["ts"] = Date.ISO8601FormatStyle(includingFractionalSeconds: true).format(Date())
        guard var line = try? JSONSerialization.data(withJSONObject: row, options: [.sortedKeys, .withoutEscapingSlashes])
        else { return }
        line.append(0x0A)
        let data = line
        writer.async { [file, maxBytes] in Self.append(data, to: file, maxBytes: maxBytes) }
    }

    /// Appends one line. A file that would pass `maxBytes` becomes `<name>.1.<ext>`, replacing the one before it.
    private static func append(_ line: Data, to file: URL, maxBytes: Int) {
        let files = FileManager.default
        try? files.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let size = (try? files.attributesOfItem(atPath: file.path))?[.size] as? Int, size + line.count > maxBytes {
            let old = file.deletingPathExtension().appendingPathExtension("1").appendingPathExtension(file.pathExtension)
            try? files.removeItem(at: old)
            try? files.moveItem(at: file, to: old)
        }
        let descriptor = open(file.path, O_WRONLY | O_APPEND | O_CREAT, 0o600)
        guard descriptor >= 0 else { return }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        try? handle.write(contentsOf: line)
        try? handle.close()
    }
}

// MARK: - Shorthand for the app's one trace

extension PerfTrace {
    /// `PerfTrace.mark(.audioFirstBuffer)`
    public static func mark(_ mark: Mark, in id: ID? = nil) { shared.mark(mark, in: id) }
    /// `let span = PerfTrace.begin(.jpegEncode); defer { PerfTrace.end(span) }`
    public static func begin(_ stage: Stage, slot: Slot? = nil, in id: ID? = nil) -> Span? {
        shared.begin(stage, slot: slot, in: id)
    }
    public static func end(_ span: Span?) { shared.end(span) }
}
