import Foundation
import XCTest
@testable import Glide

final class VersionConsistencyTests: XCTestCase {
    private var tempDirs: [URL] = []

    private static var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    override func tearDown() {
        for dir in tempDirs { try? FileManager.default.removeItem(at: dir) }
        tempDirs = []
        super.tearDown()
    }

    private func makeBundle(shortVersion: String?) throws -> Bundle {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("glide-version-bundle-\(UUID().uuidString)", isDirectory: true)
        let bundleURL = root.appendingPathComponent("VersionTest.bundle", isDirectory: true)
        let contentsURL = bundleURL.appendingPathComponent("Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: contentsURL, withIntermediateDirectories: true)
        tempDirs.append(root)

        var plist: [String: Any] = [
            "CFBundleIdentifier": "app.glide.tests.version",
            "CFBundleName": "VersionTest",
            "CFBundlePackageType": "BNDL",
        ]
        if let shortVersion {
            plist["CFBundleShortVersionString"] = shortVersion
        }
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: contentsURL.appendingPathComponent("Info.plist"))
        return try XCTUnwrap(Bundle(url: bundleURL))
    }

    func testBrandVersionStringReadsBundleInfoAndFallsBackToDev() throws {
        let bundled = try makeBundle(shortVersion: "0.4.1")
        XCTAssertEqual(Brand.versionString(in: bundled), "0.4.1")

        let unbundled = try makeBundle(shortVersion: nil)
        XCTAssertEqual(Brand.versionString(in: unbundled), "dev")

        let blank = try makeBundle(shortVersion: "   ")
        XCTAssertEqual(Brand.versionString(in: blank), "dev")
    }

    func testBuildScriptMainAndChangelogVersionsAreConsistent() throws {
        let buildScript = try String(
            contentsOf: Self.repoRoot.appendingPathComponent("scripts/build_app.sh"),
            encoding: .utf8
        )
        let versionLine = try XCTUnwrap(
            buildScript
                .components(separatedBy: .newlines)
                .first { $0.hasPrefix("VERSION=\"") && $0.hasSuffix("\"") }
        )
        let scriptVersion = String(versionLine.dropFirst("VERSION=\"".count).dropLast())
        XCTAssertFalse(scriptVersion.isEmpty)
        XCTAssertTrue(
            buildScript.contains("<key>CFBundleShortVersionString</key>")
                && buildScript.contains("<string>$VERSION</string>"),
            "scripts/build_app.sh must write $VERSION to CFBundleShortVersionString"
        )

        let buildLine = try XCTUnwrap(
            buildScript
                .components(separatedBy: .newlines)
                .first { $0.hasPrefix("BUILD_NUMBER=\"") && $0.hasSuffix("\"") }
        )
        let buildNumber = String(buildLine.dropFirst("BUILD_NUMBER=\"".count).dropLast())
        XCTAssertNotNil(Int(buildNumber), "BUILD_NUMBER must be an integer, got '\(buildNumber)'")
        XCTAssertTrue(
            buildScript.contains("<key>CFBundleVersion</key>")
                && buildScript.contains("<string>$BUILD_NUMBER</string>"),
            "scripts/build_app.sh must write $BUILD_NUMBER to CFBundleVersion"
        )

        let mainSwift = try String(
            contentsOf: Self.repoRoot.appendingPathComponent("Sources/Glide/App/main.swift"),
            encoding: .utf8
        )
        XCTAssertTrue(mainSwift.contains("Brand.versionString()"), "main.swift must use Brand.versionString()")
        XCTAssertFalse(mainSwift.contains("0.3.1"), "main.swift must not keep stale hardcoded version 0.3.1")

        let changelog = try String(
            contentsOf: Self.repoRoot.appendingPathComponent("CHANGELOG.md"),
            encoding: .utf8
        )
        let hasSection = changelog
            .components(separatedBy: .newlines)
            .contains { $0.hasPrefix("## \(scriptVersion)") }
        XCTAssertTrue(hasSection, "CHANGELOG.md must contain a '## \(scriptVersion)' section matching build_app.sh")
    }
}
