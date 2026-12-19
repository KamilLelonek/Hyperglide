import Foundation

/// What ends an utterance of a conversation (⌘D).
public enum VoiceCommitMode: String, CaseIterable, Identifiable, Sendable {
    /// Real quiet at the microphone (`UtteranceEnd`). Needs a ready local model; without one, or when a noisy room
    /// is never quiet, the fixed pause does it.
    case auto
    /// No new words from Apple's recognizer for a set time.
    case fixed

    public var id: String { rawValue }
}

/// How long the microphone has to be quiet before an utterance counts as finished (`VoiceCommitMode.auto`).
/// All times are seconds of quiet audio since the last voiced window.
public enum UtteranceEnd {
    /// The local model starts on what was said so far, hoping that was all of it.
    public static let decodeAfter: TimeInterval = 0.3
    public static let silence: TimeInterval = 0.6
    /// For words that stop in the middle of a sentence (`openEndings`).
    public static let unfinishedSilence: TimeInterval = 1.2
    /// Less voice than this is a click or a cough, not something that can end.
    public static let shortestSpeech: TimeInterval = 0.15

    /// Nobody ends a sentence with these words: more is coming. Add lowercase words here.
    public static let openEndings: Set<String> = ["i", "ale", "że", "oraz", "albo", "bo", "w", "na", "do", "z"]

    /// Why an utterance was sent when it was (`commitReason` in the latency log).
    public enum Reason: String, Sendable {
        case silence, fixedPause, conjunction
    }

    public static func looksUnfinished(_ text: String) -> Bool {
        TranscriptWords.split(text).last.map(openEndings.contains) ?? false
    }

    /// The quiet needed after these words.
    /// - Parameters:
    ///   - live: Apple's words so far. They lag behind the audio.
    ///   - decoded: The local model's text of all audio so far, when there is one. It decides, unless Apple heard
    ///     at least as many words: then the model may have dropped a dangling one.
    public static func required(live: String, decoded: String? = nil) -> (silence: TimeInterval, reason: Reason) {
        let liveCounts = decoded.map { TranscriptWords.split(live).count >= TranscriptWords.split($0).count } ?? true
        let unfinished = decoded.map(looksUnfinished) == true || (liveCounts && looksUnfinished(live))
        return unfinished ? (unfinishedSilence, .conjunction) : (silence, .silence)
    }
}
