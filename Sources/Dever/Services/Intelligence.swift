import Foundation
import NaturalLanguage
#if canImport(FoundationModels)
import FoundationModels
#endif

// The Mac's own language model (Apple Intelligence, the Foundation Models framework), and the
// only file that imports it. Rules and decisions: docs/on-device-ai.md. The app runs on macOS 14;
// everything here answers "unsupported" where the framework or the model does not exist, and the
// rest of the app only ever sees `IntelligenceAvailability` and plain strings.

/// Whether the system model can be used right now, in the app's own words.
enum IntelligenceAvailability: String, Equatable, Sendable {
    /// Ready to generate.
    case available
    /// The Mac can run it but the model is not there: still downloading, or held back by the
    /// system (Siri's language and the Mac's differ, say). The API does not say which.
    case notReady
    /// Apple Intelligence is switched off in System Settings.
    case off
    /// macOS before 26, or a Mac that can never run it. Nothing to show, nothing to fix.
    case unsupported

    /// The user can do something about it in System Settings.
    var fixable: Bool { self == .off || self == .notReady }
}

/// What the system model is asked, behind a protocol so tests and snapshots run without it.
protocol LanguageModel: Sendable {
    var availability: IntelligenceAvailability { get }
    /// Tokens one session holds, instructions and answer included; 0 when unknown.
    var contextSize: Int { get }
    /// Tokens `text` costs. An estimate where the system cannot count.
    func tokenCount(_ text: String) async -> Int
    /// One answer to one prompt, in a fresh session. Throws on refusal, guardrail, overflow.
    func respond(instructions: String, prompt: String, maximumTokens: Int?) async throws -> String
    /// One message shortened: what kind of message it is, and its point in a sentence.
    func summarise(instructions: String, prompt: String) async throws -> MessageSummaryAnswer
    /// A failed step read from the end of its log: whether the log states the error, the line
    /// that does, and one sentence.
    func explainFailure(instructions: String, prompt: String) async throws -> FailureAnswer
    /// A long issue in two sentences: where it stands, what is left to settle.
    func summariseIssue(instructions: String, prompt: String) async throws -> IssueSummaryAnswer
    /// Gemma on this Mac rather than Apple's model: a few instructions are worded for each.
    var isLocal: Bool { get }
}

extension LanguageModel {
    var isLocal: Bool { false }

    /// Out of the system model's reach (local-model-benchmark.md, section 4): only Local
    /// Intelligence answers it.
    func summariseIssue(instructions: String, prompt: String) async throws -> IssueSummaryAnswer {
        throw IntelligenceError.unavailable
    }
}

/// What the model says of one issue.
struct IssueSummaryAnswer: Equatable, Sendable {
    var standing: String
    /// Empty when nothing is left to settle.
    var toSettle: String
}

/// What the model says of one message.
struct MessageSummaryAnswer: Equatable, Sendable {
    /// One of `MessageSummary.kinds`: what the message expects of its readers.
    var kind: String
    var summary: String
}

#if canImport(FoundationModels)
@available(macOS 26.0, *)
@Generable
private struct MessageSummaryShape {
    @Guide(description: "The point of the message in one short full sentence of at most 14 words, understandable by someone who has not read the channel: who or what it is about, and what is asked, wrong, decided or announced")
    var summary: String
    @Guide(description: "Request: the author asks someone to do, send, check, fix or decide something. Question: the author asks for an answer or an opinion. Problem: a bug, a failure, a delay or a risk is reported and no one in particular is asked. Update: only when nothing is asked and no bug, failure, delay or risk is reported, such as progress, news, a decision, a welcome",
           .anyOf(["Request", "Question", "Problem", "Update"]))
    var kind: String
}

@available(macOS 26.0, *)
@Generable
private struct FailureShape {
    // In this order: the model decides, then points at the line, and only then writes.
    @Guide(description: "True only when a line of the log reports the error that made the step fail. False when the step only stops with an exit code and no line says what went wrong")
    var logStatesTheError: Bool
    @Guide(description: "The one line of the log that states the error, copied exactly as written. Empty when the log does not state the error")
    var line: String
    @Guide(description: "What failed and why, in one sentence of at most 25 words, using only what the log shows. Empty when the log does not state the error")
    var sentence: String
}
#endif

enum IntelligenceError: Error, Equatable {
    case unavailable
    /// The input does not fit the model's context; the caller shows nothing (rule 4).
    case tooLong
    /// The model answered and had nothing worth showing for this input: asking again with the
    /// same input gives the same. Unlike `unavailable` or a failure, which may pass.
    case silent

    /// Whether this answer holds for the input it was given, so that the input is not asked about again.
    static func isFinal(_ error: Error) -> Bool {
        guard let error = error as? IntelligenceError else { return false }
        return error == .silent || error == .tooLong
    }
}

/// The system model. Every member checks the OS and the framework itself.
struct SystemLanguageModelClient: LanguageModel {
    var availability: IntelligenceAvailability {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            switch SystemLanguageModel.default.availability {
            case .available: return .available
            case .unavailable(.appleIntelligenceNotEnabled): return .off
            case .unavailable(.modelNotReady): return .notReady
            case .unavailable(.deviceNotEligible): return .unsupported
            case .unavailable: return .notReady
            }
        }
        #endif
        return .unsupported
    }

    var contextSize: Int {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) { return SystemLanguageModel.default.contextSize }
        #endif
        return 0
    }

    func tokenCount(_ text: String) async -> Int {
        #if canImport(FoundationModels)
        if #available(macOS 26.4, *), let n = try? await SystemLanguageModel.default.tokenCount(for: text) {
            return n
        }
        #endif
        return TextBudget.estimate(text)
    }

    func respond(instructions: String, prompt: String, maximumTokens: Int?) async throws -> String {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            guard SystemLanguageModel.default.availability == .available else { throw IntelligenceError.unavailable }
            let session = LanguageModelSession(instructions: instructions)
            let options = GenerationOptions(maximumResponseTokens: maximumTokens)
            return try await session.respond(to: prompt, options: options).content
        }
        #endif
        throw IntelligenceError.unavailable
    }

    func summarise(instructions: String, prompt: String) async throws -> MessageSummaryAnswer {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            guard SystemLanguageModel.default.availability == .available else { throw IntelligenceError.unavailable }
            let session = LanguageModelSession(instructions: instructions)
            let shape = try await session.respond(to: prompt, generating: MessageSummaryShape.self,
                                                  options: GenerationOptions(maximumResponseTokens: 100)).content
            return MessageSummaryAnswer(kind: shape.kind, summary: shape.summary)
        }
        #endif
        throw IntelligenceError.unavailable
    }

    func explainFailure(instructions: String, prompt: String) async throws -> FailureAnswer {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            guard SystemLanguageModel.default.availability == .available else { throw IntelligenceError.unavailable }
            let session = LanguageModelSession(instructions: instructions)
            let shape = try await session.respond(to: prompt, generating: FailureShape.self,
                                                  options: GenerationOptions(maximumResponseTokens: 200)).content
            return FailureAnswer(stated: shape.logStatesTheError, line: shape.line, sentence: shape.sentence)
        }
        #endif
        throw IntelligenceError.unavailable
    }

    /// Calls `change` once, the next time the system's availability moves; the caller re-arms.
    static func onAvailabilityChange(_ change: @escaping @Sendable () -> Void) {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            withObservationTracking { _ = SystemLanguageModel.default.availability } onChange: { change() }
        }
        #endif
    }
}

/// The one door to the models: one generation at a time (the framework refuses concurrent
/// requests, the chip is shared with the system, and two models at once would double the memory),
/// what is on screen before what is not, and each feature on the model that does it best.
actor Intelligence {
    static let shared = Intelligence(model: SystemLanguageModelClient(),
                                     local: LocalLanguageModel(location: { LocalLanguageModel.developmentLocation ?? LocalModel.usableLocation() }))

    enum Priority: Int, Sendable { case background, onScreen }

    /// Which model a feature runs on.
    enum Route: Equatable, Sendable { case system, local }

    /// The system model, Apple's.
    let model: LanguageModel
    /// Local Intelligence, Gemma 4 E4B run by Dever; unavailable until downloaded.
    let local: LanguageModel?
    private var busy = false
    private var waiting: [(priority: Priority, resume: CheckedContinuation<Void, Never>)] = []

    init(model: LanguageModel, local: LanguageModel? = nil) {
        self.model = model
        self.local = local
    }

    /// Where `feature` runs, or nil where no model can run it now. Local Intelligence takes
    /// every feature once installed (better and faster on all of them, docs/local-model-benchmark.md
    /// section 4); the issue summary exists only there, out of the system model's reach.
    nonisolated static func route(_ feature: IntelligenceFeature, system: IntelligenceAvailability,
                                  local: IntelligenceAvailability) -> Route? {
        if local == .available, feature != .detectedMentions { return .local }
        if feature == .issueSummary { return nil }
        return system == .available ? .system : nil
    }

    /// Lets Local Intelligence's memory go at once: the model is being removed.
    func unloadLocal() async {
        await (local as? LocalLanguageModel)?.unload()
    }

    nonisolated func route(_ feature: IntelligenceFeature) -> Route? {
        Self.route(feature, system: model.availability, local: local?.availability ?? .unsupported)
    }

    /// Runs `work` alone on the model `feature` is routed to (the system model when no feature
    /// is named), after anything of higher priority already waiting.
    func perform<T: Sendable>(_ priority: Priority, for feature: IntelligenceFeature? = nil,
                              _ work: @Sendable (LanguageModel) async throws -> T) async throws -> T {
        let chosen: LanguageModel
        if let feature {
            switch route(feature) {
            case .system: chosen = model
            case .local: chosen = local ?? model
            case nil: throw IntelligenceError.unavailable
            }
        } else {
            guard model.availability == .available else { throw IntelligenceError.unavailable }
            chosen = model
        }
        await acquire(priority)
        defer { release() }
        return try await work(chosen)
    }

    private func acquire(_ priority: Priority) async {
        guard busy else { busy = true; return }
        await withCheckedContinuation { waiting.append((priority, $0)) }
    }

    private func release() {
        // On screen first; among equals, the oldest.
        if let next = waiting.firstIndex(where: { $0.priority == .onScreen }) ?? waiting.indices.first {
            waiting.remove(at: next).resume.resume()
        } else {
            busy = false
        }
    }

    /// The language most of `text` is written in ("fr", "en"), or nil when it cannot tell.
    nonisolated static func language(of text: String) -> String? {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(String(text.prefix(4_000)))
        guard let language = recognizer.dominantLanguage, language != .undetermined else { return nil }
        return language.rawValue
    }
}

/// What fits in the model's context. The window is small (docs/on-device-ai.md, section 2), so
/// every feature says what it keeps when its input is too long, and this does the counting.
enum TextBudget {
    /// Tokens kept free for the answer.
    static let answerReserve = 400

    /// Tokens for `text` when the system cannot count: French and English run near four
    /// characters a token; three keeps a margin.
    static func estimate(_ text: String) -> Int { (text.count + 2) / 3 }

    /// Tokens left for the input once the instructions and the answer have their room.
    static func room(contextSize: Int, instructions: Int, reserve: Int = answerReserve) -> Int {
        max(0, contextSize - instructions - reserve)
    }

    /// The newest items that fit `room`, in their original order. `costs` is parallel to `items`,
    /// oldest first. `required` leading items (a thread's parent, an issue's description) are
    /// always kept; nil when they alone do not fit.
    static func newestThatFit<T>(_ items: [T], costs: [Int], room: Int, required: Int = 0) -> [T]? {
        precondition(items.count == costs.count)
        let head = min(required, items.count)
        var left = room - costs.prefix(head).reduce(0, +)
        guard left >= 0 else { return nil }
        var start = items.count
        while start > head, costs[start - 1] <= left {
            left -= costs[start - 1]
            start -= 1
        }
        return Array(items.prefix(head)) + Array(items[start...])
    }
}
