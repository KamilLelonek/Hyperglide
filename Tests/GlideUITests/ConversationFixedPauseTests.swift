import AVFoundation
import GlideCore
import XCTest
@testable import Glide

/// ⌘D with "Stała pauza": the timing people had before automatic silence, in real time. These tests were first run
/// against the code without automatic silence (0.3.2) and must keep passing unchanged.
@MainActor
final class ConversationFixedPauseTests: XCTestCase {
    private var suite = ""
    private var speech: SpeechListener!
    private var recognizer: ConversationRecognizer!
    private var microphone: ConversationMicrophone!
    private var heard: [(text: String, at: TimeInterval)] = []
    /// When each text of `play` really reached the listener (a busy machine plays late).
    private var recognized: [TimeInterval] = []
    /// The listener's waits that ended later than it asked for.
    private var oversleeps: [(began: TimeInterval, late: TimeInterval)] = []

    override func setUp() async throws {
        suite = "app.glide.tests.fixed-pause-\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.set("fixed", forKey: "voiceCommitMode")
        defaults.set(1.5, forKey: "voiceCommitPause")
        let settings = AppSettings(defaults: defaults)
        settings.voiceLocale = "pl-PL"
        settings.voiceAccuracy = .parakeetV3
        let store = VoiceModelStore(selection: .parakeetV3, root: FileManager.default.temporaryDirectory,
                                    decoder: { _, _ in .text("Otwórz Safari.") }, observeMemoryPressure: false)
        recognizer = ConversationRecognizer()
        let recognizer = recognizer!
        let opened = ConversationMicrophone.Box()
        speech = SpeechListener(settings: settings, voiceModel: store, environment: SpeechEnvironment(
            requestSpeechRecognition: { .authorized }, requestMicrophone: { .authorized }, microphoneAllowed: { true },
            openMicrophone: { _, sink, _ in opened.open(sink) },
            makeRecognizer: { _ in recognizer },
            makeRecorder: { UtteranceRecorder() },
            perf: PerfTrace(file: FileManager.default.temporaryDirectory.appendingPathComponent(suite), isEnabled: { false }),
            sleep: { [weak self] seconds in
                let began = ProcessInfo.processInfo.systemUptime
                try? await Task.sleep(for: .seconds(seconds))
                let late = ProcessInfo.processInfo.systemUptime - began - seconds
                if late > 0 { self?.oversleeps.append((began, late)) }
            }))
        speech.onUtterance = { [weak self] in self?.heard.append(($0, ProcessInfo.processInfo.systemUptime)) }
        try await speech.start(mode: .continuous)
        microphone = try XCTUnwrap(opened.microphone)
    }

    override func tearDown() async throws {
        speech.stop()
        UserDefaults.standard.removePersistentDomain(forName: suite)
    }

    /// Feeds 100 ms buffers in real time: voice for `voiced` seconds, then quiet.
    private func play(voiced: Double, total: Double, text: [(at: Double, words: String)]) async throws -> [Double] {
        let began = ProcessInfo.processInfo.systemUptime
        var pending = text[...]
        microphone.feed([Float](repeating: 0.001, count: 1_600))
        for index in 0..<Int((total * 10).rounded()) {
            let time = Double(index) / 10
            while let next = pending.first, next.at <= time + 0.001 {
                recognized.append(ProcessInfo.processInfo.systemUptime)
                recognizer.onText?(next.words)
                pending.removeFirst()
            }
            microphone.feed(time < voiced ? ConversationMicrophone.tone(0.1) : [Float](repeating: 0.001, count: 1_600))
            let wait = began + time + 0.1 - ProcessInfo.processInfo.systemUptime
            if wait > 0 { try await Task.sleep(for: .seconds(wait)) }
        }
        return heard.map { $0.at - began }
    }

    func testTheUtteranceIsSentOneAndAHalfSecondsAfterTheLastNewWord() async throws {
        let times = try await play(voiced: 0.8, total: 3.5, text: [
            (0.5, "otwórz"), (1.0, "otwórz safari"), (1.6, "Otwórz Safari."), // Punctuation is not a new word.
        ])
        XCTAssertEqual(heard.map(\.text), ["Otwórz Safari."])
        // From when "safari" really arrived, less only what the system's timer overslept.
        let sent = try XCTUnwrap(heard.first).at
        let lastNewWord = recognized[1]
        let overslept = oversleeps.filter { $0.began >= lastNewWord && $0.began < sent }.map(\.late).reduce(0, +)
        XCTAssertEqual(sent - lastNewWord - overslept, 1.5, accuracy: 0.25)
        print("K5 fixed pause, after the last word:", times.map { String(format: "%.2f", $0) })
    }

    func testAVoiceWithoutNewWordsHoldsTheUtteranceUntilItIsQuiet() async throws {
        let times = try await play(voiced: 2.2, total: 3.5, text: [(0.5, "otwórz safari")])
        XCTAssertEqual(heard.count, 1)
        // The pause is over at 2.0; the last voiced buffer comes at 2.1 and counts for 0.25 s.
        XCTAssertEqual(try XCTUnwrap(times.first), 2.4, accuracy: 0.25)
        print("K5 fixed pause, held by a voice:", times.map { String(format: "%.2f", $0) })
    }

    func testSteadyNoiseHoldsTheUtteranceForALimitedTime() async throws {
        let times = try await play(voiced: 9, total: 4, text: [(0.5, "otwórz safari")])
        XCTAssertEqual(heard.count, 1)
        XCTAssertEqual(try XCTUnwrap(times.first), 3.2, accuracy: 0.25)
        print("K5 fixed pause, held by noise:", times.map { String(format: "%.2f", $0) })
    }
}

// MARK: - Stand-ins shared by the conversation tests

@MainActor
final class ConversationRecognizer: LiveSpeechEngine {
    var onText: ((String) -> Void)?
    var onFailure: ((String) -> Void)?
    private(set) var utterancesStarted = 0
    func attach(_ sink: SpeechAudioSink) {}
    func startNextUtterance() { utterancesStarted += 1 }
    func end() {}
}

final class ConversationMicrophone: OpenMicrophone, @unchecked Sendable {
    /// Holds the microphone the listener opened last.
    final class Box: @unchecked Sendable {
        private let lock = NSLock()
        private var _microphone: ConversationMicrophone?
        var microphone: ConversationMicrophone? { lock.withLock { _microphone } }
        func open(_ sink: SpeechAudioSink) -> ConversationMicrophone {
            let microphone = ConversationMicrophone(sink)
            lock.withLock { _microphone = microphone }
            return microphone
        }
    }

    private let sink: SpeechAudioSink
    private init(_ sink: SpeechAudioSink) { self.sink = sink }
    var isRunning: Bool { true }
    var notificationSource: AnyObject { self }
    func close() {}

    /// One buffer.
    func feed(_ samples: [Float], rate: Double = 16_000) {
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(max(1, samples.count)))!
        buffer.frameLength = AVAudioFrameCount(samples.count)
        for (i, sample) in samples.enumerated() { buffer.floatChannelData![0][i] = sample }
        sink.consume(buffer)
    }

    static func tone(_ seconds: Double, rate: Double = 16_000) -> [Float] {
        (0..<Int(seconds * rate)).map { Float(0.3 * sin(2 * .pi * 220 * Double($0) / rate)) }
    }
}
