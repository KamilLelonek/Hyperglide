import AVFoundation
import XCTest
@testable import Glide

/// The voice-activity signal behind automatic silence, and the recorder's early reading.
@MainActor
final class SpeechActivityTests: XCTestCase {
    private func buffer(_ level: Float, frames: Int, rate: Double, random: inout SystemRandomNumberGenerator) throws -> AVAudioPCMBuffer {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)))
        buffer.frameLength = AVAudioFrameCount(frames)
        for i in 0..<frames { buffer.floatChannelData![0][i] = level * 1.732 * Float.random(in: -1...1, using: &random) }
        return buffer
    }

    /// 2205 frames at 22.05 kHz are two 50 ms windows and one frame. That frame alone, often near zero, must not
    /// pass for a quiet room: every later window of noise would then count as a voice.
    func testALeftoverFrameDoesNotResetTheNoiseFloor() throws {
        var random = SystemRandomNumberGenerator()
        for (frames, rate) in [(2205, 22_050.0), (4800, 48_000), (4410, 44_100), (4801, 48_000), (1024, 48_000)] {
            let sink = SpeechAudioSink(recorder: nil, levelHandler: { _ in })
            for _ in 0..<60 { sink.consume(try buffer(0.02, frames: frames, rate: rate, random: &random)) }
            XCTAssertEqual(sink.activity.voicedWindows, 0, "\(frames) frames at \(rate) Hz: steady noise is not a voice")
            for _ in 0..<6 { sink.consume(try buffer(0.3, frames: frames, rate: rate, random: &random)) }
            XCTAssertEqual(sink.activity.silence, 0)
            for _ in 0..<60 { sink.consume(try buffer(0.02, frames: frames, rate: rate, random: &random)) }
            XCTAssertEqual(sink.activity.silence, 60 * Double(frames) / rate, accuracy: 0.004, "\(frames) at \(rate)")
        }
    }

    func testSilenceIsCountedInAudioNotByTheClock() throws {
        var random = SystemRandomNumberGenerator()
        let sink = SpeechAudioSink(recorder: nil, now: { 5 }, levelHandler: { _ in }) // The clock stands still.
        sink.consume(try buffer(0.001, frames: 1600, rate: 16_000, random: &random))
        XCTAssertEqual(sink.activity.silence, .infinity, "no voice yet: not a silence after speech")
        sink.consume(try buffer(0.3, frames: 1600, rate: 16_000, random: &random))
        for _ in 0..<3 { sink.consume(try buffer(0.001, frames: 1600, rate: 16_000, random: &random)) }
        XCTAssertEqual(sink.activity.silence, 0.3, accuracy: 0.001)
        XCTAssertEqual(sink.activity.voicedSeconds, 0.1, accuracy: 0.001)
    }

    /// The voice came back between the decision to send and the send itself.
    func testAVoiceAfterTheEarlyReadingBelongsToTheNextUtterance() throws {
        var random = SystemRandomNumberGenerator()
        let recorder = UtteranceRecorder()
        func record(_ seconds: Double, voiced: Bool) throws {
            for _ in 0..<Int((seconds * 10).rounded()) {
                recorder.record(try buffer(voiced ? 0.3 : 0, frames: 1_600, rate: 16_000, random: &random),
                                voicedFrameOffsets: voiced ? [0] : [])
            }
        }
        try record(1, voiced: true)
        try record(0.3, voiced: false)
        XCTAssertEqual(try XCTUnwrap(recorder.peekUtterance()).count, 20_800)
        XCTAssertEqual(try XCTUnwrap(recorder.peekUtterance()).count, 20_800, "reading doesn't end the utterance")
        try record(0.3, voiced: false)
        try record(0.2, voiced: true)
        recorder.endUtteranceAtPeek()
        try record(0.5, voiced: true)
        let next = try XCTUnwrap(recorder.takeUtterance())
        XCTAssertEqual(next.count, 16_000, "0.3 s of quiet and both stretches of voice, nothing of the first utterance")
        XCTAssertLessThan(next.prefix(4_800).map(abs).max() ?? 1, 0.001)
    }

    /// Revoked consent: once `setConsumer` returns, the old recognizer gets nothing more, not even a buffer the tap
    /// had already taken in, and that buffer does not go to the next recognizer instead. After `close`, nobody.
    /// The tap is held in the sink's clock, which it reads before the levels are worked out and the buffer handed on.
    func testAReplacedConsumerGetsNothingOnceTheSwitchReturns() throws {
        var random = SystemRandomNumberGenerator()
        let log = DeliveryLog()
        let limit: TimeInterval = 5
        let entered = DispatchSemaphore(value: 0), gate = DispatchSemaphore(value: 0)
        let switching = DispatchSemaphore(value: 0), switched = DispatchSemaphore(value: 0)
        let consumed = DispatchSemaphore(value: 0)
        defer { gate.signal() } // Whatever fails, the tap is let go.
        let sink = SpeechAudioSink(recorder: nil, now: {
            if log.isFirstClockRead() {
                entered.signal()
                _ = gate.wait(timeout: .now() + limit)
            }
            return 0
        }, levelHandler: { _ in })
        sink.setConsumer { _ in log.append("old") }
        nonisolated(unsafe) let first = try buffer(0.3, frames: 1_600, rate: 16_000, random: &random)
        DispatchQueue.global().async {
            sink.consume(first)
            consumed.signal()
        }
        guard entered.wait(timeout: .now() + limit) == .success else {
            return XCTFail("the tap never took the buffer in")
        }
        DispatchQueue.global().async {
            switching.signal()
            sink.setConsumer { _ in log.append("new") }
            log.append("switched")
            switched.signal()
        }
        guard switching.wait(timeout: .now() + limit) == .success else {
            return XCTFail("the switch never started")
        }
        // A signal that must not come while the tap holds the buffer.
        let early = switched.wait(timeout: .now() + 0.2)
        XCTAssertEqual(early, .timedOut, "the switch waits for the buffer the tap took in")
        gate.signal()
        if early == .timedOut {
            XCTAssertEqual(switched.wait(timeout: .now() + limit), .success, "the switch ends once the buffer is handed on")
        }
        XCTAssertEqual(consumed.wait(timeout: .now() + limit), .success, "the tap finished")
        XCTAssertEqual(log.entries, ["old", "switched"], "the buffer taken in stays with the old consumer")

        sink.consume(try buffer(0.3, frames: 1_600, rate: 16_000, random: &random))
        sink.close()
        sink.consume(try buffer(0.3, frames: 1_600, rate: 16_000, random: &random))
        XCTAssertEqual(log.entries, ["old", "switched", "new"], "one buffer for the new one, none after close")
    }
}

private final class DeliveryLog: @unchecked Sendable {
    private let lock = NSLock()
    private var _entries: [String] = []
    private var clockReads = 0
    var entries: [String] { lock.withLock { _entries } }
    func append(_ entry: String) { lock.withLock { _entries.append(entry) } }
    func isFirstClockRead() -> Bool { lock.withLock { clockReads += 1; return clockReads == 1 } }
}
