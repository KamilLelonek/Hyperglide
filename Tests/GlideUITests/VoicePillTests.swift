import SwiftUI
import XCTest
@testable import Glide

@MainActor
final class VoicePillTests: XCTestCase {
    func testQuietAndInvalidInputStayAtRest() {
        let silence = VoicePill.heights([])
        XCTAssertEqual(silence, Array(repeating: 2.5, count: 21))
        XCTAssertEqual(VoicePill.heights([0, -1, .infinity, .nan]), silence)
    }

    func testBarsFollowRecentSpeechAndAlwaysFit() {
        let meter = CommandPanelVoiceMeter()
        meter.update(1)
        let first = VoicePill.heights(meter.history)
        XCTAssertEqual(first.max(), first[9])
        XCTAssertGreaterThan(first[9], first[1])
        meter.update(0)
        let second = VoicePill.heights(meter.history)
        XCTAssertGreaterThan(second[7], first[7])
        XCTAssertLessThan(second[9], first[9])
        XCTAssertLessThan(VoicePill.heights(Array(repeating: 2, count: 7)).max()!, VoicePill.size.height)
        meter.reset()
        XCTAssertEqual(VoicePill.heights(meter.history), VoicePill.heights([]))
    }

    func testMeterHasTheSameCompactFootprintOnBothAppearances() {
        let meter = CommandPanelVoiceMeter()
        for appearance in [ColorScheme.light, ColorScheme.dark] {
            let view = NSHostingView(rootView: VoicePill(meter: meter, finish: {}).environment(\.colorScheme, appearance))
            XCTAssertEqual(view.fittingSize, VoicePill.size)
            meter.update(0.9)
            XCTAssertEqual(view.fittingSize, VoicePill.size)
        }
    }
}
