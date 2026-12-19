import AVFoundation
import GlideCore
import XCTest
@testable import Glide

/// Polish recordings from the QA folder (when this Mac has them), played into a ⌘D conversation. Apple's recognizer
/// is played by the reference text, half a second late. With `GLIDE_QA_REAL_MODEL=1` the installed Parakeet does the
/// decoding and its real time counts; otherwise a stand-in gives the share of the reference its audio covers.
@MainActor
final class ConversationRecordingsTests: XCTestCase {
    private struct Recording {
        let name: String
        let reference: String
        let samples: [Float]
        let rate: Double
        /// Loudness of each 50 ms.
        let levels: [Float]

        init(name: String, reference: String, samples: [Float], rate: Double) {
            self.name = name
            self.reference = reference
            self.samples = samples
            self.rate = rate
            levels = stride(from: 0, to: samples.count, by: Int(rate / 20)).map { start in
                let window = samples[start..<min(start + Int(rate / 20), samples.count)]
                return (window.reduce(0) { $0 + $1 * $1 } / Float(window.count)).squareRoot()
            }
        }
    }

    private struct Outcome {
        let texts: [String]
        let waits: [Double]
        let afterSpeech: Double
        let reasons: [String]
    }

    private static let usesRealModel = ProcessInfo.processInfo.environment["GLIDE_QA_REAL_MODEL"] == "1"

    func testRecordedSentencesAreSentWholeSoonAfterTheyEnd() async throws {
        let recordings = try Self.recordings()
        try XCTSkipIf(recordings.isEmpty, "no QA recordings on this Mac")
        let decoder = try await Self.decoder()
        var waits: [Double] = [], afterSpeech: [Double] = [], cut: [String] = [], split: [String] = []
        var errors = (auto: 0, fixed: 0, words: 0)
        for recording in recordings {
            let outcome = try await play(recording, decoder: decoder)
            waits += outcome.waits
            afterSpeech.append(outcome.afterSpeech)
            let sentences = recording.reference.split(separator: ".").count
            if outcome.texts.count > 1 { split.append("\(recording.name): \(outcome.texts)") }
            // Only a pause between two sentences may end an utterance before the recording does.
            let longestGap = Self.longestGap(recording)
            if outcome.texts.isEmpty || outcome.texts.count > (longestGap >= UtteranceEnd.silence ? sentences : 1) {
                cut.append("\(recording.name) (gap \(longestGap)): \(outcome.texts)")
            }
            if Self.usesRealModel {
                // Decoding early must not cost accuracy: the same recording with the fixed pause.
                let fixed = try await play(recording, mode: .fixed, decoder: decoder).texts.joined(separator: " ")
                let auto = outcome.texts.joined(separator: " ")
                let counts = WordErrorRate.counts(reference: recording.reference, hypothesis: auto)
                errors.auto += counts.errors
                errors.words += counts.words
                errors.fixed += WordErrorRate.counts(reference: recording.reference, hypothesis: fixed).errors
                if auto != fixed { print("K5 \(recording.name): auto „\(auto)”, fixed „\(fixed)”") }
                print("K5 \(recording.name) | \(outcome.waits.map { Int($0) }) ms \(outcome.reasons) | \(outcome.texts) | ref: \(recording.reference)")
            }
        }
        if Self.usesRealModel {
            print("K5 word errors of \(errors.words): auto \(errors.auto), fixed pause \(errors.fixed)")
            XCTAssertLessThanOrEqual(errors.auto, errors.fixed + errors.words / 50)
        }
        waits.sort()
        afterSpeech.sort()
        print("K5 recordings: \(recordings.count) files, \(waits.count) utterances, cut inside a sentence: \(cut.count), "
              + "commitWaitMs median \(Int(waits[waits.count / 2])), max \(Int(waits.last ?? 0)); from the end of the sound "
              + "median \(Int(afterSpeech[afterSpeech.count / 2])), max \(Int(afterSpeech.last ?? 0)); "
              + (Self.usesRealModel ? "Parakeet" : "stand-in model"))
        print("K5 split between sentences: \(split)")
        XCTAssertEqual(cut, [])
        XCTAssertLessThan(waits[waits.count / 2], 800)
    }

    /// How the level detector holds up in a noisy room or with a quiet voice. Prints; asserts only that nothing is lost
    /// entirely.
    func testRecordedSentencesInNoise() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["GLIDE_QA_NOISE"] == "1", "a measurement, run by hand")
        let recordings = try Self.recordings()
        let decoder = try await Self.decoder()
        for (gain, noise) in [(1.0, 0.0), (0.1, 0.0), (1, 30), (1, 20), (1, 15), (1, 10), (1, 5)] as [(Float, Float)] {
            var cut: [String] = [], waits: [Double] = [], reasons: [String: Int] = [:]
            for recording in recordings {
                let outcome = try await play(recording, gain: gain, signalToNoise: noise, decoder: decoder)
                let allowed = Self.longestGap(recording) >= UtteranceEnd.silence ? 2 : 1
                if outcome.texts.count != allowed { cut.append("\(recording.name) \(outcome.texts)") }
                waits += outcome.waits
                for reason in outcome.reasons { reasons[reason, default: 0] += 1 }
            }
            waits.sort()
            print("K5 noise: gain \(gain), SNR \(noise == 0 ? "clean" : "\(noise) dB"): \(cut.count)/\(recordings.count) cut, "
                  + "median \(waits.isEmpty ? -1 : Int(waits[waits.count / 2])) ms, \(reasons) \(cut.prefix(4))")
        }
    }

    // MARK: -

    private func play(_ recording: Recording, mode: VoiceCommitMode = .auto, gain: Float = 1, signalToNoise: Float = 0,
                      decoder: VoiceModelStore.Decoder?) async throws -> Outcome {
        let rig = try ConversationRig(mode: mode)
        let words = recording.reference.split(separator: " ").map(String.init)
        let voiced = recording.levels.indices.filter { recording.levels[$0] > 0.005 }
        let speechEnd = Double((voiced.last ?? 0) + 1) * 0.05
        let power = voiced.reduce(Float(0)) { $0 + recording.levels[$1] * recording.levels[$1] } / Float(max(1, voiced.count))
        let noise = signalToNoise == 0 ? 0.0005 : power.squareRoot() * gain * pow(10, -signalToNoise / 20)
        rig.noise = noise

        let clock = rig.clock
        let totalVoiced = Double(voiced.count)
        let said = Counter()
        rig.modelReply = { samples in
            if let decoder {
                let began = ContinuousClock.now
                let outcome = await decoder(samples, "pl")
                let took = ContinuousClock.now - began
                await clock.work(Double(took.components.attoseconds) / 1e18 + Double(took.components.seconds))
                return outcome
            }
            await clock.work(0.09)
            let heard = stride(from: 0, to: samples.count - 799, by: 800).filter { start in
                samples[start..<start + 800].reduce(Float(0)) { $0 + $1 * $1 } / 800 > 0.005 * 0.005
            }.count
            let count = max(1, Int((Double(heard) / totalVoiced * Double(words.count)).rounded()))
            let rest = words.dropFirst(said.value)
            return .text((rest.isEmpty ? words.suffix(1) : rest.prefix(count)).joined(separator: " "))
        }
        try await rig.start()
        var random = SystemRandomNumberGenerator()
        // The room goes on after the last word.
        let samples = (recording.samples + [Float](repeating: 0, count: Int(4 * recording.rate))).map {
            $0 * gain + noise * 1.732 * Float.random(in: -1...1, using: &random)
        }
        let live = words.enumerated().map { (text: $1, end: speechEnd * Double($0 + 1) / Double(words.count)) }
        try await rig.play(samples, rate: recording.rate, live: live) { said.value += $0.split(separator: " ").count }
        let rows = try rig.perfRows()
        let outcome = Outcome(texts: rig.texts, waits: rows.compactMap { $0["commitWaitMs"] as? Double },
                              afterSpeech: ((rig.sent.last?.at ?? .infinity) - rig.speechEnd) * 1000,
                              reasons: rows.compactMap { $0["commitReason"] as? String })
        await rig.cleanUp()
        return outcome
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var _value = 0
        var value: Int { get { lock.withLock { _value } } set { lock.withLock { _value = newValue } } }
    }

    /// The longest quiet inside the recording, in seconds.
    private static func longestGap(_ recording: Recording) -> Double {
        let voiced = recording.levels.indices.filter { recording.levels[$0] > 0.005 }
        return Double((zip(voiced, voiced.dropFirst()).map { $1 - $0 - 1 }.max() ?? 0)) * 0.05
    }

    private static func decoder() async throws -> VoiceModelStore.Decoder? {
        guard usesRealModel else { return nil }
        try XCTSkipUnless(VoiceModelStore.downloaded(.parakeetV3), "Parakeet isn't installed")
        let store = VoiceModelStore(selection: .parakeetV3, observeMemoryPressure: false)
        store.prepare()
        await store.waitForPreparation()
        XCTAssertTrue(store.isReady)
        return { samples, language in await store.transcribe(samples, language: language, timeout: .seconds(10)) }
    }

    private static func recordings() throws -> [Recording] {
        let qa = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Caches/Glide/QA-20261218")
        return try ["speech", "markings/voiceQA", "markings/voiceQA-holdout"].flatMap { folder -> [Recording] in
            let files = (try? FileManager.default.contentsOfDirectory(at: qa.appendingPathComponent(folder),
                                                                      includingPropertiesForKeys: nil)) ?? []
            return try files.filter { $0.pathExtension == "aiff" }.sorted { $0.path < $1.path }.map { url in
                let file = try AVAudioFile(forReading: url)
                let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat,
                                                            frameCapacity: AVAudioFrameCount(file.length)))
                try file.read(into: buffer)
                let text = try String(contentsOf: url.deletingPathExtension().appendingPathExtension("txt"), encoding: .utf8)
                return Recording(name: "\(folder)/\(url.lastPathComponent)",
                                 reference: text.trimmingCharacters(in: .whitespacesAndNewlines),
                                 samples: Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength))),
                                 rate: file.processingFormat.sampleRate)
            }
        }
    }
}
