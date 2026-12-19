import XCTest
@testable import GlideCore

/// A clock the test moves by hand.
final class PerfTestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var nanos: UInt64 = 1_000_000_000

    var now: UInt64 { lock.withLock { nanos } }
    func advance(_ milliseconds: Double) { lock.withLock { nanos += UInt64(milliseconds * 1_000_000) } }
}

@MainActor
final class PerfTraceTests: XCTestCase {
    /// Nothing the user, the model or the screen says may reach the file.
    private static let marker = "TAJNYMARKER7391"

    private var folder: URL!
    private var file: URL!
    private var clock: PerfTestClock!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("glide-perf-\(UUID().uuidString)")
        file = folder.appendingPathComponent("perf-metrics.jsonl")
        clock = PerfTestClock()
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func makeTrace(enabled: Bool = true, maxBytes: Int = 5_000_000) -> PerfTrace {
        let clock = self.clock!
        return PerfTrace(file: file, maxBytes: maxBytes, version: "9.9.9", isEnabled: { enabled }, now: { clock.now })
    }

    private func text(_ perf: PerfTrace) -> String {
        perf.flush()
        return (try? String(contentsOf: file, encoding: .utf8)) ?? ""
    }

    private func rows(_ perf: PerfTrace) throws -> [[String: Any]] {
        try text(perf).split(separator: "\n").map {
            try XCTUnwrap(JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any])
        }
    }

    private func ms(_ row: [String: Any], _ key: String) -> Double? { (row[key] as? NSNumber)?.doubleValue }

    @MainActor
    private struct Loop {
        let session = MockSession()
        let perception = MockPerception()
        let executor = MockExecutor()
        let ui = MockUI()
        let controller: AgentController

        init(perf: PerfTrace, instant: Bool = false) {
            controller = AgentController(session: session, perception: perception, executor: executor, ui: ui, settings: {
                AgentSettings(model: "sonnet", effort: "medium", settleDelayMs: 0, sparseElementThreshold: 5,
                              instantCommands: instant)
            })
            controller.perf = perf
        }
    }

    /// A held shortcut up to the words being handed over, in the order the app reports it.
    private func speak(_ perf: PerfTrace, _ words: String, then submit: (String) -> Void) {
        perf.beginCapture(.ptt)
        perf.mark(.hotkeyDown)
        clock.advance(200)
        perf.mark(.holdElapsed)
        let start = perf.begin(.micStart)
        clock.advance(120)
        perf.end(start)
        clock.advance(30)
        perf.mark(.audioFirstBuffer)
        perf.mark(.audioFirstBuffer) // Only the first one counts.
        clock.advance(1650)
        perf.mark(.hotkeyUp)
        let stop = perf.begin(.micStop)
        clock.advance(15)
        perf.end(stop)
        let utterance = perf.utteranceEnded(.ptt)
        let decode = perf.begin(.asrDecode, in: utterance)
        clock.advance(45)
        perf.end(decode)
        perf.mark(.transcriptReady, in: utterance)
        perf.deliver(utterance) {
            perf.submitted(voice: true, characters: words.count)
            submit(words)
        }
    }

    // MARK: Opening the microphone

    /// The parts of `engineStartMs` add up to it, and with the three moments they cover everything from the key
    /// press to the first buffer.
    func testOpeningTheMicrophoneIsSplitIntoItsParts() throws {
        let perf = makeTrace()
        perf.beginCapture(.ptt)
        perf.mark(.hotkeyDown)
        clock.advance(1)
        let parts: [(stage: PerfTrace.Stage, ms: Double)] = [
            (.engineQueue, 2), (.engineCreate, 3), (.engineInput, 20), (.engineDevice, 5), (.engineTap, 4),
            (.enginePrepare, 12), (.engineRun, 70),
        ]
        let whole = perf.begin(.engineStart)
        for part in parts {
            let span = perf.begin(part.stage)
            clock.advance(part.ms)
            perf.end(span)
        }
        perf.mark(.micRunning)
        perf.end(whole)
        let firstSample = clock.now
        clock.advance(100)
        perf.mark(.audioFirstSample, at: firstSample) // Known only once its buffer is there.
        perf.mark(.audioFirstBuffer)
        perf.mark(.audioFirstSample, at: clock.now) // Only the first one counts.
        perf.deliver(perf.utteranceEnded(.ptt)) { perf.submitted(voice: true, characters: 4) }
        perf.finish(perf.takeSubmitted(.local), .done)

        let row = try XCTUnwrap(rows(perf).first)
        for part in parts { XCTAssertEqual(ms(row, "\(part.stage.rawValue)Ms"), part.ms, part.stage.rawValue) }
        XCTAssertEqual(parts.compactMap { ms(row, "\($0.stage.rawValue)Ms") }.reduce(0, +), ms(row, "engineStartMs"))
        XCTAssertEqual(ms(row, "micRunningMs"), 117)
        XCTAssertEqual(ms(row, "audioFirstSampleMs"), 117, "sound is kept from here on")
        XCTAssertEqual(ms(row, "audioFirstBufferMs"), 217, "and arrives 100 ms later")
    }

    /// A tap gives up its microphone while that is still opening; the next press is another capture.
    func testWorkOfAnAbandonedCaptureIsNotCountedInTheNext() throws {
        let perf = makeTrace()
        perf.beginCapture(.ptt)
        let tapped = perf.capture
        XCTAssertNotNil(tapped)
        perf.discardCapture()
        XCTAssertNil(perf.capture)
        perf.beginCapture(.ptt)
        perf.mark(.hotkeyDown)
        let late = perf.begin(.enginePrepare, in: tapped)
        clock.advance(50)
        perf.end(late)
        perf.mark(.micRunning, in: tapped)
        perf.deliver(perf.utteranceEnded(.ptt)) { perf.submitted(voice: true, characters: 4) }
        perf.finish(perf.takeSubmitted(.local), .done)
        let row = try XCTUnwrap(rows(perf).first)
        XCTAssertNil(row["enginePrepareMs"])
        XCTAssertNil(row["micRunningMs"])
    }

    // MARK: One row per interaction

    func testHeldShortcutAnsweredByTheModelWritesOneRow() async throws {
        let perf = makeTrace()
        let loop = Loop(perf: perf)
        loop.perception.fixedWindowTitle = "Okno \(Self.marker)"
        speak(perf, "opowiedz o \(Self.marker)") { loop.controller.submit($0, source: .voice) }
        await waitUntil("sent") { loop.session.sent.count == 1 }
        XCTAssertTrue(loop.session.sentTexts[0].contains(Self.marker))

        clock.advance(700)
        loop.session.push(.messageStart, .blockStart(type: "thinking"), .thinkingDelta)
        clock.advance(900)
        loop.session.push(.thinkingDelta, .textDelta("say \"odpowiedź "))
        clock.advance(400)
        loop.session.push(.textDelta("\(Self.marker)\"\n"), .messageStop)
        await loop.executor.drain() // The executor runs the say while the turn is still open.
        clock.advance(100)
        loop.session.push(.result(TurnResult(isError: false, subtype: "success", text: Self.marker, durationMs: 2090,
                                             apiDurationMs: 1980, inputTokens: 12, outputTokens: 80,
                                             cacheReadTokens: 1800, cacheCreationTokens: 250)))
        await waitUntil("idle") { loop.controller.phase == .idle }

        let written = try rows(perf)
        XCTAssertEqual(written.count, 1)
        let row = try XCTUnwrap(written.first)
        XCTAssertEqual(row["kind"] as? String, "interaction")
        XCTAssertEqual(row["mode"] as? String, "ptt")
        XCTAssertEqual(row["route"] as? String, "llm")
        XCTAssertEqual(row["outcome"] as? String, "done")
        XCTAssertEqual(row["model"] as? String, "sonnet")
        XCTAssertEqual(row["effort"] as? String, "medium")
        XCTAssertEqual(row["version"] as? String, "9.9.9")
        let stamp = try XCTUnwrap(row["ts"] as? String)
        XCTAssertNotNil(stamp.range(of: #"^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{3}Z$"#, options: .regularExpression), stamp)
        XCTAssertEqual(ms(row, "textChars"), Double("opowiedz o \(Self.marker)".count))
        XCTAssertEqual(ms(row, "holdElapsedMs"), 200)
        XCTAssertEqual(ms(row, "micStartMs"), 120)
        XCTAssertEqual(ms(row, "audioFirstBufferMs"), 350)
        XCTAssertEqual(ms(row, "hotkeyUpMs"), 2000)
        XCTAssertEqual(ms(row, "micStopMs"), 15)
        XCTAssertEqual(ms(row, "asrDecodeMs"), 45)
        XCTAssertEqual(ms(row, "transcriptReadyMs"), 60)
        XCTAssertNotNil(ms(row, "perceptionMs"))
        XCTAssertEqual(ms(row, "sendToFirstThinkingMs"), 700)
        XCTAssertEqual(ms(row, "sendToFirstTextMs"), 1600)
        XCTAssertEqual(ms(row, "thinkingMs"), 900)
        XCTAssertEqual(ms(row, "firstTextToFirstVisibleSayMs"), 0, "shown with its first words, not 400 ms later")
        XCTAssertEqual(ms(row, "turnMs"), 2100)
        XCTAssertEqual(ms(row, "turns"), 1)
        XCTAssertEqual(ms(row, "inputEndToFirstVisibleSayMs"), 1660)
        XCTAssertEqual(ms(row, "totalMs"), 2160)
        XCTAssertEqual(ms(row, "durationMs"), 2090)
        XCTAssertEqual(ms(row, "apiDurationMs"), 1980)
        XCTAssertEqual(ms(row, "inputTokens"), 12)
        XCTAssertEqual(ms(row, "outputTokens"), 80)
        XCTAssertEqual(ms(row, "cacheReadTokens"), 1800)
        XCTAssertEqual(ms(row, "cacheCreationTokens"), 250)
        XCTAssertFalse(text(perf).contains(Self.marker), "no words, reply or window title in the file")
    }

    func testLocalCommandWritesOneRow() throws {
        let perf = makeTrace()
        speak(perf, "ukryj pasek \(Self.marker)") { _ in
            let parse = perf.begin(.localCommandParse)
            clock.advance(0.25)
            perf.end(parse)
            let id = perf.takeSubmitted(.local)
            clock.advance(5)
            perf.finish(id, .done)
            perf.finish(id, .error) // Already written.
        }
        let written = try rows(perf)
        XCTAssertEqual(written.count, 1)
        let row = try XCTUnwrap(written.first)
        XCTAssertEqual(row["mode"] as? String, "ptt")
        XCTAssertEqual(row["route"] as? String, "local")
        XCTAssertEqual(row["outcome"] as? String, "done")
        XCTAssertEqual(ms(row, "localCommandParseMs"), 0.25)
        XCTAssertEqual(ms(row, "asrDecodeMs"), 45)
        XCTAssertEqual(ms(row, "totalMs"), 65.25)
        for key in ["model", "effort", "turnMs", "perceptionMs", "sendToFirstTextMs"] { XCTAssertNil(row[key], key) }
        XCTAssertFalse(text(perf).contains(Self.marker))
    }

    func testTypedInstantCommandIsItsOwnRoute() async throws {
        let perf = makeTrace()
        let loop = Loop(perf: perf, instant: true)
        loop.controller.submit("open Safari", source: .typed)
        await waitUntil("idle") { loop.controller.phase == .idle && !loop.executor.performed.isEmpty }
        let written = try rows(perf)
        XCTAssertEqual(written.count, 1)
        XCTAssertEqual(written.first?["mode"] as? String, "text")
        XCTAssertEqual(written.first?["route"] as? String, "instant")
        XCTAssertNotNil(written.first?["instantParseMs"])
        XCTAssertNil(written.first?["hotkeyUpMs"])
    }

    func testAFailedInstantCommandCountsAsTheModels() async throws {
        let perf = makeTrace()
        let loop = Loop(perf: perf, instant: true)
        loop.executor.failNext = "no such app"
        loop.controller.submit("open Safarri", source: .typed)
        await waitUntil("sent") { loop.session.sent.count == 1 }
        loop.session.reply("done")
        await waitUntil("idle") { loop.controller.phase == .idle }
        let written = try rows(perf)
        XCTAssertEqual(written.count, 1)
        XCTAssertEqual(written.first?["route"] as? String, "llm")
    }

    /// 20 characters every 100 ms: the first words are on show long before the line is complete.
    func testAStreamedReplyIsVisibleWithinMillisecondsOfTheFirstText() async throws {
        let perf = makeTrace()
        let loop = Loop(perf: perf)
        loop.controller.submit("pytanie", source: .typed)
        await waitUntil("sent") { loop.session.sent.count == 1 }
        clock.advance(500)
        loop.session.push(.messageStart)
        let reply = "say \"Otwórz Ustawienia, wybierz zakładkę Głos i włącz lokalny model mowy.\"\n"
        for character in reply {
            loop.session.push(.textDelta(String(character)))
            clock.advance(5)
        }
        await loop.executor.drain()
        loop.session.push(.textDelta("done"), .messageStop, .result(.ok))
        await waitUntil("idle") { loop.controller.phase == .idle }
        let row = try XCTUnwrap(rows(perf).first)
        let wait = try XCTUnwrap(ms(row, "firstTextToFirstVisibleSayMs"))
        print("K2 firstTextToFirstVisibleSayMs = \(wait) (whole line: \(Double(reply.count * 5)) ms)")
        XCTAssertLessThan(wait, 50)
    }

    func testLatencyIsTheFirstTurnsAndTurnsAreCounted() async throws {
        let perf = makeTrace()
        let loop = Loop(perf: perf)
        loop.controller.submit("zrób to", source: .typed)
        await waitUntil("first message") { loop.session.sent.count == 1 }
        clock.advance(500)
        loop.session.reply("click #3\n", result: TurnResult(isError: false, subtype: "success", outputTokens: 7))
        await waitUntil("second message") { loop.session.sent.count == 2 }
        clock.advance(300)
        loop.session.push(.messageStart, .textDelta("say"))
        clock.advance(50)
        loop.session.push(.textDelta(" \"gotowe\"\n"))
        await loop.executor.drain()
        loop.session.push(.textDelta("done"), .messageStop,
                          .result(TurnResult(isError: false, subtype: "success", outputTokens: 9)))
        await waitUntil("idle") { loop.controller.phase == .idle }
        let row = try XCTUnwrap(rows(perf).first)
        XCTAssertEqual(ms(row, "turns"), 2)
        XCTAssertEqual(ms(row, "sendToFirstTextMs"), 500)
        XCTAssertEqual(ms(row, "turnMs"), 500)
        XCTAssertEqual(ms(row, "allTurnsMs"), 850)
        XCTAssertEqual(ms(row, "outputTokens"), 7)
        XCTAssertEqual(ms(row, "firstTextToFirstVisibleSayMs"), 50, "measured within the turn that spoke")
        XCTAssertNil(row["sendToFirstThinkingMs"])
    }

    func testSteeringStoppingAndErrorsEachCloseTheirRow() async throws {
        let perf = makeTrace()
        let loop = Loop(perf: perf)
        loop.controller.submit("pierwsze", source: .typed)
        await waitUntil("sent") { loop.session.sent.count == 1 }
        loop.controller.submit("drugie", source: .typed)
        loop.session.push(.result(.interrupted))
        await waitUntil("steer sent") { loop.session.sent.count == 2 }
        loop.controller.stop()
        loop.controller.stop() // Nothing is running: no second row.
        loop.session.push(.result(.interrupted))
        loop.controller.submit("trzecie", source: .typed)
        await waitUntil("third") { loop.session.sent.count == 3 }
        loop.session.push(.result(TurnResult(isError: true, subtype: "error", text: Self.marker)))
        XCTAssertEqual(try rows(perf).map { $0["outcome"] as? String }, ["steered", "stopped", "error"])
        XCTAssertFalse(text(perf).contains(Self.marker))
    }

    // MARK: Voice captures that overlap or come to nothing

    func testATapOrACancelledHoldWritesNothing() throws {
        let perf = makeTrace()
        perf.beginCapture(.ptt)
        perf.mark(.hotkeyDown)
        perf.discardCapture()
        perf.beginCapture(.ptt)
        perf.deliver(perf.utteranceEnded(.ptt)) {} // Nothing took the words.
        XCTAssertEqual(try rows(perf).count, 0)
    }

    func testANewPressDoesNotTouchTheUtteranceStillDecoding() throws {
        let perf = makeTrace()
        perf.beginCapture(.conversation)
        let first = perf.utteranceEnded(.conversation)
        let decode = perf.begin(.asrDecode, in: first)
        clock.advance(10)
        perf.beginCapture(.ptt)
        perf.mark(.hotkeyDown)
        // A pause in the conversation must not take the press that just began.
        let second = perf.utteranceEnded(.conversation)
        clock.advance(30)
        perf.end(decode)
        for id in [first, second] {
            perf.deliver(id) {
                perf.submitted(voice: true, characters: 3)
                perf.finish(perf.takeSubmitted(.local), .done)
            }
        }
        clock.advance(160)
        perf.mark(.holdElapsed)
        perf.deliver(perf.utteranceEnded(.ptt)) {
            perf.submitted(voice: true, characters: 3)
            perf.finish(perf.takeSubmitted(.local), .done)
        }
        let written = try rows(perf)
        XCTAssertEqual(written.map { $0["mode"] as? String }, ["conversation", "conversation", "ptt"])
        XCTAssertEqual(written.map { ms($0, "asrDecodeMs") }, [40, nil, nil])
        XCTAssertEqual(ms(written[2], "holdElapsedMs"), 190)
    }

    func testTimeSinceTheLastVoiceIsTheCommitWait() throws {
        let perf = makeTrace()
        clock.advance(5000)
        let id = perf.utteranceEnded(.conversation, silence: 1.5, reason: .conjunction)
        perf.deliver(id) {
            perf.submitted(voice: true, characters: 1)
            perf.finish(perf.takeSubmitted(.local), .done)
        }
        XCTAssertEqual(try rows(perf).first.flatMap { ms($0, "commitWaitMs") }, 1500)
        XCTAssertEqual(try rows(perf).first?["commitReason"] as? String, "conjunction")
    }

    // MARK: The file

    func testNothingIsWrittenWhenTurnedOff() async throws {
        let perf = makeTrace(enabled: false)
        let loop = Loop(perf: perf)
        speak(perf, "cokolwiek") { loop.controller.submit($0, source: .voice) }
        await waitUntil("sent") { loop.session.sent.count == 1 }
        loop.session.reply("say \"hej\"\ndone")
        await waitUntil("idle") { loop.controller.phase == .idle }
        XCTAssertNil(perf.begin(.voiceModelLoad))
        perf.flush()
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path), "not even the folder")
        XCTAssertEqual(loop.ui.said, ["hej"])
    }

    func testModelLoadsOutsideAnInteractionAreEvents() throws {
        let perf = makeTrace()
        let load = perf.begin(.voiceModelLoad)
        clock.advance(218)
        perf.end(load)
        let row = try XCTUnwrap(rows(perf).first)
        XCTAssertEqual(row["kind"] as? String, "event")
        XCTAssertEqual(ms(row, "voiceModelLoadMs"), 218)
    }

    func testTheFileIsAppendedToAndRotated() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("{\"old\":1}\n".utf8).write(to: file)
        let perf = makeTrace(maxBytes: 300)
        for _ in 0..<2 { perf.end(perf.begin(.voiceModelLoad)) }
        XCTAssertTrue(text(perf).hasPrefix("{\"old\":1}\n"), "existing rows are kept")
        for _ in 0..<20 { perf.end(perf.begin(.voiceModelLoad)) }
        perf.flush()
        let size = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int)
        XCTAssertLessThanOrEqual(size, 300)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted(),
                       ["perf-metrics.1.jsonl", "perf-metrics.jsonl"])
        _ = try rows(perf) // Every line is whole.
    }

    func testStandardFileLimitIsFiveMegabytes() {
        XCTAssertEqual(PerfTrace.standardMaxBytes, 5_000_000)
        XCTAssertTrue(PerfTrace.standardFile.path.hasSuffix("/Library/Caches/Hyperglide/perf-metrics.jsonl"))
    }

    // MARK: Thinking and text in the stream

    func testThinkingBeforeTextGivesTwoTimes() async throws {
        let perf = makeTrace()
        let loop = Loop(perf: perf)
        loop.controller.submit("pytanie", source: .typed)
        await waitUntil("sent") { loop.session.sent.count == 1 }
        let lines: [(wait: Double, line: String)] = [
            (10, #"{"type":"stream_event","event":{"type":"message_start","message":{}}}"#),
            (640, #"{"type":"stream_event","event":{"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"TAJNYMARKER7391"}}}"#),
            (20, #"{"type":"stream_event","event":{"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"hm"}}}"#),
            (830, #"{"type":"stream_event","event":{"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":"done"}}}"#),
            (5, #"{"type":"stream_event","event":{"type":"message_stop"}}"#),
            (5, #"{"type":"result","subtype":"success","is_error":false,"duration_ms":1500,"duration_api_ms":1400,"result":"done"}"#),
        ]
        for (wait, line) in lines {
            clock.advance(wait)
            loop.session.push(try XCTUnwrap(ClaudeStreamDecoder.decode(line: line)))
        }
        await waitUntil("idle") { loop.controller.phase == .idle }
        let row = try XCTUnwrap(rows(perf).first)
        XCTAssertEqual(ms(row, "sendToFirstThinkingMs"), 650)
        XCTAssertEqual(ms(row, "sendToFirstTextMs"), 1500)
        XCTAssertFalse(text(perf).contains(Self.marker))
    }

    // MARK: scripts/perf-summary.py

    func testSummaryScriptPrintsMedianAndP95() throws {
        let tests = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let script = tests.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("scripts/perf-summary.py")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["python3", script.path, tests.appendingPathComponent("Fixtures/perf-metrics-sample.jsonl").path]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        let columns = output.split(separator: "\n").map { $0.split(separator: " ").map(String.init) }
        XCTAssertTrue(columns.contains(["sendToFirstTextMs", "7", "1600", "3100"]), output)
        XCTAssertTrue(columns.contains(["totalMs", "3", "70", "95"]), output)
    }
}
