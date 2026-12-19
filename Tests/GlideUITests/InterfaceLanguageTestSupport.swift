import GlideCore
import XCTest

extension XCTestCase {
    /// Polish interface for a test that checks Polish texts, whatever language the Mac running it prefers.
    /// Afterwards the process is back on the system language, the state it starts in.
    ///
    /// Creating `AppSettings` with its own defaults sets the language again, by default to the Mac's: give it
    /// `preferredLanguages: ["pl-PL"]` in such a test.
    @MainActor
    func usePolishInterface() {
        AppLocalization.shared.setSelection(.polish)
        addTeardownBlock {
            MainActor.assumeIsolated { AppLocalization.shared.resetToSystem() }
        }
    }
}
