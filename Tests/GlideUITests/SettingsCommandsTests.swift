import XCTest
@testable import Glide

@MainActor
final class SettingsCommandsTests: XCTestCase {
    /// Every phrase in the cheat sheet is one the real parsers run locally, as the command it claims.
    func testEveryCheatSheetPhraseIsARealLocalCommand() {
        for entry in SettingsCommandCatalog.allEntries {
            XCTAssertEqual(LocalCommand.recognize(entry.sample), entry.expected,
                           "„\(entry.sample)” should parse as \(entry.expected)")
            if entry.copyText == entry.phrase {
                // What lands on the clipboard works as said.
                XCTAssertEqual(LocalCommand.recognize(entry.copyText), entry.expected,
                               "Copied „\(entry.copyText)” should parse as \(entry.expected)")
            } else {
                // A prefix for dictated text: the copy plus any words is the same command.
                XCTAssertTrue(entry.sample.hasPrefix(entry.copyText), "\(entry.id) copy text is not a prefix of its sample")
                XCTAssertTrue(entry.phrase.hasSuffix("…"), "\(entry.id) should show where the dictated text goes")
            }
        }
    }

    func testCheatSheetCoversTheRequestedCommandsInPolish() {
        let phrases = Set(SettingsCommandCatalog.allEntries.map(\.phrase))
        for phrase in [
            "Przełącz na Astrę", "Wróć do Sonneta", "Ustaw poziom rozumowania na wysoki", "Otwórz T3 Code", "Wpisz w T3 Code: …",
            "Rozpocznij nagrywanie", "Dodaj marker", "Wstrzymaj nagrywanie", "Wznów nagrywanie",
            "Zakończ nagrywanie", "Włącz rozmowę", "Zakończ rozmowę", "Ukryj pasek", "Wyczyść adnotacje",
        ] {
            XCTAssertTrue(phrases.contains(phrase), "Missing „\(phrase)”")
        }
        let ids = SettingsCommandCatalog.allEntries.map(\.id)
        XCTAssertEqual(Set(ids).count, ids.count, "Entry ids must be unique")
        XCTAssertFalse(SettingsCommandCatalog.groups.contains { $0.entries.isEmpty })
    }

    func testOnlyStartingARecordingAsksForConfirmation() {
        let confirming = SettingsCommandCatalog.allEntries.filter(\.needsConfirmation)
        XCTAssertEqual(confirming.map(\.expected), [.screenStudio(.start)])
    }

    func testAstraEntryUsesTheAppsAstraModelID() {
        let astra = SettingsCommandCatalog.allEntries.first { $0.id == "astra" }
        XCTAssertEqual(astra?.expected, .glide(.selectModel(AppSettings.astraClipModelID)))
    }

    /// A click copies the text and shows a short note; nothing else happens and the note clears itself.
    func testCopyWritesTextShowsToastAndClearsIt() async throws {
        usePolishInterface()
        var written: [String] = []
        let clipboard = SettingsCommandClipboard(toastDuration: .milliseconds(50)) { written.append($0) }
        let marker = try XCTUnwrap(SettingsCommandCatalog.allEntries.first { $0.id == "marker" })
        let draft = try XCTUnwrap(SettingsCommandCatalog.allEntries.first { $0.id == "draftT3" })

        clipboard.copy(marker)
        XCTAssertEqual(written, ["Dodaj marker"])
        XCTAssertEqual(clipboard.lastCopiedID, "marker")
        XCTAssertTrue(clipboard.toast?.contains("Skopiowano") ?? false)

        clipboard.copy(draft)
        XCTAssertEqual(written, ["Dodaj marker", "Wpisz w T3 Code: "])
        XCTAssertEqual(clipboard.lastCopiedID, "draftT3")

        try await Task.sleep(for: .milliseconds(300))
        XCTAssertNil(clipboard.toast)
        XCTAssertNil(clipboard.lastCopiedID)
    }
}
