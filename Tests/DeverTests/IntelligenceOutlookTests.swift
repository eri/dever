import XCTest
@testable import Dever

/// How Intelligence is presented: where "Beta" is said, and where the coming model is announced.
final class IntelligenceOutlookTests: XCTestCase {
    func testEveryFeatureIsBetaSoThePageSaysItOnce() {
        XCTAssertTrue(IntelligenceFeature.allCases.allSatisfy { $0.maturity == .beta })
        XCTAssertEqual(IntelligenceFeature.betaMark(among: IntelligenceFeature.built), .page)
        XCTAssertEqual(IntelligenceFeature.betaMark(among: IntelligenceFeature.allCases), .page)
    }

    func testNoFeatureShownMeansNoBetaMark() {
        XCTAssertEqual(IntelligenceFeature.betaMark(among: [IntelligenceFeature]()), .none)
    }

    func testLocalIntelligenceIsOfferedOnlyWhereTheRecommendationReaches() {
        let gb: UInt64 = 1_073_741_824
        XCTAssertTrue(LocalModelOutlook.offered(memory: 16 * gb, appleSilicon: true))
        XCTAssertTrue(LocalModelOutlook.offered(memory: 32 * gb, appleSilicon: true))
        XCTAssertFalse(LocalModelOutlook.offered(memory: 8 * gb, appleSilicon: true))
        XCTAssertFalse(LocalModelOutlook.offered(memory: 64 * gb, appleSilicon: false))
    }

    func testSettingsPageExistsForAFeatureOnAModelThatCanRunIt() {
        // A Mac that runs Apple's model, or could: the page.
        for state in [IntelligenceAvailability.available, .off, .notReady] {
            XCTAssertTrue(LocalModelOutlook.settingsPage(availability: state, anyFeature: true, offered: false))
        }
        // A Mac that never will: the page only where Local Intelligence is offered.
        XCTAssertTrue(LocalModelOutlook.settingsPage(availability: .unsupported, anyFeature: true, offered: true))
        XCTAssertFalse(LocalModelOutlook.settingsPage(availability: .unsupported, anyFeature: true, offered: false))
        // No feature built: no page.
        XCTAssertFalse(LocalModelOutlook.settingsPage(availability: .available, anyFeature: false, offered: true))
    }

    func testTheLeadNeverSaysLarger() {
        let words = ([LocalModelOutlook.title, LocalModelOutlook.lead(today: true), LocalModelOutlook.lead(today: false)]
            + LocalModelOutlook.terms + LocalModelOutlook.Promise.allCases.map(\.rawValue)).joined(separator: " ").lowercased()
        for banned in ["larger", "bigger", "billion"] { XCTAssertFalse(words.contains(banned), banned) }
        // A Mac without Apple's model is not told something is taken over from it.
        XCTAssertFalse(LocalModelOutlook.lead(today: false).contains("Apple"))
    }
}
