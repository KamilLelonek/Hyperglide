import AppKit
import SwiftUI
import XCTest
@testable import Glide

/// The ⌘D dictation card as a view: a fixed footprint, and a real offscreen render of its states from a
/// synthetic transcript and meter history, on light and dark backgrounds. The contact sheet goes to
/// GLYPH_DICTATION_PNG, or /private/tmp/glyph-dictation-states.png.
@MainActor
final class GlyphDictationViewTests: XCTestCase {
    private let loud: [CGFloat] = [0.72, 0.66, 0.6, 0.55, 0.48, 0.42, 0.35]
    private let quiet: [CGFloat] = [0.06, 0.05, 0.07, 0.05, 0.04, 0.05, 0.06]
    private let start: TimeInterval = 1_000

    func testFixedFootprintOnBothAppearancesAndWithLongText() {
        let meter = CommandPanelVoiceMeter()
        let long = String(repeating: "Przypomnij mi jutro wysłać klientowi raport kwartalny ", count: 12)
        for scheme in [ColorScheme.light, ColorScheme.dark] {
            for text in ["", "Przypomnij mi", long] {
                let view = NSHostingView(rootView: GlyphDictationView(transcript: text, meter: meter, finish: {})
                    .environment(\.colorScheme, scheme))
                XCTAssertEqual(view.fittingSize, GlyphDictationView.size)
            }
        }
        XCTAssertEqual(GlyphDictationView.size, CGSize(width: 440, height: 136))
    }

    // MARK: Render

    private struct Shot {
        let name: String
        let image: CGImage
    }

    private func render(_ still: GlyphDictationStill) throws -> CGImage {
        let renderer = ImageRenderer(content: still)
        renderer.scale = 2
        return try XCTUnwrap(renderer.cgImage, "ImageRenderer produced no image")
    }

    /// The take as the recognizer would feed it, one update at a time.
    private func dictate(_ updates: [(TimeInterval, String)], into engine: GlyphDictationEngine) {
        engine.sync("", now: start)
        for (offset, text) in updates { engine.sync(text, now: start + offset) }
    }

    private func states() throws -> [Shot] {
        var shots: [Shot] = []

        let empty = GlyphDictationEngine()
        empty.sync("", now: start)
        shots.append(Shot(name: "pusty, cisza", image: try render(
            GlyphDictationStill(engine: empty, transcript: "", history: quiet, now: start + 2.4))))

        let flying = GlyphDictationEngine()
        let flyingText = "Przypomnij mi jutro wysłać klientowi"
        dictate([(1.0, "Przypomnij mi jutro"), (2.0, flyingText)], into: flying)
        shots.append(Shot(name: "mówi, słowa w locie", image: try render(
            GlyphDictationStill(engine: flying, transcript: flyingText, history: loud, now: start + 2.32))))

        let sentence = "Przypomnij mi jutro wysłać klientowi raport kwartalny, potem umów spokojną rozmowę z zespołem "
            + "na piątek rano i dopisz do notatki, że prezentację trzeba skrócić o połowę, bo w zeszłym tygodniu "
            + "nikt nie dotrwał do końca, a na koniec sprawdź, czy faktura za grudzień już wyszła"
        let tokens = GlyphTranscript.tokens(sentence)
        let long = GlyphDictationEngine()
        dictate(stride(from: 3, through: tokens.count, by: 3).enumerated().map { index, count in
            (1.0 + Double(index) * 0.5, tokens.prefix(count).joined(separator: " "))
        }, into: long)
        let longText = tokens.prefix(tokens.count / 3 * 3).joined(separator: " ")
        shots.append(Shot(name: "długa fraza, najnowszy wycinek", image: try render(
            GlyphDictationStill(engine: long, transcript: longText, history: loud, now: start + 16))))

        let fixed = GlyphDictationEngine()
        dictate([(1.0, "Wyślij to do Marka"), (2.5, "Wyślij plik do Marka")], into: fixed)
        shots.append(Shot(name: "poprawka słowa", image: try render(
            GlyphDictationStill(engine: fixed, transcript: "Wyślij plik do Marka", history: quiet, now: start + 2.6))))

        let reduced = GlyphDictationEngine()
        dictate([(1.0, "Przypomnij mi jutro"), (2.0, flyingText)], into: reduced)
        shots.append(Shot(name: "Reduce Motion", image: try render(
            GlyphDictationStill(engine: reduced, transcript: flyingText, history: loud, now: start + 2.32, reduceMotion: true))))

        let finishing = GlyphDictationEngine()
        dictate([(1.0, "Gotowe, wyślij")], into: finishing)
        finishing.finish(at: start + 7.2)
        shots.append(Shot(name: "stop, kończę", image: try render(
            GlyphDictationStill(engine: finishing, transcript: "Gotowe, wyślij", history: quiet, now: start + 8.4))))
        return shots
    }

    func testOffscreenRenderOfRealStates() throws {
        let shots = try states()
        let byName = Dictionary(uniqueKeysWithValues: shots.map { ($0.name, Pixels($0.image)) })
        for shot in shots {
            XCTAssertEqual(shot.image.width, 880, shot.name)
            XCTAssertEqual(shot.image.height, 272, shot.name)
        }

        let mound = CGRect(x: 120, y: 92, width: 220, height: 38)
        let text = GlyphDictationStyle.textFrame
        let silent = try XCTUnwrap(byName["pusty, cisza"])
        let speaking = try XCTUnwrap(byName["mówi, słowa w locie"])
        let long = try XCTUnwrap(byName["długa fraza, najnowszy wycinek"])

        for (name, pixels) in byName {
            XCTAssertLessThan(pixels.alpha(at: CGPoint(x: 1, y: 1)), 0.05, "\(name): rounded corner is clear")
            XCTAssertGreaterThan(pixels.alpha(at: CGPoint(x: 220, y: 7)), 0.99, "\(name): card is opaque")
            XCTAssertLessThan(pixels.luma(at: CGPoint(x: 220, y: 7)), 0.2, "\(name): graphite card")
        }
        XCTAssertGreaterThan(silent.bright(in: mound, above: 0.35), 0, "silence still shimmers")
        XCTAssertGreaterThan(speaking.bright(in: mound, above: 0.45), silent.bright(in: mound, above: 0.45) * 2,
                             "the mound swells with the voice")
        XCTAssertGreaterThan(long.bright(in: text, above: 0.7), 0.03, "long text fills the window")
        XCTAssertLessThan(silent.bright(in: text, above: 0.7), 0.005, "only the muted placeholder when empty")

        // 50 ms after "wysłać klientowi" is heard its sparks are still down in the mound: with motion the two
        // words are not shown yet, with Reduce Motion they are.
        let firstLine = CGRect(x: text.minX, y: text.minY, width: text.width, height: GlyphDictationStyle.lineHeight)
        var lines: [Double] = []
        for reduce in [false, true] {
            let engine = GlyphDictationEngine()
            dictate([(1.0, "Przypomnij mi jutro"), (2.0, "Przypomnij mi jutro wysłać klientowi")], into: engine)
            let pixels = Pixels(try render(GlyphDictationStill(engine: engine, transcript: "Przypomnij mi jutro wysłać klientowi",
                                                              history: loud, now: start + 2.05, reduceMotion: reduce)))
            lines.append(pixels.bright(in: firstLine, above: 0.7))
        }
        XCTAssertGreaterThan(lines[1], lines[0] * 1.3, "Reduce Motion shows the words without waiting for the flight")

        let url = URL(fileURLWithPath: ProcessInfo.processInfo.environment["GLYPH_DICTATION_PNG"]
            ?? "/private/tmp/glyph-dictation-states.png")
        try Self.contactSheet(shots).write(to: url)
        print("glyph dictation states: \(url.path)")
    }

    /// Every state on a light and a dark backdrop, labelled.
    private static func contactSheet(_ shots: [Shot]) throws -> Data {
        let scale: CGFloat = 2
        let pad: CGFloat = 24
        let label: CGFloat = 20
        let cell = CGSize(width: GlyphDictationStyle.size.width + 2 * pad, height: GlyphDictationStyle.size.height + 2 * pad + label)
        let width = Int(cell.width * 2 * scale)
        let height = Int(cell.height * CGFloat(shots.count) * scale)
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let backdrops = [NSColor(srgbRed: 0.94, green: 0.94, blue: 0.95, alpha: 1), NSColor(srgbRed: 0.07, green: 0.07, blue: 0.08, alpha: 1)]
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        context.scaleBy(x: scale, y: scale)
        for (row, shot) in shots.enumerated() {
            let top = CGFloat(shots.count - row) * cell.height
            for (column, backdrop) in backdrops.enumerated() {
                let origin = CGPoint(x: CGFloat(column) * cell.width, y: top - cell.height)
                context.setFillColor(backdrop.cgColor)
                context.fill(CGRect(origin: origin, size: cell))
                context.draw(shot.image, in: CGRect(x: origin.x + pad, y: origin.y + pad,
                                                    width: GlyphDictationStyle.size.width, height: GlyphDictationStyle.size.height))
                let ink = column == 0 ? NSColor(white: 0.3, alpha: 1) : NSColor(white: 0.7, alpha: 1)
                (shot.name as NSString).draw(at: CGPoint(x: origin.x + pad, y: top - pad - 4),
                                             withAttributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: ink])
            }
        }
        NSGraphicsContext.restoreGraphicsState()
        let image = try XCTUnwrap(context.makeImage())
        return try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
    }
}

/// RGBA pixels of a 2× render, addressed in card points from the top left.
private struct Pixels {
    let width: Int
    let height: Int
    let data: [UInt8]
    let scale: CGFloat = 2

    init(_ image: CGImage) {
        width = image.width
        height = image.height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        bytes.withUnsafeMutableBytes { buffer in
            let context = CGContext(data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                                    bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            context?.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        data = bytes
    }

    private func offset(_ point: CGPoint) -> Int? {
        let x = Int(point.x * scale)
        let y = Int(point.y * scale)
        guard x >= 0, x < width, y >= 0, y < height else { return nil }
        return (y * width + x) * 4
    }

    func alpha(at point: CGPoint) -> Double {
        guard let i = offset(point) else { return 0 }
        return Double(data[i + 3]) / 255
    }

    func luma(at point: CGPoint) -> Double {
        guard let i = offset(point) else { return 0 }
        return (0.2126 * Double(data[i]) + 0.7152 * Double(data[i + 1]) + 0.0722 * Double(data[i + 2])) / 255
    }

    /// Share of pixels in `rect` brighter than `threshold`.
    func bright(in rect: CGRect, above threshold: Double) -> Double {
        var hits = 0
        var total = 0
        var y = rect.minY
        while y < rect.maxY {
            var x = rect.minX
            while x < rect.maxX {
                total += 1
                if luma(at: CGPoint(x: x, y: y)) > threshold { hits += 1 }
                x += 0.5
            }
            y += 0.5
        }
        return total == 0 ? 0 : Double(hits) / Double(total)
    }
}
