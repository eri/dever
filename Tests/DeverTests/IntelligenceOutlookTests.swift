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

    func testTheModelIsChosenFirstAmongWhatThisMacHas() {
        XCTAssertEqual(LocalModelOutlook.choices(.available, localOffered: true), [.local, .apple])
        XCTAssertEqual(LocalModelOutlook.choices(.off, localOffered: true), [.local, .apple])
        XCTAssertEqual(LocalModelOutlook.choices(.unsupported, localOffered: true), [.local])
        XCTAssertEqual(LocalModelOutlook.choices(.available, localOffered: false), [.apple])
    }

    func testAUseTheChosenModelCannotRunSaysWhatItNeeds() {
        // Apple's model alone: the issue summary needs Gemma 4, the others run.
        XCTAssertEqual(LocalModelOutlook.blocked(.issueSummary, system: .available, local: .unsupported), "Needs Gemma 4")
        XCTAssertNil(LocalModelOutlook.blocked(.messageSummary, system: .available, local: .unsupported))
        // Gemma 4 runs them all.
        XCTAssertNil(LocalModelOutlook.blocked(.issueSummary, system: .available, local: .available))
        // Apple's model off and no Gemma 4: nothing runs.
        XCTAssertNotNil(LocalModelOutlook.blocked(.explainFailure, system: .off, local: .unsupported))
    }

    func testMemorySaysWhatItHoldsAndWhy() {
        XCTAssertEqual(LocalModelOutlook.memory(.asleep).value, "0 GB")
        XCTAssertEqual(LocalModelOutlook.memory(.asleep).state, "Not loaded")
        XCTAssertEqual(LocalModelOutlook.memory(.writing).value, "4.5 GB")
        XCTAssertEqual(LocalModelOutlook.memory(.ready, freesIn: 150).state, "Released in 3 min")
        XCTAssertEqual(LocalModelOutlook.memory(.ready, freesIn: 20).state, "Released in under a minute")
    }

    func testUseSinceLaunch() {
        let now = Date(timeIntervalSince1970: 10_000)
        XCTAssertEqual(LocalModelOutlook.usage(answers: 0, lastUse: nil, now: now), "Gemma 4 has not written anything since Dever opened.")
        XCTAssertEqual(LocalModelOutlook.usage(answers: 1, lastUse: now.addingTimeInterval(-10), now: now),
                       "Gemma 4 has written 1 answer since Dever opened, the last just now.")
        XCTAssertEqual(LocalModelOutlook.usage(answers: 12, lastUse: now.addingTimeInterval(-240), now: now),
                       "Gemma 4 has written 12 answers since Dever opened, the last 4 min ago.")
    }
}
