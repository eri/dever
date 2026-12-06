import XCTest
@testable import Dever

/// A model that only says who answered.
private struct NamedModel: LanguageModel {
    var name: String
    var availability: IntelligenceAvailability
    var contextSize: Int { 4096 }
    func tokenCount(_ text: String) async -> Int { TextBudget.estimate(text) }
    func respond(instructions: String, prompt: String, maximumTokens: Int?) async throws -> String { name }
    func summarise(instructions: String, prompt: String) async throws -> MessageSummaryAnswer {
        MessageSummaryAnswer(kind: "Update", summary: name)
    }
    func explainFailure(instructions: String, prompt: String) async throws -> FailureAnswer {
        FailureAnswer(stated: true, line: "", sentence: name)
    }
}

final class IntelligenceRouteTests: XCTestCase {
    func testLocalTakesEveryBuiltFeatureOnceInstalled() {
        for feature in [IntelligenceFeature.messageSummary, .explainFailure, .issueSummary] {
            for system in [IntelligenceAvailability.available, .off, .unsupported] {
                XCTAssertEqual(Intelligence.route(feature, system: system, local: .available), .local, "\(feature) \(system)")
            }
        }
    }

    func testWithoutLocalTheSystemModelKeepsWhatItDidAndTheIssueSummaryIsSilent() {
        XCTAssertEqual(Intelligence.route(.messageSummary, system: .available, local: .unsupported), .system)
        XCTAssertEqual(Intelligence.route(.explainFailure, system: .available, local: .notReady), .system)
        XCTAssertNil(Intelligence.route(.issueSummary, system: .available, local: .unsupported))
        XCTAssertNil(Intelligence.route(.messageSummary, system: .off, local: .unsupported))
    }

    func testPerformAsksTheRoutedModel() async throws {
        let both = Intelligence(model: NamedModel(name: "system", availability: .available),
                                local: NamedModel(name: "local", availability: .available))
        let systemOnly = Intelligence(model: NamedModel(name: "system", availability: .available),
                                      local: NamedModel(name: "local", availability: .unsupported))
        let ask: @Sendable (Intelligence, IntelligenceFeature?) async throws -> String = { intelligence, feature in
            try await intelligence.perform(.onScreen, for: feature) { try await $0.respond(instructions: "", prompt: "", maximumTokens: nil) }
        }
        let summaryBoth = try await ask(both, .messageSummary)
        let unnamedBoth = try await ask(both, nil)
        let summarySystem = try await ask(systemOnly, .messageSummary)
        XCTAssertEqual(summaryBoth, "local")
        XCTAssertEqual(unnamedBoth, "system", "no feature named: the system model, as before")
        XCTAssertEqual(summarySystem, "system")
        do {
            _ = try await ask(systemOnly, .issueSummary)
            XCTFail("expected a throw")
        } catch {
            XCTAssertEqual(error as? IntelligenceError, .unavailable)
        }
    }
}

final class AnswerShapeTests: XCTestCase {
    func testSchemaIsJSONWithEveryFieldRequiredInOrder() throws {
        let schema = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(AnswerShape.failure.schema.utf8)) as? [String: Any])
        XCTAssertEqual(schema["required"] as? [String], ["logStatesTheError", "line", "sentence"])
        XCTAssertEqual(schema["additionalProperties"] as? Bool, false)
        let properties = try XCTUnwrap(schema["properties"] as? [String: [String: Any]])
        XCTAssertEqual(properties["logStatesTheError"]?["type"] as? String, "boolean")
        // The order the model writes in is the order of the text, which a dictionary loses.
        let text = AnswerShape.failure.schema
        let positions = ["logStatesTheError", "line", "sentence"].map { text.range(of: "\"\($0)\":")!.lowerBound }
        XCTAssertEqual(positions, positions.sorted())
    }

    func testKindsAreAnEnum() throws {
        let schema = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(AnswerShape.messageSummary.schema.utf8)) as? [String: Any])
        let kind = try XCTUnwrap((schema["properties"] as? [String: [String: Any]])?["kind"])
        XCTAssertEqual(kind["enum"] as? [String], MessageSummary.kinds)
    }

    func testQuotesInADescriptionOrValueStayValid() throws {
        let shape = AnswerShape(fields: [.init(name: "a\"b", kind: .oneOf(["x\"y", "z\\w"]), description: "d")])
        XCTAssertNoThrow(try JSONSerialization.jsonObject(with: Data(shape.schema.utf8)))
        XCTAssertTrue(shape.instructions.contains("- a\"b: d"))
    }
}

final class ResidentModelTests: XCTestCase {
    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var _loads: [URL] = []
        private var _unloads = 0
        var loads: [URL] { lock.withLock { _loads } }
        var unloads: Int { lock.withLock { _unloads } }
        func loaded(_ url: URL) { lock.withLock { _loads.append(url) } }
        func unloaded() { lock.withLock { _unloads += 1 } }
    }

    private let first = URL(fileURLWithPath: "/models/a")
    private let second = URL(fileURLWithPath: "/models/b")

    private func resident(_ counter: Counter, idle: Duration = .seconds(60), fails: Bool = false) -> ResidentModel<String> {
        ResidentModel(idle: idle, load: { url in
            try await Task.sleep(nanoseconds: 50_000_000)
            counter.loaded(url)
            if fails { throw IntelligenceError.unavailable }
            return url.lastPathComponent
        }, unloaded: { counter.unloaded() })
    }

    func testLoadedOnceForUsesThatArriveTogether() async throws {
        let counter = Counter()
        let model = resident(counter)
        let url = first
        try await withThrowingTaskGroup(of: String.self) { group in
            for _ in 0..<4 { group.addTask { try await model.use(url) { $0 } } }
            for try await name in group { XCTAssertEqual(name, "a") }
        }
        XCTAssertEqual(counter.loads, [first])
        let loaded = await model.isLoaded
        XCTAssertTrue(loaded)
    }

    func testUnloadedAfterIdleAndLoadedAgainOnTheNextUse() async throws {
        let counter = Counter()
        let model = resident(counter, idle: .milliseconds(100))
        _ = try await model.use(first) { $0 }
        try await Task.sleep(nanoseconds: 400_000_000)
        let afterIdle = await model.isLoaded
        XCTAssertFalse(afterIdle)
        XCTAssertEqual(counter.unloads, 1)
        _ = try await model.use(first) { $0 }
        XCTAssertEqual(counter.loads.count, 2)
    }

    func testAUseBeforeTheIdleEndsKeepsItLoaded() async throws {
        let counter = Counter()
        let model = resident(counter, idle: .milliseconds(300))
        _ = try await model.use(first) { $0 }
        try await Task.sleep(nanoseconds: 200_000_000)
        _ = try await model.use(first) { $0 }
        try await Task.sleep(nanoseconds: 200_000_000)
        let loaded = await model.isLoaded
        XCTAssertTrue(loaded, "the first timer must not unload after the second use")
        XCTAssertEqual(counter.unloads, 0)
    }

    func testNeverUnloadedDuringAUse() async throws {
        let counter = Counter()
        let model = resident(counter, idle: .milliseconds(50))
        _ = try await model.use(first) { name -> String in
            try await Task.sleep(nanoseconds: 250_000_000)
            return name
        }
        XCTAssertEqual(counter.unloads, 0)
    }

    func testAnotherLocationReplacesTheModel() async throws {
        let counter = Counter()
        let model = resident(counter)
        _ = try await model.use(first) { $0 }
        let name = try await model.use(second) { $0 }
        XCTAssertEqual(name, "b")
        XCTAssertEqual(counter.loads, [first, second])
        XCTAssertEqual(counter.unloads, 1)
    }

    func testAFailedLoadIsTriedAgainNextTime() async throws {
        let counter = Counter()
        let model = resident(counter, fails: true)
        for _ in 0..<2 {
            do { _ = try await model.use(first) { $0 }; XCTFail("expected a throw") } catch {}
        }
        XCTAssertEqual(counter.loads.count, 2)
        let loaded = await model.isLoaded
        XCTAssertFalse(loaded)
    }

    func testUnloadNowLetsItGo() async throws {
        let counter = Counter()
        let model = resident(counter)
        _ = try await model.use(first) { $0 }
        await model.unload()
        await model.unload()
        let loaded = await model.isLoaded
        XCTAssertFalse(loaded)
        XCTAssertEqual(counter.unloads, 1)
    }
}

/// The real Gemma 4 E4B, from `DEVER_LOCAL_MODEL=<folder of its files>`.
final class RealLocalModelTests: XCTestCase {
    private func model() throws -> LocalLanguageModel {
        let location = try XCTUnwrap(LocalLanguageModel.developmentLocation, "DEVER_LOCAL_MODEL is not a model folder")
        return LocalLanguageModel(location: { location })
    }

    override func setUpWithError() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["DEVER_LOCAL_MODEL"] != nil, "needs DEVER_LOCAL_MODEL")
    }

    func testGuidedAnswersAndUnload() async throws {
        let model = try model()
        let message = "Hi all, quick one before the freeze. The export to CSV on the invoices page drops every row after the 500th since yesterday's release (ticket BIL-482). Finance needs the full November export by Thursday noon for the audit. @Marc can you look at it today and tell me if a hotfix is realistic, or if we should send them the file by hand?"
        let start = Date()
        let summary = try await model.summarise(instructions: MessageSummary.instructions(.init(author: "Lina", text: message, language: "English")),
                                                prompt: "Lina: \(message)")
        print("local summary in \(String(format: "%.1f", Date().timeIntervalSince(start))) s: [\(summary.kind)] \(summary.summary)")
        XCTAssertTrue(MessageSummary.kinds.contains(summary.kind))
        XCTAssertFalse(summary.summary.isEmpty)
        XCTAssertTrue(summary.summary.contains("BIL-482") || summary.summary.lowercased().contains("export"))

        let log = "Run npm test\n> vitest run\n FAIL  src/billing/total.test.ts > rounds the VAT\nAssertionError: expected 19.97 to be 19.98\n ❯ src/billing/total.test.ts:14:23\nTest Files  1 failed | 12 passed (13)\nError: Process completed with exit code 1."
        let failure = try await model.explainFailure(instructions: FailureExplanation.instructions, prompt: log)
        print("local failure: stated \(failure.stated), line \(failure.line), sentence \(failure.sentence)")
        XCTAssertTrue(failure.stated)
        XCTAssertTrue(log.contains(failure.line.trimmingCharacters(in: .whitespaces)) || !failure.sentence.isEmpty)

        let loaded = await model.isLoaded
        XCTAssertTrue(loaded)
        await model.unload()
        let unloaded = await model.isLoaded
        XCTAssertFalse(unloaded)
    }
}
