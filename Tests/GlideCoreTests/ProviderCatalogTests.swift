import XCTest
@testable import GlideCore

final class ProviderCatalogTests: XCTestCase {
    override func tearDown() {
        L10n.setSelection(.system)
        super.tearDown()
    }

    func testFivePathsCoverAllExistingIntegrationsExactlyOnce() {
        XCTAssertEqual(ProviderCatalogPath.allCases, [.account, .openCode, .local, .apiKey, .customServer])

        let catalogIDs = ProviderCatalog.entries.map(\.id)
        XCTAssertEqual(Set(catalogIDs).count, catalogIDs.count, "Catalog must not duplicate any provider")

        let expectedIDs = Set(ModelPreset.all.map(\.id) + [ProviderCatalog.claudeProviderID])
        XCTAssertEqual(Set(catalogIDs), expectedIDs, "Catalog must match ModelPreset.all + Claude Code exactly")

        // Custom OpenAI and Anthropic servers both live in the fifth path.
        let customIDs = ProviderCatalog.entries(in: .customServer).map(\.id)
        XCTAssertEqual(customIDs, ["custom-openai", "custom"])

        // Every path has at least one entry and localized metadata in both EN and PL.
        for lang in [ResolvedInterfaceLanguage.english, .polish] {
            L10n.withLanguage(lang) {
                for path in ProviderCatalogPath.allCases {
                    XCTAssertFalse(path.title.isEmpty, "Empty title for \(path) in \(lang)")
                    XCTAssertFalse(path.subtitle.isEmpty, "Empty subtitle for \(path) in \(lang)")
                    XCTAssertFalse(ProviderCatalog.entries(in: path).isEmpty, "Empty path \(path)")
                }
                for entry in ProviderCatalog.entries {
                    XCTAssertFalse(entry.localizedTitle.isEmpty, "Empty entry title for \(entry.id) in \(lang)")
                    XCTAssertFalse(entry.localizedSummary.isEmpty, "Empty summary for \(entry.id) in \(lang)")
                }
            }
        }
    }

    func testImageSupportSummaryDoesNotOverclaimVisionAndDistinguishesModes() {
        L10n.setSelection(.english)

        let claude = AIImageSupportSummary.evaluate(
            providerID: ProviderCatalog.claudeProviderID,
            modelName: "sonnet",
            imageModeRaw: "automatic"
        )
        XCTAssertEqual(claude.kind, .confirmed)

        let textOnlyModel = AIImageSupportSummary.evaluate(
            providerID: "deepseek",
            modelName: "deepseek-flash",
            imageModeRaw: "automatic"
        )
        XCTAssertEqual(textOnlyModel.kind, .textOnly)
        XCTAssertTrue(textOnlyModel.detail.contains("deepseek-flash"))

        let disabledByUser = AIImageSupportSummary.evaluate(
            providerID: "openai",
            modelName: "gpt-5.4-mini",
            imageModeRaw: "never"
        )
        XCTAssertEqual(disabledByUser.kind, .textOnly)

        // Absence from `textOnlyModels` must report unconfirmed automatic fallback, never a firm vision guarantee.
        let unknownVision = AIImageSupportSummary.evaluate(
            providerID: "custom-openai",
            modelName: "my-model",
            imageModeRaw: "automatic"
        )
        XCTAssertEqual(unknownVision.kind, .automaticWithFallback)

        let always = AIImageSupportSummary.evaluate(
            providerID: "openai",
            modelName: "gpt-5.4-mini",
            imageModeRaw: "always"
        )
        XCTAssertEqual(always.kind, .confirmed)

        // Polish localization differs cleanly.
        let plTitle = L10n.withLanguage(.polish) {
            AIImageSupportSummary.evaluate(
                providerID: "custom-openai",
                modelName: "my-model",
                imageModeRaw: "automatic"
            ).title
        }
        XCTAssertNotEqual(plTitle, unknownVision.title)
    }
}
