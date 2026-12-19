import AppKit
import GlideCore
import SwiftUI
import XCTest
@testable import Glide

@MainActor
final class EffortDialTests: XCTestCase {
    private let sevenOptions = ["low", "medium", "high", "xhigh", "max", "ultra", "persistent"]

    // MARK: - Clamping & Resolution

    func testClampedIndexBoundsAndEmptyOptions() {
        XCTAssertEqual(EffortDial.clampedIndex(0, count: 0), 0)
        XCTAssertEqual(EffortDial.clampedIndex(-5, count: 0), 0)
        XCTAssertEqual(EffortDial.clampedIndex(3, count: 0), 0)

        XCTAssertEqual(EffortDial.clampedIndex(-10, count: 1), 0)
        XCTAssertEqual(EffortDial.clampedIndex(4, count: 1), 0)

        XCTAssertEqual(EffortDial.clampedIndex(-1, count: 7), 0)
        XCTAssertEqual(EffortDial.clampedIndex(0, count: 7), 0)
        XCTAssertEqual(EffortDial.clampedIndex(4, count: 7), 4)
        XCTAssertEqual(EffortDial.clampedIndex(99, count: 7), 6)
    }

    func testResolvedIndexMatchesExactCaseInsensitiveAndFallsBackToZero() {
        XCTAssertEqual(EffortDial.resolvedIndex(selected: "xhigh", in: sevenOptions), 3)
        XCTAssertEqual(EffortDial.resolvedIndex(selected: "  ULTRA ", in: sevenOptions), 5)
        XCTAssertEqual(EffortDial.resolvedIndex(selected: "unknown", in: sevenOptions), 0)
        XCTAssertEqual(EffortDial.resolvedIndex(selected: "medium", in: []), 0)
    }

    func testStepIndexClampsAtEnds() {
        XCTAssertEqual(EffortDial.stepIndex(from: 0, delta: -1, count: 5), 0)
        XCTAssertEqual(EffortDial.stepIndex(from: 4, delta: 1, count: 5), 4)
        XCTAssertEqual(EffortDial.stepIndex(from: 2, delta: 1, count: 5), 3)
        XCTAssertEqual(EffortDial.stepIndex(from: 0, delta: 1, count: 1), 0)
        XCTAssertEqual(EffortDial.stepIndex(from: 0, delta: 1, count: 0), 0)
    }

    // MARK: - Positions & Geometry (1..7 Options)

    func testNormalizedPositionsAndTicksForOneToSevenOptions() {
        let trackWidth: CGFloat = 272
        let knob = EffortDial.knobDiameter

        // Single option centers on the track
        XCTAssertEqual(EffortDial.normalizedPosition(forIndex: 0, count: 1), 0.5, accuracy: 0.001)
        let singleTicks = EffortDial.tickPositions(count: 1, trackWidth: trackWidth, knobDiameter: knob)
        XCTAssertEqual(singleTicks.count, 1)
        XCTAssertEqual(singleTicks[0], trackWidth / 2, accuracy: 0.001)

        // Two through seven options span cleanly from knob/2 to trackWidth - knob/2
        for count in 2...7 {
            let ticks = EffortDial.tickPositions(count: count, trackWidth: trackWidth, knobDiameter: knob)
            XCTAssertEqual(ticks.count, count)
            XCTAssertEqual(ticks.first!, knob / 2, accuracy: 0.001)
            XCTAssertEqual(ticks.last!, trackWidth - knob / 2, accuracy: 0.001)

            for idx in 1..<count {
                XCTAssertGreaterThan(ticks[idx], ticks[idx - 1])
            }
            if count > 2 {
                let expectedStep = (trackWidth - knob) / CGFloat(count - 1)
                for idx in 1..<count {
                    XCTAssertEqual(ticks[idx] - ticks[idx - 1], expectedStep, accuracy: 0.001)
                }
            }
        }
    }

    func testDragMappingAndNearestStopHandlesOutOfRangeAndNonFiniteInputs() {
        let trackWidth: CGFloat = 272
        let knob = EffortDial.knobDiameter

        XCTAssertEqual(EffortDial.normalizedPosition(forDragX: -100, trackWidth: trackWidth, knobDiameter: knob), 0, accuracy: 0.001)
        XCTAssertEqual(EffortDial.normalizedPosition(forDragX: 0, trackWidth: trackWidth, knobDiameter: knob), 0, accuracy: 0.001)
        XCTAssertEqual(EffortDial.normalizedPosition(forDragX: trackWidth, trackWidth: trackWidth, knobDiameter: knob), 1, accuracy: 0.001)
        XCTAssertEqual(EffortDial.normalizedPosition(forDragX: 999, trackWidth: trackWidth, knobDiameter: knob), 1, accuracy: 0.001)
        XCTAssertEqual(EffortDial.normalizedPosition(forDragX: .nan, trackWidth: trackWidth, knobDiameter: knob), 0, accuracy: 0.001)
        XCTAssertEqual(EffortDial.normalizedPosition(forDragX: 100, trackWidth: 20, knobDiameter: knob), 0, accuracy: 0.001)

        XCTAssertEqual(EffortDial.nearestIndex(forNormalizedPosition: -0.5, count: 7), 0)
        XCTAssertEqual(EffortDial.nearestIndex(forNormalizedPosition: 0.5, count: 7), 3)
        XCTAssertEqual(EffortDial.nearestIndex(forNormalizedPosition: 1.5, count: 7), 6)
        XCTAssertEqual(EffortDial.nearestIndex(forNormalizedPosition: .infinity, count: 7), 0)
        XCTAssertEqual(EffortDial.nearestIndex(forNormalizedPosition: 0.8, count: 1), 0)
    }

    // MARK: - Drag Preview & Commit-Once-On-Release

    func testDragUpdatesPreviewAcrossStopsAndCommitsOnceOnRelease() {
        let trackWidth: CGFloat = 272
        let ticks = EffortDial.tickPositions(count: sevenOptions.count, trackWidth: trackWidth)
        var session = EffortDial.InteractionModel(options: sevenOptions, selected: "low")

        var commits: [String] = []

        // Scrub across multiple stops; preview follows, no commit fires yet.
        session.updateDrag(x: ticks[2], trackWidth: trackWidth, options: sevenOptions)
        XCTAssertTrue(session.isDragging)
        XCTAssertEqual(session.previewIndex, 2)
        XCTAssertEqual(session.committedIndex, 0)

        session.updateDrag(x: ticks[4], trackWidth: trackWidth, options: sevenOptions)
        XCTAssertEqual(session.previewIndex, 4)
        XCTAssertEqual(session.committedIndex, 0)

        session.updateDrag(x: ticks[6], trackWidth: trackWidth, options: sevenOptions)
        XCTAssertEqual(session.previewIndex, 6)
        XCTAssertEqual(session.committedIndex, 0)
        XCTAssertTrue(commits.isEmpty)

        // Release commits exactly once with the landing stop.
        if let committed = session.endDrag(
            x: ticks[6],
            trackWidth: trackWidth,
            options: sevenOptions,
            originalSelected: "low"
        ) {
            commits.append(committed)
        }
        XCTAssertFalse(session.isDragging)
        XCTAssertNil(session.dragPosition)
        XCTAssertEqual(session.committedIndex, 6)
        XCTAssertEqual(commits, ["persistent"])

        // Dragging away and returning to the already-committed stop produces no redundant commit.
        session.updateDrag(x: ticks[3], trackWidth: trackWidth, options: sevenOptions)
        XCTAssertEqual(session.previewIndex, 3)
        let noop = session.endDrag(
            x: ticks[6],
            trackWidth: trackWidth,
            options: sevenOptions,
            originalSelected: "persistent"
        )
        XCTAssertNil(noop)
    }

    func testClickOnTickCommitsOnceAndKeyboardSteppingRespectsBounds() {
        let options = ["low", "medium", "high"]
        let trackWidth: CGFloat = 272
        let ticks = EffortDial.tickPositions(count: options.count, trackWidth: trackWidth)
        var session = EffortDial.InteractionModel(options: options, selected: "low")

        session.updateDrag(x: ticks[2], trackWidth: trackWidth, options: options)
        let clicked = session.endDrag(
            x: ticks[2],
            trackWidth: trackWidth,
            options: options,
            originalSelected: "low"
        )
        XCTAssertEqual(clicked, "high")

        XCTAssertNil(session.step(delta: 1, options: options, originalSelected: "high"))
        XCTAssertEqual(session.step(delta: -1, options: options, originalSelected: "high"), "medium")
        XCTAssertEqual(session.jump(to: 0, options: options, originalSelected: "medium"), "low")
    }

    // MARK: - Accessibility & Labels

    func testAccessibilityValueAndIntenseTierDetection() {
        L10n.setSelection(.english)
        defer { L10n.setSelection(.system) }
        XCTAssertEqual(
            EffortDial.accessibilityValue(for: "xhigh"),
            "Extra high — Extra high reasoning depth for complex problems"
        )
        XCTAssertTrue(EffortDial.isIntenseOption("ultra", index: 5, count: 6))
        XCTAssertTrue(EffortDial.isIntenseOption("persistent", index: 6, count: 7))
        XCTAssertTrue(EffortDial.isIntenseOption("max", index: 4, count: 5))
        XCTAssertFalse(EffortDial.isIntenseOption("high", index: 2, count: 3))
        XCTAssertFalse(EffortDial.isIntenseOption("medium", index: 1, count: 7))
    }

    // MARK: - Light & Dark Graphical Rendering

    func testEffortDialRendersInLightAndDarkWithinExpectedWidth() throws {
        XCTAssertTrue((290...320).contains(Int(EffortDial.preferredWidth)))

        let optionSets: [[String]] = [
            ["medium"],
            ["low", "medium", "high"],
            ["low", "medium", "high", "xhigh", "max"],
            sevenOptions,
        ]

        for options in optionSets {
            let selected = options.last ?? ""
            let lightPixels = try renderPixels(
                EffortDial(options: options, selected: selected, onCommit: { _ in }),
                colorScheme: .light,
                appearanceName: .aqua
            )
            let darkPixels = try renderPixels(
                EffortDial(options: options, selected: selected, onCommit: { _ in }),
                colorScheme: .dark,
                appearanceName: .darkAqua
            )

            XCTAssertFalse(lightPixels.isEmpty)
            XCTAssertFalse(darkPixels.isEmpty)
            XCTAssertNotEqual(lightPixels, darkPixels, "Light and dark appearances should render distinct pixels for \(options)")
        }

        // Empty options fallback also fits and renders without crashing.
        let emptyLight = try renderPixels(
            EffortDial(options: [], selected: "", onCommit: { _ in }),
            colorScheme: .light,
            appearanceName: .aqua,
            minHeight: 30
        )
        XCTAssertFalse(emptyLight.isEmpty)
    }

    private func renderPixels<V: View>(
        _ view: V,
        colorScheme: ColorScheme,
        appearanceName: NSAppearance.Name,
        minHeight: CGFloat = 70
    ) throws -> Data {
        let appearance = NSAppearance(named: appearanceName)
        let host = NSHostingView(
            rootView: view
                .environment(\.colorScheme, colorScheme)
                .background(colorScheme == .dark ? Color(white: 0.12) : Color.white)
        )
        host.appearance = appearance

        let fitting = host.fittingSize
        XCTAssertEqual(fitting.width, EffortDial.preferredWidth, accuracy: 1)
        XCTAssertGreaterThan(fitting.height, minHeight)

        let bounds = NSRect(origin: .zero, size: fitting)
        host.frame = bounds
        host.layoutSubtreeIfNeeded()

        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: bounds))
        rep.size = bounds.size
        host.cacheDisplay(in: bounds, to: rep)

        let tiff = try XCTUnwrap(rep.tiffRepresentation)
        XCTAssertGreaterThan(tiff.count, 500)
        return tiff
    }
}
