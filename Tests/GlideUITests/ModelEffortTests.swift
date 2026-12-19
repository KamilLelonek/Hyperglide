import XCTest
import GlideCore
@testable import Glide

/// The reasoning level the command bar offers and what reaches the model's configuration.
@MainActor
final class ModelEffortTests: XCTestCase {
    private var suite = ""
    private var defaults: UserDefaults!
    private var settings: AppSettings!
    private var keys: APIKeyStore!

    override func setUp() {
        super.setUp()
        suite = "app.glide.tests.effort.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)!
        settings = AppSettings(defaults: defaults)
        keys = APIKeyStore()
        keys.usesKeychain = false
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        settings = nil
        defaults = nil
        keys = nil
        super.tearDown()
    }

    // MARK: Claude Code

    func testClaudeUsesTheSharedEffortSetting() {
        settings.model = "sonnet"
        settings.effort = "medium"
        XCTAssertEqual(settings.effortOptions, ["low", "medium", "high"])
        XCTAssertEqual(settings.selectedEffort, "medium")

        settings.selectedEffort = "high"
        XCTAssertEqual(settings.effort, "high", "the bar writes Claude Code's own setting")
        XCTAssertEqual(settings.agentSettings.effort, "high", "the snapshot the agent launches the CLI with")

        settings.selectedEffort = "ultra"
        XCTAssertEqual(settings.effort, "high", "a level Claude Code isn't offered is ignored")
    }

    func testClaudeKeepsAnUnusualSavedLevelVisible() {
        settings.model = "opus"
        settings.effort = "max"
        XCTAssertEqual(settings.effortOptions, ["low", "medium", "high", "max"])
        XCTAssertEqual(settings.selectedEffort, "max")
    }

    // MARK: Codex

    func testCodexLevelsComeFromTheCatalogPerModel() {
        settings.model = "codex/gpt-6.3-astra"
        XCTAssertEqual(settings.effortOptions, ["low", "medium", "high", "xhigh", "max", "ultra", "persistent"])
        XCTAssertEqual(settings.selectedEffort, "low", "Codex starts at low, whatever Claude Code uses")

        settings.model = "codex/gpt-6.2-sol"
        XCTAssertEqual(settings.effortOptions, ["low", "medium", "high", "xhigh", "max", "ultra"])
        settings.model = "codex/gpt-6-luna"
        XCTAssertEqual(settings.effortOptions, ["low", "medium", "high", "xhigh", "max"])
    }

    func testCodexRemembersALevelPerModelAndLeavesClaudeAlone() {
        settings.effort = "medium"
        settings.model = "codex/gpt-6.3-astra"
        settings.selectedEffort = "xhigh"
        settings.model = "codex/gpt-6.2-sol"
        XCTAssertEqual(settings.selectedEffort, "low", "each model has its own level")
        settings.selectedEffort = "high"
        settings.model = "codex/gpt-6.3-astra"
        XCTAssertEqual(settings.selectedEffort, "xhigh")
        XCTAssertEqual(settings.effort, "medium", "Claude Code's effort is untouched")

        let reloaded = AppSettings(defaults: defaults)
        XCTAssertEqual(reloaded.reasoningEffort(for: "codex/gpt-6.3-astra"), "xhigh", "kept across launches")
        XCTAssertEqual(reloaded.reasoningEffort(for: "codex/gpt-6.2-sol"), "high")
    }

    func testCodexRefusesLevelsTheModelDoesNotTake() {
        settings.model = "codex/gpt-6-luna"
        settings.selectedEffort = "persistent"
        XCTAssertEqual(settings.selectedEffort, "low")
        settings.selectedEffort = "bogus"
        XCTAssertEqual(settings.selectedEffort, "low")
    }

    func testUnknownCodexModelAndOtherAPIsOfferNoLevel() {
        settings.model = "codex/gpt-6.4-preview"
        XCTAssertEqual(settings.effortOptions, [])
        XCTAssertEqual(settings.selectedEffort, "")
        settings.selectedEffort = "high"
        XCTAssertEqual(settings.selectedEffort, "")
        XCTAssertEqual(settings.selectedAPIConfig(keys: keys)?.reasoningEffort, "low", "the preset's level stays")

        for id in ["openai/gpt-6.3-astra", "openai/gpt-5.4-mini", "gemini/gemini-3.8-flash", "openrouter/deepseek/deepseek-v4.1-flash"] {
            settings.model = id
            XCTAssertEqual(settings.effortOptions, [], id)
            XCTAssertEqual(settings.selectedEffort, "", id)
        }
    }

    func testOpenAIAPIConfigKeepsItsPresetLevel() {
        settings.model = "codex/gpt-6.3-astra"
        settings.selectedEffort = "max"
        settings.model = "openai/gpt-6.3-astra"
        settings.selectedEffort = "high"
        let config = settings.apiModelConfig(for: "openai/gpt-6.3-astra", apiKey: "sk-test")
        XCTAssertEqual(config?.reasoningEffort, "low", "the Codex level never leaks into the OpenAI API")
    }

    // MARK: What reaches the configuration

    func testCodexConfigCarriesTheLevelPickedJustBeforeSending() throws {
        settings.model = "codex/gpt-6.3-astra"
        XCTAssertEqual(try XCTUnwrap(settings.selectedAPIConfig(keys: keys)).reasoningEffort, "low")
        settings.selectedEffort = "persistent"
        // No debounce in between: the next turn reads the configuration as it is now.
        XCTAssertEqual(try XCTUnwrap(settings.selectedAPIConfig(keys: keys)).reasoningEffort, "persistent")
        settings.model = "codex/gpt-6.2-sol"
        XCTAssertEqual(try XCTUnwrap(settings.selectedAPIConfig(keys: keys)).reasoningEffort, "low")
    }

    func testRunningTaskKeepsItsProviderAndLevel() throws {
        settings.model = "codex/gpt-6.3-astra"
        settings.selectedEffort = "high"
        let launched = try XCTUnwrap(settings.selectedAPIConfig(keys: keys))
        settings.model = "sonnet"
        let pinned = AppSettings.pinnedConfig(launched, presetID: "codex") { _, _ in XCTFail("no key read for Codex"); return "" }
        XCTAssertEqual(pinned.backend, .codex)
        XCTAssertEqual(pinned.model, "gpt-6.3-astra")
        XCTAssertEqual(pinned.reasoningEffort, "high")
    }

    func testChangesPublisherFiresForModelAndLevels() async {
        var fired = 0
        let token = settings.modelAndEffortChanges.sink { fired += 1 }
        settings.model = "codex/gpt-6.3-astra"
        settings.selectedEffort = "medium"
        settings.model = "sonnet"
        settings.selectedEffort = "high"
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(fired, 4)
        token.cancel()
    }

    // MARK: Names

    func testDisplayNamesAreTheModelsOwnNames() {
        L10n.setSelection(.english)
        defer { L10n.setSelection(.system) }
        XCTAssertEqual(ModelChoice.displayName(for: "haiku"), "Haiku 5.5")
        XCTAssertEqual(ModelChoice.displayName(for: "sonnet"), "Sonnet 5.5")
        XCTAssertEqual(ModelChoice.displayName(for: "opus"), "Opus 5.5")
        XCTAssertEqual(ModelChoice.named("sonnet").tier, "Balanced")
        XCTAssertEqual(ModelChoice.displayName(for: "codex/gpt-6.3-astra"), "GPT-6.3 Astra")
        XCTAssertEqual(ModelChoice.displayName(for: "codex/gpt-6-luna"), "GPT-6 Luna")
        XCTAssertEqual(ModelChoice.displayName(for: "openai/gpt-5.4-mini"), "GPT-5.4 Mini")
        XCTAssertEqual(ModelChoice.displayName(for: "minimax/DeepSeek-Flash"), "DeepSeek Flash")
        XCTAssertEqual(ModelChoice.displayName(for: "openrouter/deepseek/deepseek-v4.1-flash"), "deepseek-v4.1-flash")
        XCTAssertEqual(ModelChoice.named("sonnet").name, "Balanced", "Settings keeps its tier names")
    }

    func testLevelLabels() {
        XCTAssertEqual(ReasoningEffortLevel.label("xhigh"), "Extra high")
        XCTAssertEqual(ReasoningEffortLevel.label("medium"), "Medium")
        XCTAssertEqual(ReasoningEffortLevel.label("persistent"), "Persistent")
    }
}

/// Codex can be picked from the command bar without opening Settings first.
@MainActor
final class CodexMenuWithoutSettingsTests: XCTestCase {
    func testInstalledCodexIsListedBeforeItWasEverUsed() {
        let suite = "app.glide.tests.codex-menu.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults)
        let keys = APIKeyStore()
        keys.usesKeychain = false
        settings.model = "sonnet"

        let installed = settings.modelMenuSections(keys: keys, codexInstalled: true)
        XCTAssertEqual(installed.first?.id, AppSettings.claudeProviderID)
        let codex = installed.first { $0.id == "codex" }
        XCTAssertEqual(codex?.choices.first?.id, "codex/gpt-6.3-astra")
        XCTAssertEqual(codex?.choices.first?.displayName, "GPT-6.3 Astra")
        XCTAssertFalse(installed.contains { $0.id == "openai" }, "providers that need a key still wait for one")
        XCTAssertFalse(installed.contains { $0.id == "ollama" })

        let missing = settings.modelMenuSections(keys: keys, codexInstalled: false)
        XCTAssertFalse(missing.contains { $0.id == "codex" }, "no Codex entry that couldn't run")

        // Picking it from the bar is an ordinary model change: provider, model and its own level.
        settings.model = "codex/gpt-6.3-astra"
        XCTAssertEqual(settings.providerID, "codex")
        XCTAssertEqual(settings.selectedEffort, "low")
        XCTAssertTrue(settings.modelMenuSections(keys: keys, codexInstalled: false).contains { $0.id == "codex" })
    }
}
