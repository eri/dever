import CryptoKit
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

final class MessageSummaryRouteTests: XCTestCase {
    func testALongMessageGoesToLocalIntelligenceOnceInstalled() async throws {
        let input = MessageSummary.Input(author: "Lina", text: String(repeating: "The export drops rows after the 500th. ", count: 12), language: "English")
        let both = Intelligence(model: NamedModel(name: "Apple's summary of the export.", availability: .available),
                                local: NamedModel(name: "Gemma's summary of the export.", availability: .available))
        let local = try await MessageSummary.write(input, with: both)
        XCTAssertEqual(local.sentences.first?.text, "Gemma's summary of the export.")
        let appleOnly = Intelligence(model: NamedModel(name: "Apple's summary of the export.", availability: .available),
                                     local: NamedModel(name: "Gemma's summary of the export.", availability: .unsupported))
        let apple = try await MessageSummary.write(input, with: appleOnly)
        XCTAssertEqual(apple.sentences.first?.text, "Apple's summary of the export.")
        // Apple's model off and nothing downloaded: silence, as before.
        let none = Intelligence(model: NamedModel(name: "x", availability: .off), local: nil)
        do { _ = try await MessageSummary.write(input, with: none); XCTFail("expected a throw") }
        catch { XCTAssertEqual(error as? IntelligenceError, .unavailable) }
    }
}

/// Keeps the instructions it was given.
private final class InstructionsModel: LanguageModel, @unchecked Sendable {
    let isLocal: Bool
    var instructions = ""
    init(isLocal: Bool) { self.isLocal = isLocal }
    var availability: IntelligenceAvailability { .available }
    var contextSize: Int { 4096 }
    func tokenCount(_ text: String) async -> Int { TextBudget.estimate(text) }
    func respond(instructions: String, prompt: String, maximumTokens: Int?) async throws -> String { "" }
    func summarise(instructions: String, prompt: String) async throws -> MessageSummaryAnswer {
        self.instructions = instructions
        return MessageSummaryAnswer(kind: "Request", summary: "Noor asks Sam to look at APP-640 before Friday.")
    }
    func explainFailure(instructions: String, prompt: String) async throws -> FailureAnswer {
        FailureAnswer(stated: false, line: "", sentence: "")
    }
}

final class MessageSummaryWordingTests: XCTestCase {
    private let input = MessageSummary.Input(author: "Noor", text: String(repeating: "Would be great if you could look at APP-640. ", count: 8), language: "English")

    /// Gemma took polite asks and assigned tickets for news; its instructions say otherwise.
    func testGemmaIsToldAPoliteAskIsARequest() async throws {
        let gemma = InstructionsModel(isLocal: true)
        _ = try await MessageSummary.write(input, with: Intelligence(model: NamedModel(name: "x", availability: .off), local: gemma))
        XCTAssertTrue(gemma.instructions.contains("however politely or indirectly"))
        XCTAssertTrue(gemma.instructions.contains("never an Update"))
        XCTAssertTrue(gemma.instructions.contains("who asks whom"))
    }

    /// Apple's model already filed them right, and invents ticket numbers with the new wording.
    func testAppleKeepsItsWording() async throws {
        let apple = InstructionsModel(isLocal: false)
        _ = try await MessageSummary.write(input, with: Intelligence(model: apple, local: nil))
        XCTAssertEqual(apple.instructions, MessageSummary.instructions(input))
        XCTAssertFalse(apple.instructions.contains("who asks whom"))
    }

    /// Gemma decides the kind before it writes the sentence.
    func testGemmaDecidesTheKindFirst() {
        XCTAssertEqual(AnswerShape.messageSummary.fields.map(\.name), ["kind", "summary"])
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

    func testEveryPhaseIsToldInOrder() async throws {
        final class Phases: @unchecked Sendable {
            private let lock = NSLock()
            private var _all: [(ResidentPhase, Int)] = []
            var all: [(ResidentPhase, Int)] { lock.withLock { _all } }
            func add(_ phase: ResidentPhase, _ order: Int) { lock.withLock { _all.append((phase, order)) } }
        }
        let phases = Phases()
        let model = ResidentModel<String>(idle: .seconds(60), load: { $0.lastPathComponent },
                                          report: { phases.add($0, $1) })
        _ = try await model.use(first) { $0 }
        await model.unload()
        XCTAssertEqual(phases.all.map(\.0), [.loading, .busy, .ready, .unloaded])
        XCTAssertEqual(phases.all.map(\.1), [1, 2, 3, 4])
    }

    func testAFailedLoadIsToldAsUnloaded() async throws {
        let box = ResidentPhaseBox()
        let watched = ResidentModel<String>(idle: .seconds(60), load: { _ in throw IntelligenceError.unavailable },
                                            report: { phase, _ in box.set(phase) })
        do { _ = try await watched.use(first) { $0 }; XCTFail("expected a throw") } catch {}
        XCTAssertEqual(box.value, .unloaded)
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

    /// The manifest Dever downloads by is the one of the files measured.
    func testThePinnedChecksumsMatchTheRealFiles() throws {
        let folder = try XCTUnwrap(LocalLanguageModel.developmentLocation)
        for file in LocalModel.files {
            XCTAssertEqual(try LocalModelFiles.sha256(folder.appendingPathComponent(file.name)), file.sha256, file.name)
        }
    }

    func testGuidedAnswersAndUnload() async throws {
        let model = try model()
        let message = "Hi all, quick one before the freeze. The export to CSV on the invoices page drops every row after the 500th since yesterday's release (ticket BIL-482). Finance needs the full November export by Thursday noon for the audit. @Marc can you look at it today and tell me if a hotfix is realistic, or if we should send them the file by hand?"
        let start = Date()
        let summary = try await model.summarise(instructions: MessageSummary.instructions(.init(author: "Lina", text: message, language: "English"), local: true),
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

/// Serves files from memory, as the network would, and can fail after a number of bytes.
private final class FakeFetcher: ModelFileFetcher, @unchecked Sendable {
    private let lock = NSLock()
    var bodies: [String: Data] = [:]
    /// Breaks the connection once after this many bytes of the named file.
    var breakAfter: [String: Int] = [:]
    private var _calls: [(name: String, offset: Int64)] = []
    var calls: [(name: String, offset: Int64)] { lock.withLock { _calls } }

    struct Broken: Error {}

    func fetch(_ url: URL, into part: URL, from offset: Int64, progress: @escaping @Sendable (Int64) -> Void) async throws {
        let name = url.lastPathComponent
        lock.withLock { _calls.append((name, offset)) }
        let body = bodies[name] ?? Data()
        if !FileManager.default.fileExists(atPath: part.path) { FileManager.default.createFile(atPath: part.path, contents: nil) }
        let handle = try FileHandle(forWritingTo: part)
        defer { try? handle.close() }
        try handle.truncate(atOffset: UInt64(offset))
        try handle.seekToEnd()
        var end = body.count
        let cut = lock.withLock { breakAfter.removeValue(forKey: name) }
        if let cut { end = min(end, Int(offset) + cut) }
        try handle.write(contentsOf: body.subdata(in: Int(offset)..<end))
        progress(Int64(end))
        if cut != nil { throw Broken() }
    }
}

@MainActor
final class LocalModelStoreTests: XCTestCase {
    private var root: URL!
    private var defaults: UserDefaults!
    private var suite: String!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("local-model-\(UUID().uuidString)", isDirectory: true)
        suite = "local-model-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)!
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
        defaults.removePersistentDomain(forName: suite)
    }

    private func sha(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

    private func manifest(_ bodies: [String: Data], sizes: [String: Int64] = [:]) -> LocalModelFiles {
        let files = bodies.keys.sorted().map { name in
            LocalModel.File(name: name, size: sizes[name] ?? Int64(bodies[name]!.count), sha256: sha(bodies[name]!))
        }
        return LocalModelFiles(root: root, files: files, revision: "rev1")
    }

    private final class Events: @unchecked Sendable {
        var changed = 0
        var unloaded = 0
    }

    private func store(_ files: LocalModelFiles, _ fetcher: FakeFetcher, offered: Bool = true, events: Events = Events()) -> LocalModelStore {
        let store = LocalModelStore(files: files, fetcher: fetcher, defaults: defaults, offered: offered,
                                    changed: { events.changed += 1 }, unload: { events.unloaded += 1 })
        store.retryDelays = [.zero, .zero]
        return store
    }

    private let bodies: [String: Data] = [
        "config.json": Data("{\"model_type\":\"gemma4\"}".utf8),
        "model.safetensors": Data((0..<10_000).map { UInt8($0 % 251) }),
    ]

    func testDownloadsChecksAndInstalls() async throws {
        let fetcher = FakeFetcher()
        fetcher.bodies = bodies
        let events = Events()
        let files = manifest(bodies)
        let store = store(files, fetcher, events: events)
        XCTAssertEqual(store.state, .absent)
        store.download()
        await store.settle()
        XCTAssertEqual(store.state, .installed)
        XCTAssertTrue(files.isInstalled)
        XCTAssertEqual(LocalModel.installedLocation(root: root), nil, "the real manifest is not this one")
        XCTAssertEqual(try Data(contentsOf: files.path(files.files[1])), bodies["model.safetensors"])
        XCTAssertTrue(defaults.bool(forKey: LocalModelStore.wantedKey))
        XCTAssertEqual(events.changed, 1)
        // Installed: a new store sees it at once and asks for nothing.
        let again = self.store(files, FakeFetcher())
        XCTAssertEqual(again.state, .installed)
    }

    func testABrokenConnectionIsResumedFromTheBytesReceived() async throws {
        let fetcher = FakeFetcher()
        fetcher.bodies = bodies
        fetcher.breakAfter = ["model.safetensors": 4_000]
        let store = store(manifest(bodies), fetcher)
        store.download()
        await store.settle()
        XCTAssertEqual(store.state, .installed)
        let weights = fetcher.calls.filter { $0.name == "model.safetensors" }.map(\.offset)
        XCTAssertEqual(weights, [0, 4_000])
    }

    func testAfterTheRetriesItStopsAndKeepsWhatCame() async throws {
        let fetcher = FakeFetcher()
        fetcher.bodies = bodies
        fetcher.breakAfter = ["model.safetensors": 3_000]
        let files = manifest(bodies)
        let store = store(files, fetcher)
        store.retryDelays = []
        store.download()
        await store.settle()
        XCTAssertEqual(store.state, .interrupted(received: files.files[0].size + 3_000, total: files.total))
        // A relaunch: still wanted, shown as paused, resumed by itself.
        let relaunched = self.store(files, fetcher)
        XCTAssertEqual(relaunched.state, .interrupted(received: files.files[0].size + 3_000, total: files.total))
        relaunched.resumeIfWanted()
        await relaunched.settle()
        XCTAssertEqual(relaunched.state, .installed)
        XCTAssertEqual(fetcher.calls.last?.offset, 3_000)
    }

    func testAFileThatDoesNotMatchItsChecksumIsDeleted() async throws {
        let fetcher = FakeFetcher()
        var tampered = bodies
        tampered["model.safetensors"]![10] ^= 0xFF
        fetcher.bodies = tampered
        let files = manifest(bodies)
        let store = store(files, fetcher)
        store.download()
        await store.settle()
        XCTAssertEqual(store.state, .damaged)
        XCTAssertFalse(FileManager.default.fileExists(atPath: files.part(files.files[1]).path))
        XCTAssertFalse(files.isInstalled)
        // Try again with the right bytes.
        fetcher.bodies = bodies
        store.download()
        await store.settle()
        XCTAssertEqual(store.state, .installed)
    }

    func testNoRoomIsSaidBeforeAnythingIsFetched() async throws {
        let fetcher = FakeFetcher()
        fetcher.bodies = bodies
        let files = manifest(bodies, sizes: ["model.safetensors": 1 << 50])
        let store = store(files, fetcher)
        store.download()
        await store.settle()
        guard case .noRoom(let needed) = store.state else { return XCTFail("\(store.state)") }
        XCTAssertGreaterThan(needed, 0)
        XCTAssertTrue(fetcher.calls.isEmpty)
    }

    func testAnInstalledModelCanBeKeptAndNotUsed() async throws {
        let fetcher = FakeFetcher()
        fetcher.bodies = bodies
        let events = Events()
        let files = manifest(bodies)
        let store = store(files, fetcher, events: events)
        XCTAssertFalse(store.chosen, "neither asked for nor there")
        store.download()
        XCTAssertTrue(store.chosen, "asked for, on its way")
        await store.settle()
        XCTAssertEqual(store.state, .installed)
        XCTAssertTrue(store.inUse)
        XCTAssertTrue(store.chosen)

        await store.use(false)
        XCTAssertEqual(store.state, .installed, "the files stay")
        XCTAssertTrue(files.isInstalled)
        XCTAssertFalse(store.inUse)
        XCTAssertFalse(store.chosen)
        XCTAssertFalse(LocalModelStore.isInUse(defaults: defaults))
        XCTAssertEqual(events.unloaded, 1, "its memory goes at once")
        XCTAssertNil(LocalModel.usableLocation(defaults: defaults), "nothing runs on a model set aside")

        await store.use(true)
        XCTAssertTrue(store.chosen)
        XCTAssertEqual(events.unloaded, 1)

        await store.use(false)
        await store.remove()
        XCTAssertTrue(LocalModelStore.isInUse(defaults: defaults), "a model downloaded again is used")
    }

    func testTheSettingsRowSaysAModelIsKeptAndNotUsed() {
        XCTAssertTrue(LocalModelOutlook.describe(.installed).title.hasSuffix("installed"))
        let aside = LocalModelOutlook.describe(.installed, inUse: false)
        XCTAssertTrue(aside.title.contains("not in use"))
        XCTAssertTrue(aside.detail.contains("on disk"))
    }

    func testRemoveLetsTheMemoryGoThenTheFiles() async throws {
        let fetcher = FakeFetcher()
        fetcher.bodies = bodies
        let events = Events()
        let files = manifest(bodies)
        let store = store(files, fetcher, events: events)
        store.download()
        await store.settle()
        await store.remove()
        XCTAssertEqual(store.state, .absent)
        XCTAssertEqual(events.unloaded, 1)
        XCTAssertEqual(events.changed, 2)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
        XCTAssertFalse(defaults.bool(forKey: LocalModelStore.wantedKey))
    }

    func testCancelForgetsTheDownload() async throws {
        let fetcher = FakeFetcher()
        fetcher.bodies = bodies
        fetcher.breakAfter = ["model.safetensors": 10]
        let files = manifest(bodies)
        let store = store(files, fetcher)
        store.retryDelays = []
        store.download()
        await store.settle()
        store.cancel()
        XCTAssertEqual(store.state, .absent)
        XCTAssertEqual(files.received, 0)
        XCTAssertFalse(defaults.bool(forKey: LocalModelStore.wantedKey))
    }

    func testAnEarlierRevisionGoesWhenTheNewOneIsFetched() async throws {
        let old = root.appendingPathComponent("rev0", isDirectory: true)
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        try Data("old".utf8).write(to: old.appendingPathComponent("model.safetensors"))
        let fetcher = FakeFetcher()
        fetcher.bodies = bodies
        let store = store(manifest(bodies), fetcher)
        store.download()
        await store.settle()
        XCTAssertFalse(FileManager.default.fileExists(atPath: old.path))
        let excluded = try root.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup
        XCTAssertEqual(excluded, true)
    }

    func testNotOfferedNeverDownloads() async throws {
        let fetcher = FakeFetcher()
        let store = store(manifest(bodies), fetcher, offered: false)
        XCTAssertEqual(store.state, .notOffered)
        store.download()
        await store.settle()
        XCTAssertTrue(fetcher.calls.isEmpty)
    }

    func testThePinnedManifestIsWhole() {
        XCTAssertEqual(LocalModel.revision.count, 40)
        XCTAssertTrue(LocalModel.files.allSatisfy { $0.sha256.count == 64 && $0.size > 0 })
        XCTAssertEqual(LocalModel.files.last?.name, "model.safetensors")
        for needed in ["config.json", "tokenizer.json", "tokenizer_config.json", "chat_template.jinja"] {
            XCTAssertTrue(LocalModel.files.contains { $0.name == needed }, needed)
        }
        XCTAssertEqual(LocalModel.size, 5_179_239_349)
    }
}

@MainActor
final class LocalIntelligenceStatusTests: XCTestCase {
    func testLocalAloneOffersTheFeaturesItRuns() {
        let status = IntelligenceStatus(read: { .unsupported }, readLocal: { .available })
        XCTAssertTrue(status.anyModel)
        XCTAssertTrue(status.offers(.messageSummary))
        XCTAssertTrue(status.offers(.explainFailure))
        let none = IntelligenceStatus(read: { .off }, readLocal: { .unsupported })
        XCTAssertFalse(none.anyModel)
        XCTAssertFalse(none.offers(.messageSummary))
    }

    func testTheWordsBeforeTheDownloadSayWhatItCosts() {
        let words = LocalModelOutlook.describe(.absent)
        XCTAssertTrue(words.title.contains(LocalModel.name))
        XCTAssertTrue(words.title.contains("GB"))
        for fact in ["Hugging Face", "memory", "power", "Remove"] { XCTAssertTrue(words.detail.contains(fact), fact) }
        XCTAssertTrue(LocalModelOutlook.describe(.downloading(received: 1, total: 2)).title.hasPrefix("Downloading"))
    }
}

/// The real fetcher against Hugging Face, on the smallest pinned file, in two byte ranges.
final class ModelFetcherNetworkTests: XCTestCase {
    func testFetchesAndResumesARange() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["DEVER_TEST_NETWORK"] == "1", "needs the network")
        let file = try XCTUnwrap(LocalModel.files.first { $0.name == "config.json" })
        let part = FileManager.default.temporaryDirectory.appendingPathComponent("config-\(UUID().uuidString).part")
        defer { try? FileManager.default.removeItem(at: part) }
        let fetcher = URLSessionModelFetcher()
        // The first 1,000 bytes, as if the connection had dropped there.
        try await fetcher.fetch(LocalModel.url(file), into: part, from: 0) { _ in }
        let whole = try Data(contentsOf: part)
        try whole.prefix(1_000).write(to: part)
        try await fetcher.fetch(LocalModel.url(file), into: part, from: 1_000) { _ in }
        XCTAssertEqual(try LocalModelFiles.sha256(part), file.sha256)
    }
}

private final class ResidentPhaseBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: ResidentPhase?
    var value: ResidentPhase? { lock.withLock { _value } }
    func set(_ phase: ResidentPhase) { lock.withLock { _value = phase } }
}

@MainActor
final class LocalModelActivityTests: XCTestCase {
    func testAnAnswerIsCountedWhenWritingEnds() {
        let activity = LocalModelActivity(idle: .seconds(180))
        let start = Date(timeIntervalSince1970: 1_000)
        activity.record(.loading, order: 1, at: start)
        activity.record(.busy, order: 2, at: start)
        XCTAssertEqual(activity.phase, .writing)
        XCTAssertEqual(activity.answers, 0)
        activity.record(.ready, order: 3, at: start.addingTimeInterval(5))
        XCTAssertEqual(activity.phase, .ready)
        XCTAssertEqual(activity.answers, 1)
        XCTAssertEqual(activity.freesAt, start.addingTimeInterval(185))
        activity.record(.unloaded, order: 4)
        XCTAssertEqual(activity.phase, .asleep)
        XCTAssertNil(activity.freesAt)
    }

    func testAReportOvertakenByALaterOneIsDropped() {
        let activity = LocalModelActivity()
        activity.record(.ready, order: 3)
        activity.record(.busy, order: 2)
        XCTAssertEqual(activity.phase, .ready)
        XCTAssertEqual(activity.answers, 0)
    }
}
