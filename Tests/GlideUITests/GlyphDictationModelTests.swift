import XCTest
@testable import Glide

/// The ⌘D dictation card's logic, stage by stage: words, their look, layout and scroll, clock, mound, sparks.
@MainActor
final class GlyphDictationModelTests: XCTestCase {
    /// 8 pt per character (space included): 4-letter words advance 40 pt, so 8 fit on a 330 pt line.
    private func engine() -> GlyphDictationEngine { GlyphDictationEngine(measure: { CGFloat($0.count) * 8 }) }
    private func words(_ count: Int) -> String { (0..<count).map { String(format: "w%03d", $0) }.joined(separator: " ") }

    // MARK: Words

    func testTokensSplitOnOrdinaryWhitespaceOnly() {
        XCTAssertEqual(GlyphTranscript.tokens("  Ala\tma\nkota  "), ["Ala", "ma", "kota"])
        XCTAssertEqual(GlyphTranscript.tokens("Klient\u{00A0}1 dzwoni"), ["Klient\u{00A0}1", "dzwoni"])
        XCTAssertEqual(GlyphTranscript.tokens(""), [])
    }

    func testAppendedWordsFlyInOneAfterAnotherAndKeepEarlierIDs() {
        var transcript = GlyphTranscript()
        XCTAssertTrue(transcript.ingest("a", at: 10, animated: true))
        let first = transcript.words[0]
        XCTAssertTrue(first.flies)
        XCTAssertEqual(first.arrival, 10)
        XCTAssertFalse(transcript.ingest("a", at: 10.5, animated: true), "an unchanged transcript is a no-op")

        transcript.ingest("a b c d e f g", at: 11, animated: true)
        let words = transcript.words
        XCTAssertEqual(words.map(\.text), ["a", "b", "c", "d", "e", "f", "g"])
        XCTAssertEqual(words[0], first, "a kept word is untouched")
        XCTAssertTrue(words.dropFirst().allSatisfy(\.flies))
        let arrivals = words.dropFirst().map(\.arrival)
        XCTAssertEqual(arrivals, arrivals.sorted(), "a burst lands in reading order")
        XCTAssertEqual(arrivals.first!, 11, accuracy: 1e-9)
        XCTAssertLessThanOrEqual(arrivals.last! - arrivals.first!, GlyphDictationStyle.burstSpan + 1e-9)
        XCTAssertEqual(Set(words.map(\.id)).count, words.count)
    }

    func testCorrectionsReResolveInPlaceWithoutFlight() {
        var transcript = GlyphTranscript()
        transcript.ingest("a b c d e f g", at: 1, animated: true)
        let before = transcript.words
        transcript.ingest("a b x d e f g", at: 5, animated: true)
        let after = transcript.words
        XCTAssertEqual(after.map(\.text), ["a", "b", "x", "d", "e", "f", "g"])
        XCTAssertEqual(Array(after[0..<2]), Array(before[0..<2]))
        XCTAssertEqual(Array(after[3...]), Array(before[3...]), "words after the fix keep their state")
        XCTAssertFalse(after[2].flies)
        XCTAssertEqual(after[2].arrival, 5)
        XCTAssertNotEqual(after[2].id, before[2].id)

        // The recognizer rewrites the last word and adds one: one correction, one new word in flight.
        transcript.ingest("a b x d e f gee whiz", at: 6, animated: true)
        let tail = Array(transcript.words.suffix(2))
        XCTAssertEqual(tail.map(\.text), ["gee", "whiz"])
        XCTAssertEqual(tail.map(\.flies), [false, true])

        transcript.ingest("a b", at: 7, animated: true)
        XCTAssertEqual(transcript.words.map(\.text), ["a", "b"], "a shortened transcript drops words")
        transcript.ingest("", at: 8, animated: true)
        XCTAssertTrue(transcript.words.isEmpty)
    }

    func testTextAlreadyThereWhenTheCardAppearsIsShownAtOnce() {
        let engine = engine()
        engine.sync("już było", now: 50)
        XCTAssertEqual(engine.startedAt, 50)
        XCTAssertTrue(engine.words.allSatisfy { !$0.flies && $0.arrival == GlyphDictationStyle.settled })
        for word in engine.words {
            XCTAssertEqual(GlyphWordLook.at(word, now: 50, reduceMotion: false), GlyphWordLook(opacity: 1, blur: 0))
        }
        XCTAssertEqual(GlyphWordLook.placeholderOpacity(engine.words, now: 50, reduceMotion: false), 0)
    }

    // MARK: Look

    func testNewWordLandsThenSharpensOutOfABlur() {
        let word = GlyphWord(id: 1, text: "hej", arrival: 10, flies: true)
        XCTAssertEqual(GlyphWordLook.at(word, now: 10.3, reduceMotion: false).opacity, 0, "still in flight")
        let resolving = GlyphWordLook.at(word, now: 10.8, reduceMotion: false)
        XCTAssertGreaterThan(resolving.opacity, 0.3)
        XCTAssertLessThan(resolving.opacity, 1)
        XCTAssertGreaterThan(resolving.blur, 0)
        XCTAssertEqual(GlyphWordLook.at(word, now: 11.3, reduceMotion: false), GlyphWordLook(opacity: 1, blur: 0))
        XCTAssertEqual(GlyphWordLook.at(word, now: 10, reduceMotion: true), GlyphWordLook(opacity: 1, blur: 0),
                       "Reduce Motion shows a word the moment it is recognized")

        let fix = GlyphWord(id: 2, text: "plik", arrival: 10, flies: false)
        XCTAssertGreaterThan(GlyphWordLook.at(fix, now: 10, reduceMotion: false).opacity, 0.3, "a correction never vanishes")
        XCTAssertEqual(GlyphWordLook.at(fix, now: 10.4, reduceMotion: false), GlyphWordLook(opacity: 1, blur: 0))
    }

    func testPlaceholderShowsUntilTheFirstWordLands() {
        let engine = engine()
        engine.sync("", now: 100)
        XCTAssertEqual(GlyphWordLook.placeholderOpacity(engine.words, now: 100, reduceMotion: false), 1)
        engine.sync("hej", now: 101)
        XCTAssertTrue(engine.words[0].flies)
        XCTAssertEqual(GlyphWordLook.placeholderOpacity(engine.words, now: 101, reduceMotion: false), 1)
        XCTAssertEqual(GlyphWordLook.placeholderOpacity(engine.words, now: 102.2, reduceMotion: false), 0)
        XCTAssertEqual(GlyphWordLook.placeholderOpacity(engine.words, now: 101, reduceMotion: true), 0)
        engine.sync("", now: 103)
        XCTAssertEqual(GlyphWordLook.placeholderOpacity(engine.words, now: 103, reduceMotion: false), 1,
                       "a transcript corrected back to nothing shows the empty state again")
    }

    // MARK: Layout and scroll

    func testGreedyWrapAndTheNewestLinesStayInTheWindow() {
        let layout = GlyphTextLayout.make(widths: Array(repeating: 32, count: 9), space: 8, width: 330)
        XCTAssertEqual(layout.lineCount, 2)
        XCTAssertEqual(layout.slots[7], .init(line: 0, x: 280, width: 32))
        XCTAssertEqual(layout.slots[8], .init(line: 1, x: 0, width: 32))
        XCTAssertEqual(GlyphTextLayout.make(widths: [500, 10], space: 8, width: 330).lineCount, 2,
                       "a word wider than the line gets a line of its own")
        XCTAssertEqual(GlyphTextLayout.make(widths: [], space: 8, width: 330), .empty)

        let engine = engine()
        engine.sync("", now: 0)
        engine.sync(words(32), now: 1)
        XCTAssertEqual(engine.layout.lineCount, 4)
        XCTAssertEqual(engine.layout.hiddenLines, 0)
        XCTAssertEqual(engine.scroll(at: 1, reduceMotion: false), 0)

        engine.sync(words(40), now: 2)
        XCTAssertEqual(engine.layout.hiddenLines, 1)
        XCTAssertEqual(engine.scroll(at: 2, reduceMotion: false), 0, accuracy: 0.001)
        let midway = engine.scroll(at: 2.14, reduceMotion: false)
        XCTAssertGreaterThan(midway, 0)
        XCTAssertLessThan(midway, GlyphDictationStyle.lineHeight)
        XCTAssertEqual(engine.scroll(at: 2.5, reduceMotion: false), GlyphDictationStyle.lineHeight, accuracy: 0.001)
        XCTAssertEqual(engine.scroll(at: 2, reduceMotion: true), GlyphDictationStyle.lineHeight, "no easing with Reduce Motion")

        XCTAssertNil(engine.wordRect(0, now: 2.5, reduceMotion: false), "the oldest line has scrolled out")
        let newest = try! XCTUnwrap(engine.wordRect(39, now: 2.5, reduceMotion: false))
        XCTAssertEqual(newest, CGRect(x: 18 + 280, y: 15 + 3 * GlyphDictationStyle.lineHeight, width: 32,
                                      height: GlyphDictationStyle.lineHeight))
        XCTAssertTrue(GlyphDictationStyle.textFrame.insetBy(dx: 0, dy: -1).contains(newest))
        XCTAssertNil(engine.wordRect(40, now: 2.5, reduceMotion: false))
    }

    func testLongDictationKeepsOnlyTheReadableTail() {
        let engine = engine()
        engine.sync("", now: 0)
        engine.sync(words(400), now: 1)
        let visible = (0..<400).filter { engine.wordRect($0, now: 5, reduceMotion: false) != nil }
        XCTAssertEqual(visible.count, 8 * GlyphDictationStyle.maxLines)
        XCTAssertEqual(visible.last, 399)
    }

    // MARK: Clock and finish

    func testClockAndFinishOnce() {
        XCTAssertEqual(GlyphDictationEngine.clock(0), "0:00")
        XCTAssertEqual(GlyphDictationEngine.clock(7.9), "0:07")
        XCTAssertEqual(GlyphDictationEngine.clock(65), "1:05")
        XCTAssertEqual(GlyphDictationEngine.clock(-3), "0:00")

        let engine = engine()
        engine.sync("", now: 10)
        XCTAssertEqual(engine.elapsed(at: 17.5), 7.5)
        var calls = 0
        XCTAssertTrue(GlyphDictationView.finishOnce(engine, at: 20) { calls += 1 })
        XCTAssertFalse(GlyphDictationView.finishOnce(engine, at: 21) { calls += 1 })
        XCTAssertEqual(calls, 1, "a double press finishes the take once")
        XCTAssertEqual(engine.finishedAt, 20)
    }

    // MARK: Mound

    func testSpeechFollowsTheRealMeterAndIgnoresRoomNoise() {
        XCTAssertEqual(GlyphMound.speech([]), 0)
        XCTAssertEqual(GlyphMound.speech(Array(repeating: 0, count: 7)), 0)
        XCTAssertEqual(GlyphMound.speech([0.1, 0.1, 0.1]), 0, "room noise stays flat")
        XCTAssertEqual(GlyphMound.speech([1, 1]), 1)
        XCTAssertGreaterThan(GlyphMound.speech([0, 0.9]), 0.8, "a syllable is held for a moment")
        XCTAssertEqual(GlyphMound.speech([.nan, .infinity]), 0)

        let meter = CommandPanelVoiceMeter()
        meter.update(0.7)
        XCTAssertGreaterThan(GlyphMound.speech(meter.history), 0.5)
    }

    func testEnvelopeRisesSwellsWithSpeechAndSettlesAfterFinish() {
        XCTAssertEqual(GlyphMound.envelope(elapsed: 0, sinceFinish: nil, speech: 1), 0)
        XCTAssertEqual(GlyphMound.envelope(elapsed: 2, sinceFinish: nil, speech: 0), 0.24, accuracy: 1e-9)
        XCTAssertEqual(GlyphMound.envelope(elapsed: 2, sinceFinish: nil, speech: 1), 1, accuracy: 1e-9)
        XCTAssertEqual(GlyphMound.envelope(elapsed: 3, sinceFinish: 1, speech: 1), 0.24, accuracy: 1e-9)
        let settling = GlyphMound.envelope(elapsed: 3, sinceFinish: 0.3, speech: 1)
        XCTAssertGreaterThan(settling, 0.24)
        XCTAssertLessThan(settling, 1)
    }

    private func cells(t: Double, env: Double, still: Bool, history: [CGFloat]) -> [GlyphMound.Cell] {
        var cells: [GlyphMound.Cell] = []
        GlyphMound.forEachCell(size: GlyphDictationStyle.size, t: t, envelope: env, still: still, history: history) { cells.append($0) }
        return cells
    }

    func testMoundGrowsWithTheVoiceAndStaysInTheBottomOfTheCard() {
        let loud: [CGFloat] = [0.7, 0.65, 0.6, 0.5, 0.45, 0.4, 0.3]
        let quiet = cells(t: 3, env: 0.24, still: false, history: [])
        let speaking = cells(t: 3, env: 1, still: false, history: loud)
        XCTAssertFalse(quiet.isEmpty, "silence still shimmers")
        XCTAssertGreaterThan(speaking.count, quiet.count * 2)
        XCTAssertGreaterThan(speaking.map(\.alpha).reduce(0, +), quiet.map(\.alpha).reduce(0, +) * 2)
        XCTAssertTrue(cells(t: 3, env: 0, still: false, history: loud).isEmpty, "nothing drawn before it rises")

        let card = CGRect(origin: .zero, size: GlyphDictationStyle.size)
        for cell in speaking {
            XCTAssertTrue(card.contains(CGPoint(x: cell.x, y: cell.y)))
            XCTAssertGreaterThan(cell.y, 40, "the mound lives in the bottom of the card")
            XCTAssertGreaterThan(cell.alpha, 0)
            XCTAssertLessThanOrEqual(cell.alpha, 1)
            XCTAssertTrue(GlyphMound.alphabet.indices.contains(cell.glyph))
        }
        XCTAssertEqual(speaking, cells(t: 3, env: 1, still: false, history: loud), "a frame is reproducible")
        XCTAssertNotEqual(speaking, cells(t: 3.2, env: 1, still: false, history: loud), "grains flicker over time")
    }

    func testReduceMotionHoldsTheMoundStill() {
        let loud: [CGFloat] = [0.7, 0.65, 0.6, 0.5, 0.45, 0.4, 0.3]
        let early = cells(t: 2, env: 1, still: true, history: loud)
        XCTAssertFalse(early.isEmpty)
        XCTAssertEqual(early, cells(t: 5.37, env: 1, still: true, history: loud))
    }

    func testDenserGlyphsInTheCore() {
        let heavy = Set("*#%&8$BMW@")
        let faint = Set(".,:;~-=+'")
        for column in 0..<20 {
            XCTAssertTrue(heavy.contains(GlyphMound.alphabet[GlyphMound.glyph(level: 0.9, column: column, row: 1, t: 1, still: false)]))
            XCTAssertTrue(faint.contains(GlyphMound.alphabet[GlyphMound.glyph(level: 0.05, column: column, row: 1, t: 1, still: false)]))
        }
    }

    // MARK: Sparks

    private func sparks(_ word: GlyphWord, target: CGRect, now: TimeInterval) -> [GlyphSparks.Spark] {
        var sparks: [GlyphSparks.Spark] = []
        GlyphSparks.forEachSpark(of: word, target: target, size: GlyphDictationStyle.size, now: now, startedAt: 8) { sparks.append($0) }
        return sparks
    }

    func testSparksStreamFromTheMoundIntoTheNewWord() {
        let word = GlyphWord(id: 3, text: "klientowi", arrival: 10, flies: true)
        let target = CGRect(x: 60, y: 34.5, width: 70, height: GlyphDictationStyle.lineHeight)
        XCTAssertTrue(sparks(word, target: target, now: 9.99).isEmpty, "nothing before the word is heard")

        let early = sparks(word, target: target, now: 10.32)
        XCTAssertFalse(early.isEmpty)
        let card = CGRect(origin: .zero, size: GlyphDictationStyle.size).insetBy(dx: -6, dy: -6)
        XCTAssertTrue(early.allSatisfy { card.contains($0.head) })
        XCTAssertTrue(early.contains { $0.tail != nil }, "sparks in flight leave a streak")
        XCTAssertTrue(early.contains { $0.head.y > target.maxY + 10 }, "they start down in the mound")

        var landed: [GlyphSparks.Spark] = []
        for step in 0...70 {
            landed += sparks(word, target: target, now: 10 + Double(step) * 0.02).filter { $0.tail == nil && $0.alpha < 0.949 }
        }
        XCTAssertFalse(landed.isEmpty)
        XCTAssertTrue(landed.allSatisfy { target.insetBy(dx: -1.5, dy: -1.5).contains($0.head) }, "they settle on the word")

        XCTAssertTrue(sparks(word, target: target, now: 10 + GlyphSparks.lifetime + 0.01).isEmpty)
        XCTAssertTrue(sparks(GlyphWord(id: 4, text: "plik", arrival: 10, flies: false), target: target, now: 10.3).isEmpty,
                      "corrections don't fly")
        XCTAssertLessThanOrEqual(GlyphSparks.count(for: String(repeating: "x", count: 40)), 30)
    }
}
