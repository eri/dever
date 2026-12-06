import XCTest
@testable import Dever

final class OnboardingIntelligenceTests: XCTestCase {
    typealias Stage = OnboardingView.Stage

    func testTheStageIsOfferedWhereTheModelRunsNowOrAfterAFix() {
        let features: [IntelligenceFeature] = [.messageSummary]
        XCTAssertTrue(Stage.offersIntelligence(.available, features: features, localOffered: false))
        XCTAssertTrue(Stage.offersIntelligence(.notReady, features: features, localOffered: false))
        XCTAssertTrue(Stage.offersIntelligence(.off, features: features, localOffered: false))
        XCTAssertFalse(Stage.offersIntelligence(.unsupported, features: features, localOffered: false))
        XCTAssertFalse(Stage.offersIntelligence(.available, features: [], localOffered: false))
        // A Mac without Apple's model that is offered Local Intelligence has the stage.
        XCTAssertTrue(Stage.offersIntelligence(.unsupported, features: features, localOffered: true))
    }

    func testTheAnswersFollowWhatTheMacCanRun() {
        typealias I = OnboardingIntelligence
        XCTAssertEqual(I.answers(.available, localOffered: false), [.apple, .none])
        XCTAssertEqual(I.answers(.off, localOffered: false), [])
        XCTAssertEqual(I.answers(.available, localOffered: true), [.local, .apple, .none])
        XCTAssertEqual(I.answers(.unsupported, localOffered: true), [.local, .none])
        XCTAssertEqual(I.answers(.notReady, localOffered: true), [.local, .none])
        XCTAssertEqual(I.current(on: true, local: true, apple: true), .local)
        XCTAssertEqual(I.current(on: true, local: false, apple: true), .apple)
        XCTAssertEqual(I.current(on: true, local: false, apple: false), .none, "no Apple row to hold the choice")
        XCTAssertEqual(I.current(on: false, local: false, apple: true), .none)
    }

    func testEachModelSaysInOneLineWhatSetsItApart() {
        typealias I = OnboardingIntelligence
        let local = I.option(.local, localOffered: true, recommended: true)
        let apple = I.option(.apple, localOffered: true, recommended: false)
        XCTAssertEqual(local.tag, "Recommended")
        XCTAssertNil(apple.tag)
        // The two models are not equal, and each row says so, with what it costs.
        XCTAssertTrue(local.detail.contains("More accurate"))
        XCTAssertTrue(local.detail.contains("long issues"))
        XCTAssertTrue(local.detail.contains("GB download"), "the size, unbroken")
        XCTAssertTrue(apple.detail.contains("less accurate"))
        XCTAssertTrue(apple.detail.contains("no download"))
        XCTAssertTrue(apple.spoken.contains("less accurate"), "VoiceOver hears it too")
        // One line each: a row is not a table.
        for row in [local, apple] { XCTAssertLessThanOrEqual(row.detail.count, 50) }
        // A maker's name beside the download read as "your data goes there".
        XCTAssertFalse(local.title.contains(LocalModel.maker))
        XCTAssertFalse(local.detail.contains(LocalModel.maker))
        XCTAssertFalse(LocalModelOutlook.source.contains(LocalModel.maker))
        XCTAssertTrue(LocalModelOutlook.acknowledgement.contains(LocalModel.maker), "the maker is still credited, with the licence")
        // Without the download offered, the Apple row is a plain switch.
        XCTAssertEqual(I.option(.apple, localOffered: false, recommended: true).title, "Turn it on")
        XCTAssertNil(I.option(.none, localOffered: true, recommended: false).tag)
    }

    func testTheSharedFactsLeaveTheCostToTheRows() {
        let said = OnboardingIntelligence.terms(.available, localOffered: true).map(\.text)
        XCTAssertFalse(said.contains("Nothing to install"))
        XCTAssertFalse(said.contains { $0.contains("GB") })
    }

    func testAnUnsupportedMacHasNeitherTheStageNorItsMark() {
        XCTAssertEqual(Stage.flow(intelligence: true), [.name, .connect, .repositories, .channels, .intelligence, .project])
        XCTAssertEqual(Stage.flow(intelligence: false), [.name, .connect, .repositories, .channels, .project])
        XCTAssertEqual(Stage.intelligence.resolved(intelligence: false), .project)
        XCTAssertEqual(Stage.intelligence.resolved(intelligence: true), .intelligence)
        XCTAssertEqual(Stage.channels.resolved(intelligence: false), .channels)
    }

    func testTheStagePresentsOnlyWhatIsBuilt() {
        XCTAssertFalse(OnboardingIntelligence.features.isEmpty)
        XCTAssertTrue(OnboardingIntelligence.features.allSatisfy(IntelligenceFeature.built.contains))
    }

    func testNothingToInstallIsSaidOnlyWhileTheModelIsThere() {
        let said = { (a: IntelligenceAvailability) in OnboardingIntelligence.terms(a).map(\.text) }
        XCTAssertTrue(said(.available).contains("Nothing to install"))
        XCTAssertFalse(said(.notReady).contains("Nothing to install"))
        XCTAssertFalse(said(.off).contains("Nothing to install"))
        XCTAssertTrue(said(.off).contains("Nothing leaves it"))
    }

    func testTheStageNamesAppleIntelligence() {
        XCTAssertTrue(OnboardingIntelligence.lead.contains("Apple Intelligence"))
    }

    @MainActor
    func testTheSwitchWritesTheKeySettingsReadsAndDropsWhatWasWritten() async {
        let name = "onboarding-intelligence-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let store = IntelligenceStore()
        let subject = IntelligenceStore.Subject(feature: .messageSummary, id: "C1/1.000000")
        store.want(subject, version: "v") { GeneratedText(sentences: [.init(text: "A sentence.")]) }
        await store.settle()
        XCTAssertNotNil(store.text(subject))

        XCTAssertTrue(IntelligencePreferences.isOn(.messageSummary, defaults: defaults))
        IntelligencePreferences.set(.messageSummary, on: false, defaults: defaults, store: store)
        XCTAssertFalse(IntelligencePreferences.isOn(.messageSummary, defaults: defaults))
        XCTAssertNil(store.text(subject))
        IntelligencePreferences.set(.messageSummary, on: true, defaults: defaults, store: store)
        XCTAssertTrue(IntelligencePreferences.isOn(.messageSummary, defaults: defaults))
    }
}
