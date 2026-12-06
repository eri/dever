import AppKit
import XCTest
@testable import Dever

/// The icon system's promises (docs/reviews/icons.md): every name is a real symbol, a state is
/// never drawn under 15 pt, one drawing means one thing, and each screen's states land on the
/// tone they mean.
final class IconSystemTests: XCTestCase {
    func testEverySymbolExistsOnMacOS14() {
        for glyph in StatusGlyph.allCases {
            XCTAssertNotNil(NSImage(systemSymbolName: glyph.symbol, accessibilityDescription: nil), "\(glyph): \(glyph.symbol)")
        }
        for glyph in Glyph.allCases {
            XCTAssertNotNil(NSImage(systemSymbolName: glyph.symbol, accessibilityDescription: nil), "\(glyph): \(glyph.symbol)")
        }
    }

    func testNoStateUnderFifteenPoints() {
        // Under 14 pt the symbol inside the circle (a clock, an arrow, a lock) stops reading; 15 keeps a margin.
        for size in StatusSize.allCases { XCTAssertGreaterThanOrEqual(size.points, 15) }
    }

    func testOneDrawingOneMeaning() {
        // A symbol may carry two states only in two tones ("!" is red when broken, amber when it waits).
        let drawings = StatusGlyph.allCases.map { "\($0.symbol) \($0.tone)" }
        XCTAssertEqual(Set(drawings).count, drawings.count)
        // A state's drawing is never also an object's.
        let objects = Set(Glyph.allCases.map(\.symbol))
        for glyph in StatusGlyph.allCases { XCTAssertFalse(objects.contains(glyph.symbol), "\(glyph.symbol) is also an object") }
    }

    func testDeliverySituationsLandOnTheirTone() {
        let tone = { (s: DeliveryPlan.Situation) in SituationGlyph.glyph(s).tone }
        XCTAssertEqual(tone(.readyToMerge), .success)
        XCTAssertEqual(tone(.agentFinished), .success)
        XCTAssertEqual(tone(.ciFailed), .failure)
        XCTAssertEqual(tone(.agentWaiting), .attention)
        XCTAssertEqual(tone(.changesRequested), .attention)
        XCTAssertEqual(tone(.behind), .attention)
        // A review asked of the viewer is their move, not something moving without them.
        XCTAssertEqual(tone(.reviewRequested), .attention)
        XCTAssertEqual(tone(.waitingReview), .active)
        XCTAssertEqual(tone(.building), .started)
        for s in [DeliveryPlan.Situation.draft, .todo, .blocked] { XCTAssertEqual(tone(s), .neutral, "\(s)") }
        // Every situation has a drawing of its own, apart from the two kinds of done.
        let drawings = DeliveryPlan.Situation.allCases.map { SituationGlyph.glyph($0) }
        XCTAssertEqual(Set(drawings).count, drawings.count - 1)
    }

    func testHealthAndPipelineAndPreviewNeverUseLimeOrAnOwnDrawing() {
        XCTAssertEqual(ProjectStatus.onTrack.glyph, .done)
        XCTAssertEqual(ProjectStatus.needsAttention.glyph, .alert)
        XCTAssertNil(ProjectStatus.loading.glyph, "loading is a skeleton, not a glyph")
        XCTAssertEqual(PipelineGlyph.glyph(.passing), .done)
        XCTAssertEqual(PipelineGlyph.glyph(.failing), .failed)
        XCTAssertEqual(PipelineGlyph.glyph(.running), .waiting)
        XCTAssertEqual(PreviewPhaseGlyph.glyph(.live), .done)
        XCTAssertEqual(PreviewPhaseGlyph.glyph(.live, health: .partlyDown), .warning)
        XCTAssertEqual(PreviewPhaseGlyph.glyph(.live, drifting: true), .warning)
        XCTAssertEqual(PreviewPhaseGlyph.glyph(.failed), .failed)
        XCTAssertEqual(PreviewPhaseGlyph.glyph(.deploying), .waiting)
        // Deleted and never deployed are the same absence, not two drawings.
        XCTAssertEqual(PreviewPhaseGlyph.glyph(.deleted), PreviewPhaseGlyph.glyph(.notDeployed))
    }
}
