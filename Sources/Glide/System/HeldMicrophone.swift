import AVFoundation
import Foundation
import GlideCore

/// A microphone that is delivering audio to a `SpeechAudioSink`.
protocol OpenMicrophone: AnyObject, Sendable {
    /// False once it stopped itself (the input device or its sample rate changed).
    var isRunning: Bool { get }
    /// The object that posts `AVAudioEngineConfigurationChange`.
    var notificationSource: AnyObject { get }
    func close()
}

final class EngineMicrophone: OpenMicrophone, @unchecked Sendable {
    private let engine: AVAudioEngine

    /// - Parameter stillWanted: Asked right before the microphone goes live; false throws `CancellationError`.
    init(uid: String, sink: SpeechAudioSink, stillWanted: () -> Bool) throws {
        engine = try SpeechListener.openInput(uid: uid, sink: sink, stillWanted: stillWanted)
    }

    var isRunning: Bool { engine.isRunning }
    var notificationSource: AnyObject { engine }
    func close() { SpeechListener.closeInput(engine) }
}

/// The microphone of a held shortcut. It opens off the main thread as soon as the key goes down, before it is
/// known whether the press is a tap or a hold, so the first words aren't lost. Whoever stops wanting it calls
/// `close()`: its audio is cut off at once, and the engine stops as soon as it can (or never starts).
final class HeldMicrophone: @unchecked Sendable {
    typealias Open = @Sendable (_ uid: String, _ sink: SpeechAudioSink,
                                _ stillWanted: @Sendable () -> Bool) throws -> any OpenMicrophone

    /// One at a time: a microphone is closed before the next one opens.
    static let queue = DispatchQueue(label: "app.hyperglide.microphone", qos: .userInteractive)

    let uid: String
    let sink: SpeechAudioSink
    private let lock = NSLock()
    // Guarded by `lock`.
    private var wanted = true
    private var result: Result<any OpenMicrophone, Error>?
    private var waiters: [CheckedContinuation<any OpenMicrophone, Error>] = []

    init(uid: String, sink: SpeechAudioSink, perf: PerfTrace, open: @escaping Open) {
        self.uid = uid
        self.sink = sink
        let start = perf.begin(.engineStart)
        let queued = perf.begin(.engineQueue)
        Self.queue.async {
            perf.end(queued)
            self.open(open)
            perf.end(start)
        }
    }

    /// The running microphone, once it is. The caller closes it from then on. Throws `CancellationError` after `close()`.
    func opened() async throws -> any OpenMicrophone {
        try await withCheckedThrowingContinuation { continuation in
            let known = lock.withLock { () -> Result<any OpenMicrophone, Error>? in
                guard wanted else { return .failure(CancellationError()) }
                if result == nil { waiters.append(continuation) }
                return result
            }
            if let known { continuation.resume(with: known) }
        }
    }

    /// Nothing is captured once this returns. The engine itself stops on `queue`.
    func close() {
        sink.close()
        let (opened, waiting) = lock.withLock { () -> (Result<any OpenMicrophone, Error>?, [CheckedContinuation<any OpenMicrophone, Error>]) in
            defer { wanted = false; result = nil; waiters = [] }
            return (result, waiters)
        }
        for waiter in waiting { waiter.resume(throwing: CancellationError()) }
        if case .success(let microphone)? = opened {
            Self.queue.async { microphone.close() }
        }
    }

    private func open(_ open: Open) {
        let isWanted: @Sendable () -> Bool = { self.lock.withLock { self.wanted } }
        guard isWanted() else { return }
        let result = Result { try open(uid, sink, isWanted) }
        let waiting = lock.withLock { () -> [CheckedContinuation<any OpenMicrophone, Error>]? in
            guard wanted else { return nil }
            self.result = result
            defer { waiters = [] }
            return waiters
        }
        if let waiting {
            for waiter in waiting { waiter.resume(with: result) }
        } else if case .success(let microphone) = result {
            microphone.close() // Released while the engine was starting.
        }
    }
}
