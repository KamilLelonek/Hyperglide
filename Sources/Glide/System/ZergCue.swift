import AVFoundation
import Foundation

/// Subtle in-memory synthesized push-to-talk audio cues (mic open / mic close).
///
/// Synthesizes warm two-note motifs directly in memory without bundled audio files,
/// external services, or modifying system volume.
@MainActor
final class ZergCue {
    enum Event: Sendable, Equatable {
        case start
        case end
    }

    private let sink: any ZergCueAudioSink

    convenience init() {
        self.init(sink: LiveZergCueAudioSink())
    }

    init(sink: any ZergCueAudioSink) {
        self.sink = sink
    }

    func play(_ event: Event) {
        sink.play(Self.wavData(for: event))
    }

    func stop() {
        sink.stop()
    }
}

// MARK: - Audio Sink

@MainActor
protocol ZergCueAudioSink: AnyObject {
    func play(_ wavData: Data)
    func stop()
}

@MainActor
private final class LiveZergCueAudioSink: ZergCueAudioSink {
    private var player: AVAudioPlayer?

    func play(_ wavData: Data) {
        stop()
        guard let next = try? AVAudioPlayer(data: wavData) else { return }
        next.prepareToPlay()
        next.play()
        player = next
    }

    func stop() {
        player?.stop()
        player = nil
    }
}

// MARK: - Pure In-Memory Synthesis

extension ZergCue {
    nonisolated static let sampleRate: Double = 48_000
    nonisolated static let startDuration: Double = 0.110
    nonisolated static let endDuration: Double = 0.120
    nonisolated static let defaultPreviewPauseSeconds: Double = 0.7

    private struct ToneSegment {
        let startTime: Double
        let duration: Double
        let startFrequency: Double
        let endFrequency: Double
        let glideDuration: Double
        let gain: Double
        let harmonicMix: Double
        let attack: Double
        let release: Double
    }

    /// Synthesizes normalized mono PCM float samples in `[-1, 1]` for `event`.
    nonisolated static func samples(for event: Event) -> [Float] {
        switch event {
        case .start:
            // Upward two-note motif: soft D5 (with gentle upward onset) -> airy A5.
            return render(
                duration: startDuration,
                masterGain: 0.16,
                edgeFadeIn: 0.008,
                edgeFadeOut: 0.016,
                segments: [
                    ToneSegment(
                        startTime: 0.000,
                        duration: 0.062,
                        startFrequency: 554.37,
                        endFrequency: 587.33,
                        glideDuration: 0.020,
                        gain: 0.85,
                        harmonicMix: 0.12,
                        attack: 0.012,
                        release: 0.024
                    ),
                    ToneSegment(
                        startTime: 0.036,
                        duration: 0.074,
                        startFrequency: 880.00,
                        endFrequency: 880.00,
                        glideDuration: 0.000,
                        gain: 0.95,
                        harmonicMix: 0.10,
                        attack: 0.012,
                        release: 0.036
                    ),
                ]
            )
        case .end:
            // Downward two-note motif: soft G5 -> settling D5.
            return render(
                duration: endDuration,
                masterGain: 0.145,
                edgeFadeIn: 0.008,
                edgeFadeOut: 0.018,
                segments: [
                    ToneSegment(
                        startTime: 0.000,
                        duration: 0.062,
                        startFrequency: 783.99,
                        endFrequency: 783.99,
                        glideDuration: 0.000,
                        gain: 0.85,
                        harmonicMix: 0.12,
                        attack: 0.012,
                        release: 0.024
                    ),
                    ToneSegment(
                        startTime: 0.038,
                        duration: 0.082,
                        startFrequency: 587.33,
                        endFrequency: 568.00,
                        glideDuration: 0.082,
                        gain: 0.92,
                        harmonicMix: 0.08,
                        attack: 0.012,
                        release: 0.042
                    ),
                ]
            )
        }
    }

    /// Encodes a single cue into an in-memory 16-bit mono PCM WAV container.
    nonisolated static func wavData(for event: Event) -> Data {
        encodePCM16WAV(samples: samples(for: event), sampleRate: sampleRate)
    }

    /// Builds a combined WAV preview: `.start` + `pauseSeconds` of silence + `.end`,
    /// using the exact same production sample synthesis.
    nonisolated static func previewWAVData(pauseSeconds: Double = defaultPreviewPauseSeconds) -> Data {
        let clampedPause = pauseSeconds.isFinite ? max(0, pauseSeconds) : 0
        let pauseCount = Int((clampedPause * sampleRate).rounded())
        let combined = samples(for: .start) + [Float](repeating: 0, count: pauseCount) + samples(for: .end)
        return encodePCM16WAV(samples: combined, sampleRate: sampleRate)
    }

    /// Encodes mono `[-1, 1]` float samples as a standard 44-byte header + 16-bit little-endian PCM WAV.
    nonisolated static func encodePCM16WAV(samples: [Float], sampleRate: Double) -> Data {
        let rate = UInt32(max(1, sampleRate.rounded()))
        let dataByteCount = UInt32(samples.count * MemoryLayout<Int16>.size)
        var data = Data(capacity: 44 + Int(dataByteCount))

        func appendASCII(_ string: String) {
            data.append(contentsOf: string.utf8)
        }
        func appendLE<T: FixedWidthInteger>(_ value: T) {
            var le = value.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }

        appendASCII("RIFF")
        appendLE(UInt32(36) + dataByteCount)
        appendASCII("WAVE")
        appendASCII("fmt ")
        appendLE(UInt32(16))           // PCM chunk size
        appendLE(UInt16(1))            // Linear PCM
        appendLE(UInt16(1))            // Mono
        appendLE(rate)                 // Sample rate
        appendLE(rate * 2)             // Byte rate (sampleRate * channels * bytesPerSample)
        appendLE(UInt16(2))            // Block align
        appendLE(UInt16(16))           // Bits per sample
        appendASCII("data")
        appendLE(dataByteCount)

        for sample in samples {
            let finite = sample.isFinite ? sample : 0
            let clamped = min(max(finite, -1), 1)
            let scaled = Int16((clamped * Float(Int16.max)).rounded())
            appendLE(scaled)
        }
        return data
    }

    private nonisolated static func render(
        duration: Double,
        masterGain: Double,
        edgeFadeIn: Double,
        edgeFadeOut: Double,
        segments: [ToneSegment]
    ) -> [Float] {
        let frameCount = max(1, Int((duration * sampleRate).rounded()))
        var mix = [Double](repeating: 0, count: frameCount)

        for segment in segments {
            let startIndex = max(0, Int((segment.startTime * sampleRate).rounded()))
            let endIndex = min(frameCount, Int(((segment.startTime + segment.duration) * sampleRate).rounded()))
            guard startIndex < endIndex else { continue }

            var phase = 0.0
            for index in startIndex..<endIndex {
                let localTime = Double(index - startIndex) / sampleRate
                let freqRatio = segment.glideDuration > 0
                    ? min(1, localTime / segment.glideDuration)
                    : 1
                let smoothRatio = 0.5 - 0.5 * cos(Double.pi * freqRatio)
                let frequency = segment.startFrequency + (segment.endFrequency - segment.startFrequency) * smoothRatio

                phase += (2.0 * Double.pi * frequency) / sampleRate
                let wave = (1.0 - segment.harmonicMix) * sin(phase) + segment.harmonicMix * sin(2.0 * phase)
                let env = raisedCosineEnvelope(
                    time: localTime,
                    duration: segment.duration,
                    attack: segment.attack,
                    release: segment.release
                )
                mix[index] += wave * env * segment.gain
            }
        }

        let peak = mix.reduce(0.0) { max($0, abs($1)) }
        let normalizer = peak > 1e-9 ? (masterGain / peak) : 0.0

        return (0..<frameCount).map { index in
            let time = Double(index) / sampleRate
            let masterEnv = raisedCosineEnvelope(
                time: time,
                duration: duration,
                attack: edgeFadeIn,
                release: edgeFadeOut
            )
            let sample = mix[index] * normalizer * masterEnv
            return Float(min(max(sample, -0.95), 0.95))
        }
    }

    private nonisolated static func raisedCosineEnvelope(
        time: Double,
        duration: Double,
        attack: Double,
        release: Double
    ) -> Double {
        guard duration > 0, time >= 0, time <= duration else { return 0 }
        var value = 1.0
        if attack > 0, time < attack {
            value *= 0.5 - 0.5 * cos(Double.pi * (time / attack))
        }
        let remaining = duration - time
        if release > 0, remaining < release {
            value *= 0.5 - 0.5 * cos(Double.pi * (remaining / release))
        }
        return value
    }
}
