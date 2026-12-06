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

    func testAModelAlreadyThereIsNotOfferedAsADownload() {
        typealias I = OnboardingIntelligence
        XCTAssertTrue(I.localDetail(.absent).contains("GB download"))
        XCTAssertTrue(I.localDetail(.installed).hasSuffix("installed"))
        XCTAssertFalse(I.localDetail(.installed).contains("download"))
        XCTAssertTrue(I.localDetail(.downloading(received: 1, total: 2)).hasSuffix("downloading"))
        XCTAssertEqual(I.option(.local, localOffered: true, recommended: true, local: .installed).detail, I.localDetail(.installed))
    }

    func testLeavingLocalIntelligenceIsAskedTwice() {
        typealias I = OnboardingIntelligence
        // First whether to give up what it does better, in the words of where one is going.
        let toApple = I.downgrade(to: .apple), off = I.downgrade(to: .none)
        XCTAssertTrue(toApple.title.contains("Apple Intelligence"))
        XCTAssertTrue(toApple.message.contains("more accurate"))
        XCTAssertEqual(toApple.keep, "Keep Gemma 4")
        XCTAssertTrue(off.title.contains("off"))
        XCTAssertNotEqual(toApple, off)
        // Then what becomes of its files, with what removing them frees.
        XCTAssertTrue(I.removal.title.contains("Remove"))
        XCTAssertTrue(I.removal.message.contains("GB"))
        XCTAssertEqual(I.removal.keep, "Keep the Files")
        // The row that holds follows the choice, not the files alone.
        XCTAssertEqual(I.current(on: true, local: false, apple: true), .apple, "installed, set aside: Apple's row holds")
    }

    func testTheSharedFactsLeaveTheCostToTheRows() {
        let said = OnboardingIntelligence.terms(.available, localOffered: true).map(\.text)
        XCTAssertFalse(said.contains("Nothing to install"))
        XCTAssertFalse(said.contains { $0.contains("GB") })
    }

    func testTheWayPastAStageSaysWhatItDoes() {
        // One word asked, or "not now" among the answers: no second way out.
        XCTAssertEqual(Stage.name.wayOut(toolsConnected: false), .none)
        XCTAssertEqual(Stage.intelligence.wayOut(toolsConnected: true), .none)
        // A stage with a default goes on to the next one.
        XCTAssertEqual(Stage.repositories.wayOut(toolsConnected: true), .skip)
        XCTAssertEqual(Stage.channels.wayOut(toolsConnected: true), .skip)
        // Leaving onboarding is said as such, never as "skip": without tools, and at the end.
        for stage in [Stage.connect, .project] {
            guard case .leave(let title, let hint) = stage.wayOut(toolsConnected: false) else { return XCTFail("\(stage) closes onboarding") }
            XCTAssertFalse(title.lowercased().contains("skip"))
            XCTAssertTrue(hint.hasPrefix("Open Dever"))
        }
        // With the tools connected there is nothing to set up later: "Continue" stands alone.
        XCTAssertEqual(Stage.connect.wayOut(toolsConnected: true), .none)
        XCTAssertNotEqual(Stage.project.wayOut(toolsConnected: true), .none, "the last stage always has its way to open Dever")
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
