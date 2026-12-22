import GlideCore
import XCTest
@testable import Glide

/// What `AppLauncher` takes for a web page, also for loading it in the browser's current tab. Only the
/// static classification: nothing opens, no app or browser is touched.
@MainActor
final class AppLauncherAddressTests: XCTestCase {

    /// B05/B19: a file name is never sent to the domain of the same name.
    func testFileNamesNeverBecomeWebPages() {
        for name in ["raport.pub", "raport.pdf", "README.md", "main.swift", "zdjecie.PNG", "notatki.txt", "dane.json",
                     "umowa.docx", "install.sh", "clip.mov", "paczka.zip", "\"README.md\""] {
            XCTAssertNil(AppLauncher.webURL(for: name), name)
        }
    }

    func testRealAddressesStillOpenAsWebPages() {
        let cases: [(String, String)] = [
            ("github.com", "https://github.com"),
            ("github.com/x/README.md", "https://github.com/x/README.md"),
            ("https://readme.md", "https://readme.md"),
            ("claude.ai", "https://claude.ai"),
            ("wp.pl", "https://wp.pl"),
            ("zoom.us", "https://zoom.us"),
            ("localhost:3000", "http://localhost:3000"),
        ]
        for (target, expected) in cases {
            XCTAssertEqual(AppLauncher.webURL(for: target)?.absoluteString, expected, target)
        }
        XCTAssertNil(AppLauncher.webURL(for: "Slack.app"), "an app bundle name")
    }
}
