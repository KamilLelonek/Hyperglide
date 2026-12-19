import AppKit
import CoreGraphics

// The logic behind the ⌘D dictation card (GlyphDictationView): which words are new, where they sit,
// how they appear, and the glyph mound and its sparks. Everything here is a pure function of the real
// transcript, the real microphone level and the clock: no simulated words, no random state, so a frame
// can be redrawn (or tested) exactly.

enum GlyphDictationStyle {
    static let size = CGSize(width: 440, height: 136)
    static let cornerRadius: CGFloat = 22
    /// The live words: top left, clear of the status (top right) and the stop button (bottom right).
    static let textFrame = CGRect(x: 18, y: 15, width: 440 - 18 - 92, height: 78)
    static let fontSize: CGFloat = 14
    static let lineHeight: CGFloat = 19.5
    static let maxLines = 4

    /// Grains leave the mound, fly for about this long, then the word resolves out of a blur.
    static let flight: TimeInterval = 0.62
    static let resolve: TimeInterval = 0.5
    /// A recognizer update that adds several words at once still lands them one after another.
    static let burstStagger: TimeInterval = 0.09
    static let burstSpan: TimeInterval = 0.45
    static let correction: TimeInterval = 0.3
    static let scrollDuration: TimeInterval = 0.28
    /// Arrival time of words that were already there when the card appeared: fully shown, no flight.
    static let settled: TimeInterval = -1_000_000
}

enum GlyphMath {
    static func clamp01(_ value: Double) -> Double { value.isNaN ? 0 : min(1, max(0, value)) }

    static func smooth(_ value: Double) -> Double {
        let x = clamp01(value)
        return x * x * (3 - 2 * x)
    }

    /// Stable hash noise in [0, 1) (the reference's `hn`): the same inputs always give the same grain.
    static func noise(_ a: Double, _ b: Double, _ c: Double) -> Double {
        let s = sin(a * 12.9898 + b * 78.233 + c * 37.719) * 43758.5453
        return s - floor(s)
    }
}

// MARK: - Words

struct GlyphWord: Equatable {
    /// Stable while the word survives recognizer updates; a corrected word gets a new id.
    let id: Int
    let text: String
    /// When its grains leave the mound (or, for a correction, when it starts to re-resolve).
    let arrival: TimeInterval
    /// Appended words fly in from the mound; corrections only re-resolve in place.
    let flies: Bool
}

/// The recognized words, diffed against each new live transcript.
struct GlyphTranscript {
    private(set) var words: [GlyphWord] = []
    private var nextID = 0

    /// Splits on ordinary whitespace only, so a no-break space keeps two words together.
    static func tokens(_ text: String) -> [String] {
        text.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\n" || $0 == "\r" }).map(String.init)
    }

    /// Takes the latest transcript. Words kept at the start and the end stay as they are; the words in
    /// between are new: as many as were replaced are corrections, the rest are appended and fly in.
    @discardableResult
    mutating func ingest(_ text: String, at now: TimeInterval, animated: Bool) -> Bool {
        let new = Self.tokens(text)
        let old = words.map(\.text)
        guard new != old else { return false }
        var prefix = 0
        while prefix < min(old.count, new.count), old[prefix] == new[prefix] { prefix += 1 }
        var suffix = 0
        while suffix < min(old.count, new.count) - prefix,
              old[old.count - 1 - suffix] == new[new.count - 1 - suffix] { suffix += 1 }
        let newMiddle = new.count - prefix - suffix
        let corrected = min(old.count - prefix - suffix, newMiddle)
        let appended = newMiddle - corrected
        let stagger = appended > 1
            ? min(GlyphDictationStyle.burstStagger, GlyphDictationStyle.burstSpan / Double(appended - 1)) : 0
        var middle: [GlyphWord] = []
        for k in 0..<newMiddle {
            let flies = animated && k >= corrected
            let arrival = animated ? now + (flies ? Double(k - corrected) * stagger : 0) : GlyphDictationStyle.settled
            middle.append(GlyphWord(id: nextID, text: new[prefix + k], arrival: arrival, flies: flies))
            nextID += 1
        }
        words = Array(words[..<prefix]) + middle + Array(words[(words.count - suffix)...])
        return true
    }
}

/// How a word looks at a moment: grains land, then it sharpens out of a blur.
struct GlyphWordLook: Equatable {
    var opacity: Double
    var blur: Double

    static func at(_ word: GlyphWord, now: TimeInterval, reduceMotion: Bool) -> GlyphWordLook {
        if reduceMotion { return GlyphWordLook(opacity: 1, blur: 0) }
        if word.flies {
            let land = word.arrival + GlyphDictationStyle.flight
            let p = GlyphMath.clamp01((now - land + 0.1) / GlyphDictationStyle.resolve)
            return p <= 0 ? GlyphWordLook(opacity: 0, blur: 7)
                : GlyphWordLook(opacity: 0.3 + 0.7 * GlyphMath.smooth(p), blur: 7 * (1 - GlyphMath.smooth(p)))
        }
        let p = GlyphMath.smooth((now - word.arrival) / GlyphDictationStyle.correction)
        return GlyphWordLook(opacity: 0.35 + 0.65 * p, blur: 4 * (1 - p))
    }

    /// "Słucham…" shows while nothing was heard and fades as the first word lands.
    static func placeholderOpacity(_ words: [GlyphWord], now: TimeInterval, reduceMotion: Bool) -> Double {
        guard let first = words.min(by: { $0.arrival < $1.arrival }) else { return 1 }
        if reduceMotion { return 0 }
        let land = first.arrival + (first.flies ? GlyphDictationStyle.flight : 0)
        return 1 - GlyphMath.smooth((now - land + 0.1) / 0.3)
    }
}

// MARK: - Layout

/// Greedy word wrap at fixed per-word widths. Lines are counted from the top of the whole transcript.
struct GlyphTextLayout: Equatable {
    struct Slot: Equatable {
        let line: Int
        let x: CGFloat
        let width: CGFloat
    }

    let slots: [Slot]
    let lineCount: Int

    static let empty = GlyphTextLayout(slots: [], lineCount: 0)

    static func make(widths: [CGFloat], space: CGFloat, width: CGFloat) -> GlyphTextLayout {
        var slots: [Slot] = []
        slots.reserveCapacity(widths.count)
        var line = 0
        var x: CGFloat = 0
        for wordWidth in widths {
            if x > 0, x + wordWidth > width {
                line += 1
                x = 0
            }
            slots.append(Slot(line: line, x: x, width: wordWidth))
            x += wordWidth + space
        }
        return GlyphTextLayout(slots: slots, lineCount: widths.isEmpty ? 0 : line + 1)
    }

    /// Lines scrolled out above the window so the newest `maxLines` stay readable.
    var hiddenLines: Int { max(0, lineCount - GlyphDictationStyle.maxLines) }
}

/// The card's state over one dictation: words, layout, the scroll to the newest lines, the clock.
@MainActor
final class GlyphDictationEngine {
    private(set) var transcript = GlyphTranscript()
    private(set) var layout = GlyphTextLayout.empty
    private(set) var startedAt: TimeInterval?
    private(set) var finishedAt: TimeInterval?
    private var lastText: String?
    private var scrollFrom: CGFloat = 0
    private var scrollTo: CGFloat = 0
    private var scrollAt = GlyphDictationStyle.settled
    private var widths: [String: CGFloat] = [:]
    private let measure: (String) -> CGFloat

    init(measure: @escaping (String) -> CGFloat = GlyphDictationEngine.systemWidth) {
        self.measure = measure
    }

    nonisolated static func systemWidth(_ text: String) -> CGFloat {
        let font = NSFont.systemFont(ofSize: GlyphDictationStyle.fontSize)
        return ceil((text as NSString).size(withAttributes: [.font: font]).width)
    }

    var words: [GlyphWord] { transcript.words }

    /// Feeds the live transcript; a no-op when it did not change. Text already there on the first call
    /// is shown at once: only words heard while the card is up fly in.
    func sync(_ text: String, now: TimeInterval) {
        if startedAt == nil { startedAt = now }
        guard text != lastText else { return }
        let animated = lastText != nil
        lastText = text
        guard transcript.ingest(text, at: now, animated: animated) else { return }
        layout = .make(widths: transcript.words.map { width(of: $0.text) }, space: width(of: " "),
                       width: GlyphDictationStyle.textFrame.width)
        let target = CGFloat(layout.hiddenLines) * GlyphDictationStyle.lineHeight
        if target != scrollTo {
            scrollFrom = scroll(at: now, reduceMotion: false)
            scrollTo = target
            scrollAt = animated ? now : GlyphDictationStyle.settled
        }
    }

    /// How far the text is scrolled up (points), easing to the newest lines.
    func scroll(at now: TimeInterval, reduceMotion: Bool) -> CGFloat {
        if reduceMotion { return scrollTo }
        let p = CGFloat(GlyphMath.smooth((now - scrollAt) / GlyphDictationStyle.scrollDuration))
        return scrollFrom + (scrollTo - scrollFrom) * p
    }

    /// Marks the take finished once; returns false for a repeated press.
    @discardableResult
    func finish(at now: TimeInterval) -> Bool {
        guard finishedAt == nil else { return false }
        finishedAt = now
        return true
    }

    func elapsed(at now: TimeInterval) -> TimeInterval { max(0, now - (startedAt ?? now)) }

    /// A word's line box in card coordinates, or nil when it is scrolled out of the window.
    func wordRect(_ index: Int, now: TimeInterval, reduceMotion: Bool) -> CGRect? {
        guard layout.slots.indices.contains(index) else { return nil }
        let slot = layout.slots[index]
        let frame = GlyphDictationStyle.textFrame
        let y = frame.minY + CGFloat(slot.line) * GlyphDictationStyle.lineHeight - scroll(at: now, reduceMotion: reduceMotion)
        guard y > frame.minY - GlyphDictationStyle.lineHeight * 0.5, y < frame.maxY - GlyphDictationStyle.lineHeight * 0.5
        else { return nil }
        return CGRect(x: frame.minX + slot.x, y: y, width: slot.width, height: GlyphDictationStyle.lineHeight)
    }

    private func width(of text: String) -> CGFloat {
        if let known = widths[text] { return known }
        let value = measure(text)
        widths[text] = value
        return value
    }

    static func clock(_ seconds: TimeInterval) -> String {
        let whole = Int(max(0, seconds))
        return "\(whole / 60):" + String(format: "%02d", whole % 60)
    }
}

// MARK: - Mound

/// The glowing sand-pile of monospace glyphs. Its height follows the real microphone level: a low
/// shimmer in silence, a full mound while speaking.
enum GlyphMound {
    static let column: CGFloat = 5
    static let row: CGFloat = 7.6
    static let rows = 12
    static let peak: CGFloat = 62
    /// Character tiers by level, densest last: punctuation at the edge, letters on the flanks, heavy core.
    static let tiers: [[Character]] = [
        Array(".,:;~-=+'"), Array("()/|1?ijltfrxvnuc"), Array("JUYXCLQ0Zmwqpdbkhao"), Array("*#%&8$BMW@"),
    ]
    static let alphabet: [Character] = tiers.flatMap { $0 }
    private static let tierStart: [Int] = {
        var start = 0
        return tiers.map { tier in defer { start += tier.count }; return start }
    }()

    struct Cell: Equatable {
        let x: CGFloat
        let y: CGFloat
        /// Index into `alphabet`.
        let glyph: Int
        let alpha: Double
    }

    /// Speech in 0...1 from the meter's history (newest first). The meter's level is perceptual
    /// (-50...0 dBFS), so room noise sits low; recent peaks are held briefly so syllables don't flicker.
    static func speech(_ history: [CGFloat]) -> Double {
        var held = 0.0
        for (age, value) in history.prefix(4).enumerated() where value.isFinite {
            held = max(held, Double(value) * pow(0.86, Double(age)))
        }
        return GlyphMath.clamp01((held - 0.12) / 0.55).squareRoot()
    }

    /// Rise over the first second, swell with speech, settle to a low shimmer once finished.
    static func envelope(elapsed: TimeInterval, sinceFinish: TimeInterval?, speech: Double) -> Double {
        let rise = GlyphMath.smooth((elapsed - 0.05) / 1.0)
        let voice = speech * (1 - GlyphMath.smooth((sinceFinish ?? -1) / 0.6))
        return rise * (0.24 + 0.76 * voice)
    }

    static func centre(width: CGFloat, t: Double, still: Bool) -> CGFloat {
        still ? width * 0.52 : width * CGFloat(0.52 + 0.035 * sin(t * 0.9) + 0.02 * sin(t * 2.3 + 1))
    }

    /// Mound height at x as a fraction of `peak`, before the envelope. Older speech in the history lifts
    /// the side humps, so the pile's outline echoes the last second of the voice.
    static func shape(x: CGFloat, width w: CGFloat, t: Double, still: Bool, history: [CGFloat]) -> Double {
        func sample(_ i: Int) -> Double {
            history.indices.contains(i) && history[i].isFinite ? GlyphMath.clamp01(Double(history[i])) : 0
        }
        let c = centre(width: w, t: t, still: still)
        let dx = Double(abs(x - c) / (w * 0.33))
        let tri = dx < 1 ? pow(1 - dx, 1.15) : 0
        let gau = exp(-pow(Double((x - c) / (w * 0.15)), 2))
        let so = still ? Double(w) * 0.08 : Double(w) * 0.1 * sin(t * 1.3 + 1)
        let sec = 0.3 * (0.45 + 0.55 * sample(2)) * exp(-pow((Double(x - c) - so) / Double(w * 0.06), 2))
        let so2 = still ? -Double(w) * 0.12 : -Double(w) * 0.14 * sin(t * 0.7 + 2)
        let third = still ? 0 : 0.22 * sample(5) * exp(-pow((Double(x - c) - so2) / Double(w * 0.05), 2))
        let texture = still ? 1 : 0.92 + 0.08 * sin(t * 11.3 + Double(x) * 0.035)
        return (0.6 * tri + 0.4 * gau + sec + third) / 1.05 * texture
    }

    /// Visits every glyph of one frame (a port of the reference's glyph variant). `still` (Reduce Motion)
    /// freezes the flicker, the wander and the loose grains above the surface.
    static func forEachCell(size: CGSize, t: Double, envelope env: Double, still: Bool, history: [CGFloat],
                            _ body: (Cell) -> Void) {
        guard env > 0.005 else { return }
        let w = size.width
        let cols = Int((w - 8) / column)
        let x0 = (w - CGFloat(cols) * column) / 2
        let base = size.height - 6
        let c = centre(width: w, t: t, still: still)
        let frame = floor(t * 12)
        for ci in 0..<cols {
            let x = x0 + (CGFloat(ci) + 0.5) * column
            let hp = env * Double(peak) * shape(x: x, width: w, t: t, still: still, history: history)
            let floorGlow = env * exp(-pow(Double((x - c) / (w * 0.33)), 8))
            for r in 0..<rows {
                let yc = (Double(r) + 0.5) * Double(row)
                let d = hp - yc
                var lv = d > 0 ? GlyphMath.clamp01(d / (30 * max(0.45, env)) + 0.3) : -1
                if r == 0, floorGlow > 0.2 { lv = max(lv, 0.18 + 0.3 * floorGlow) }
                let alpha: Double
                if lv < 0 {
                    // A few loose grains float just above the surface.
                    if d < -14 || still || abs(x - c) > w * 0.34 { continue }
                    if GlyphMath.noise(Double(ci * rows + r), floor(t * 9), 3) > 0.1 * env { continue }
                    lv = 0.05
                    alpha = 0.32 * env
                } else {
                    let n = still ? 0.7 : GlyphMath.noise(Double(ci), Double(r), frame)
                    if r > 0, n < 0.1 * (1 - lv) { continue }
                    lv = GlyphMath.clamp01(lv * (0.75 + 0.4 * n))
                    alpha = (0.22 + 0.78 * lv) * min(1, env * 3)
                }
                body(Cell(x: x, y: base - CGFloat(yc) + 2, glyph: glyph(level: lv, column: ci, row: r, t: t, still: still),
                          alpha: alpha))
            }
        }
    }

    /// The character for a cell: its tier follows the level, and each cell re-rolls about 12 times a
    /// second on its own beat, so the pile reads as loose grains, not a solid shape.
    static func glyph(level: Double, column ci: Int, row r: Int, t: Double, still: Bool) -> Int {
        let tier = level < 0.12 ? 0 : level < 0.38 ? 1 : level < 0.62 ? 2 : 3
        let beat = still ? 0 : floor(t * 12 + GlyphMath.noise(Double(ci), Double(r), 5))
        let pick = Int(GlyphMath.noise(Double(ci), Double(r) + 0.5, beat) * Double(tiers[tier].count))
        return tierStart[tier] + min(pick, tiers[tier].count - 1)
    }
}

// MARK: - Sparks

/// Grains that peel off the mound and stream to a newly recognized word. Each spark is a pure function of
/// the word's id and arrival, so nothing is stored per frame.
enum GlyphSparks {
    struct Spark: Equatable {
        let head: CGPoint
        /// A point a little behind the head while in flight, for the streak.
        let tail: CGPoint?
        let size: CGFloat
        let alpha: Double
    }

    static func count(for word: String) -> Int { min(30, 14 + 2 * word.count) }

    /// Seconds after arrival until the word's last spark has faded.
    static let lifetime: TimeInterval = 0.3 + 0.64 * 1.45

    static func forEachSpark(of word: GlyphWord, target: CGRect, size: CGSize, now: TimeInterval, startedAt: TimeInterval,
                             _ body: (Spark) -> Void) {
        guard word.flies, now >= word.arrival, now < word.arrival + lifetime else { return }
        let id = Double(word.id)
        let base = size.height - 6
        for k in 0..<count(for: word.text) {
            func n(_ salt: Double) -> Double { GlyphMath.noise(id, Double(k), salt) }
            let born = word.arrival + 0.3 * n(1)
            let duration = 0.42 + 0.22 * n(2)
            let u = (now - born) / duration
            guard u >= 0, u <= 1.45 else { continue }
            let bornT = born - startedAt
            let sx = GlyphMound.centre(width: size.width, t: bornT, still: false) + CGFloat(n(3) - 0.5) * size.width * 0.13
            let sy = base - CGFloat(0.5 * Double(GlyphMound.peak)
                * GlyphMound.shape(x: sx, width: size.width, t: bornT, still: false, history: [])) + 4
            let x1 = target.minX + CGFloat(n(4)) * target.width
            let y1 = target.midY + CGFloat(n(5) - 0.5) * target.height * 0.7
            let control = CGPoint(x: (sx + x1) / 2 + CGFloat(n(6) - 0.3) * 50, y: min(sy, y1) - 6 - CGFloat(n(7)) * 26)
            func at(_ v: Double) -> CGPoint {
                let q = v < 0.5 ? 4 * v * v * v : 1 - pow(-2 * v + 2, 3) / 2
                let a = 1 - q
                return CGPoint(x: CGFloat(a * a) * sx + CGFloat(2 * a * q) * control.x + CGFloat(q * q) * x1,
                               y: CGFloat(a * a) * sy + CGFloat(2 * a * q) * control.y + CGFloat(q * q) * y1)
            }
            // After landing, linger as a fading, trembling speck over the word.
            let fade = u <= 1 ? 1 : 1 - (u - 1) / 0.45
            var head = at(min(1, u))
            if u > 1 {
                let beat = floor(now * 30)
                head.x += CGFloat(GlyphMath.noise(id, Double(k), beat) - 0.5) * 1.6
                head.y += CGFloat(GlyphMath.noise(id, Double(k) + 0.5, beat) - 0.5) * 1.6
            }
            let tail = u > 0.04 && u < 1 ? at(max(0, u - 0.07)) : nil
            body(Spark(head: head, tail: tail, size: 1.5 + 1.1 * CGFloat(n(8)), alpha: 0.95 * fade))
        }
    }
}
