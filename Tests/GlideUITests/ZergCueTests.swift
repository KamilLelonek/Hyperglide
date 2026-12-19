import XCTest
@testable import Glide

@MainActor
final class ZergCueTests: XCTestCase {
    private final class MockCueAudioSink: ZergCueAudioSink {
        private(set) var playedPayloads: [Data] = []
        private(set) var stopCount = 0

        func play(_ wavData: Data) {
            playedPayloads.append(wavData)
        }

        func stop() {
            stopCount += 1
        }
    }

    func testDurationsStayWithin80To140Milliseconds() {
        for event in [ZergCue.Event.start, .end] {
            let samples = ZergCue.samples(for: event)
            let durationMs = Double(samples.count) / ZergCue.sampleRate * 1_000.0
            XCTAssertGreaterThanOrEqual(durationMs, 80.0, "Duration too short for \(event)")
            XCTAssertLessThanOrEqual(durationMs, 140.0, "Duration too long for \(event)")
        }
    }

    func testEnvelopeHasSmoothAttackAndReleaseWithoutClicks() {
        for event in [ZergCue.Event.start, .end] {
            let samples = ZergCue.samples(for: event)
            XCTAssertFalse(samples.isEmpty)
            XCTAssertLessThan(abs(samples.first ?? 1), 0.0005, "Start should fade in from ~0")
            XCTAssertLessThan(abs(samples.last ?? 1), 0.0005, "End should fade out to ~0")

            let attackCount = Int(0.004 * ZergCue.sampleRate)
            let releaseCount = Int(0.008 * ZergCue.sampleRate)
            let midStart = samples.count / 4
            let midEnd = (samples.count * 3) / 4

            let attackRMS = rms(Array(samples.prefix(attackCount)))
            let releaseRMS = rms(Array(samples.suffix(releaseCount)))
            let midRMS = rms(Array(samples[midStart..<midEnd]))

            XCTAssertGreaterThan(midRMS, 0.02)
            XCTAssertLessThan(attackRMS, midRMS * 0.35, "Attack should ramp gently for \(event)")
            XCTAssertLessThan(releaseRMS, midRMS * 0.35, "Release should decay gently for \(event)")

            let maxStep = zip(samples, samples.dropFirst()).map { abs($0 - $1) }.max() ?? 0
            XCTAssertLessThan(maxStep, 0.03, "Unexpected sample discontinuity in \(event)")
        }
    }

    func testLowVolumeHeadroomAndNoClipping() {
        for event in [ZergCue.Event.start, .end] {
            let samples = ZergCue.samples(for: event)
            XCTAssertTrue(samples.allSatisfy(\.isFinite))
            let peak = samples.map { abs($0) }.max() ?? 0
            let level = rms(samples)
            XCTAssertGreaterThan(level, 0.02, "Cue should remain clearly audible")
            XCTAssertLessThanOrEqual(peak, 0.25, "Cue should stay subtle and well below clipping")
        }
    }

    func testStartAndEndAreDistinctRisingAndFallingMotifs() {
        let start = ZergCue.samples(for: .start)
        let end = ZergCue.samples(for: .end)
        XCTAssertNotEqual(start, end)

        let startFirstHz = estimatedFrequency(in: slice(start, from: 0.08, to: 0.38))
        let startSecondHz = estimatedFrequency(in: slice(start, from: 0.50, to: 0.85))
        XCTAssertGreaterThan(startSecondHz, startFirstHz + 150, "Start cue should step up in pitch")

        let endFirstHz = estimatedFrequency(in: slice(end, from: 0.08, to: 0.38))
        let endSecondHz = estimatedFrequency(in: slice(end, from: 0.50, to: 0.85))
        XCTAssertLessThan(endSecondHz + 120, endFirstHz, "End cue should step down in pitch")
    }

    func testPCM16WAVEncodingHandlesHeadersAndBoundaryValues() {
        let wav = ZergCue.encodePCM16WAV(
            samples: [-2.0, -1.0, 0.0, 1.0, 2.0, .nan, .infinity, -.infinity],
            sampleRate: 48_000
        )
        XCTAssertEqual(wav.count, 44 + 8 * 2)
        XCTAssertEqual(String(decoding: wav[0..<4], as: UTF8.self), "RIFF")
        XCTAssertEqual(String(decoding: wav[8..<12], as: UTF8.self), "WAVE")
        XCTAssertEqual(String(decoding: wav[12..<16], as: UTF8.self), "fmt ")
        XCTAssertEqual(String(decoding: wav[36..<40], as: UTF8.self), "data")

        let pcm = int16Samples(fromWAV: wav)
        XCTAssertEqual(pcm, [-Int16.max, -Int16.max, 0, Int16.max, Int16.max, 0, 0, 0])
    }

    func testPreviewWAVMatchesProductionStartPauseAndEndSamples() {
        let startWAV = ZergCue.wavData(for: .start)
        let endWAV = ZergCue.wavData(for: .end)
        let previewWAV = ZergCue.previewWAVData(pauseSeconds: 0.7)

        let startPCM = int16Samples(fromWAV: startWAV)
        let endPCM = int16Samples(fromWAV: endWAV)
        let previewPCM = int16Samples(fromWAV: previewWAV)
        let expectedPauseCount = Int((0.7 * ZergCue.sampleRate).rounded())

        XCTAssertEqual(previewPCM.count, startPCM.count + expectedPauseCount + endPCM.count)
        XCTAssertEqual(Array(previewPCM.prefix(startPCM.count)), startPCM)
        XCTAssertTrue(previewPCM[startPCM.count..<(startPCM.count + expectedPauseCount)].allSatisfy { $0 == 0 })
        XCTAssertEqual(Array(previewPCM.suffix(endPCM.count)), endPCM)

        // Boundary pauses should not crash and clamp at 0.
        let zeroPause = ZergCue.previewWAVData(pauseSeconds: -1)
        let nanPause = ZergCue.previewWAVData(pauseSeconds: .nan)
        XCTAssertEqual(zeroPause.count, 44 + (startPCM.count + endPCM.count) * 2)
        XCTAssertEqual(nanPause, zeroPause)
    }

    func testZergCuePlayAndStopDelegateToInjectedSinkWithoutAudioPlayback() {
        let sink = MockCueAudioSink()
        let cue = ZergCue(sink: sink)

        cue.play(.start)
        cue.play(.end)
        cue.stop()
        cue.stop()

        XCTAssertEqual(sink.playedPayloads.count, 2)
        XCTAssertEqual(sink.playedPayloads[0], ZergCue.wavData(for: .start))
        XCTAssertEqual(sink.playedPayloads[1], ZergCue.wavData(for: .end))
        XCTAssertEqual(sink.stopCount, 2)
    }

    // MARK: - Helpers

    private func rms(_ samples: [Float]) -> Double {
        guard !samples.isEmpty else { return 0 }
        let sum = samples.reduce(0.0) { $0 + Double($1) * Double($1) }
        return sqrt(sum / Double(samples.count))
    }

    private func slice(_ samples: [Float], from startRatio: Double, to endRatio: Double) -> [Float] {
        let lo = max(0, Int(Double(samples.count) * startRatio))
        let hi = min(samples.count, Int(Double(samples.count) * endRatio))
        return Array(samples[lo..<hi])
    }

    private func estimatedFrequency(in samples: [Float]) -> Double {
        guard samples.count > 2 else { return 0 }
        var upwardCrossings = 0
        for index in 1..<samples.count where samples[index - 1] <= 0 && samples[index] > 0 {
            upwardCrossings += 1
        }
        let durationSeconds = Double(samples.count) / ZergCue.sampleRate
        return Double(upwardCrossings) / durationSeconds
    }

    private func int16Samples(fromWAV wav: Data) -> [Int16] {
        let payload = wav.dropFirst(44)
        return stride(from: payload.startIndex, to: payload.endIndex, by: 2).map { index in
            let lo = UInt16(payload[index])
            let hi = UInt16(payload[index + 1]) << 8
            return Int16(bitPattern: lo | hi)
        }
    }
}
