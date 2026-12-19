import XCTest
@testable import GlideCore

final class ProductNameTests: XCTestCase {

    /// The new name, its five likely Polish transcripts, and the old name people still say.
    private let names = ["Hyperglide", "hyper glide", "hajperglajd", "hajper glajd", "hiperglajd", "Glide", "glajd"]

    func testEverySpokenFormBecomesTheOneWordPhraseTablesUse() {
        for form in ProductName.spokenForms {
            let words = form.split(separator: " ").map(String.init)
            XCTAssertEqual(ProductName.canonicalized(["ukryj", "pasek"] + words), ["ukryj", "pasek", "hyperglide"], form)
            XCTAssertEqual(ProductName.canonicalized(words + ["ukryj"]), ["hyperglide", "ukryj"], form)
        }
        for other in [[], ["hyper"], ["hajper", "pasek"], ["gliding"], ["glidera", "na"], ["ustawienia", "systemowe"]] {
            XCTAssertEqual(ProductName.canonicalized(other), other)
        }
    }

    func testAddressingTheAppByAnyNameKeepsCommandsInstant() {
        for name in names {
            for input in ["Hej \(name), uruchom Notes.", "hey \(name) open Notes", "\(name), otwórz Notes", "\(name) otwórz Notes"] {
                XCTAssertEqual(InstantCommands.actions(for: input), [.open("Notes")], input)
            }
            XCTAssertEqual(InstantCommands.actions(for: "Hej \(name), przewiń w dół"), [.scroll(nil, dx: 0, dy: 5)], name)
        }
        for control in ["hej hyper uruchom Notes", "hyperglide to fajna nazwa", "hej hajper, uruchom Notes"] {
            XCTAssertNil(InstantCommands.actions(for: control), control)
        }
    }

    func testTheModelIntroducesItselfWithTheNewName() {
        let prompt = SystemPrompt.build()
        XCTAssertTrue(prompt.contains("You are Hyperglide, a real-time assistant"))
        XCTAssertNil(prompt.range(of: #"\bGlide\b"#, options: .regularExpression))
    }

    /// Hyperglide has its own bundle id and data folders; the executable and internal agent ids stay `glide`/`Glide`.
    func testDataLocationsUseHyperglideIdentity() {
        XCTAssertTrue(PerfTrace.standardFile.path.hasSuffix("/Library/Caches/Hyperglide/perf-metrics.jsonl"))
        XCTAssertEqual(RenameMigration.newBundleID, "app.hyperglide.mac")
        XCTAssertEqual(RenameMigration.newSupportFolder, "Hyperglide")
        XCTAssertEqual(RenameMigration.newCachesFolder, "Hyperglide")
        XCTAssertEqual(RenameMigration.oldDefaultsDomain, "app.glide.mac")
        XCTAssertEqual(RenameMigration.defaultsDoneKey, "migration.renamedFromGlide.defaults")
        XCTAssertEqual(RenameMigration.keychainDoneKey, "migration.renamedFromGlide.keychain")
        XCTAssertTrue(OpenCodeCLI.supportDirectory().path.hasSuffix("/Library/Application Support/Hyperglide/OpenCode"))
        XCTAssertTrue(ClaudeCLI.workspaceDirectory().path.hasSuffix("/Library/Application Support/Hyperglide/workspace"))
        XCTAssertEqual(OpenCodeCLI.agentName, "glide")
        XCTAssertEqual(CodexAppServer.clientInfo["name"] as? String, "glide")
    }
}
