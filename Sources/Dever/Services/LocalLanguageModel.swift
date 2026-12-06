import Foundation
import MLX
import MLXGuidedGeneration
import MLXLLM
import MLXLMCommon
import Tokenizers

// Local Intelligence: Gemma 4 E4B, downloaded on the user's yes and run in Dever's own process
// through MLX (docs/local-model-benchmark.md, section 9; docs/on-device-ai.md). The only file that
// imports MLX. Every answer is forced to a JSON Schema, as the system model's are to a @Generable
// type, so the rest of the app sees the same `LanguageModel`, the same answers, the same errors.

/// The shape of a guided answer for a model that reads JSON Schema: the schema that forces the
/// form, and the lines that tell the model what each field holds (the system model reads its
/// `@Guide` descriptions; this one reads these, after the feature's instructions).
struct AnswerShape: Sendable {
    enum Kind: Sendable, Equatable {
        case string
        case boolean
        case oneOf([String])
    }

    struct Field: Sendable {
        var name: String
        var kind: Kind
        var description: String
    }

    /// In the order the model writes them: what it decides first comes first.
    var fields: [Field]

    /// A JSON Schema of one object with every field required and nothing else.
    var schema: String {
        var properties: [String] = []
        for field in fields {
            let type: String
            switch field.kind {
            case .string: type = #"{"type":"string"}"#
            case .boolean: type = #"{"type":"boolean"}"#
            case .oneOf(let values): type = #"{"type":"string","enum":["# + values.map(Self.quoted).joined(separator: ",") + "]}"
            }
            properties.append("\(Self.quoted(field.name)):\(type)")
        }
        return #"{"type":"object","properties":{"# + properties.joined(separator: ",") + #"},"required":["#
            + fields.map { Self.quoted($0.name) }.joined(separator: ",") + #"],"additionalProperties":false}"#
    }

    /// What the instructions add so that the model knows what goes where.
    var instructions: String {
        "Answer with one JSON object with these fields, in this order:\n"
            + fields.map { "- \($0.name): \($0.description)" }.joined(separator: "\n")
    }

    private static func quoted(_ text: String) -> String {
        let data = try? JSONSerialization.data(withJSONObject: [text], options: [.withoutEscapingSlashes])
        return data.flatMap { String(data: $0, encoding: .utf8) }.map { String($0.dropFirst().dropLast()) } ?? "\"\""
    }

    /// The system model's `MessageSummaryShape`, reworded for Gemma, which filed polite asks
    /// ("would be great if you could") and assigned tickets as Update: the kind is decided first,
    /// a request is one however it is put, and its sentence says who asks whom. Apple's model
    /// already got these right and invents ticket numbers with this wording, so it keeps its own.
    static let messageSummary = AnswerShape(fields: [
        Field(name: "kind", kind: .oneOf(MessageSummary.kinds), description: "Request: the author asks someone to do, send, check, fix, look at or decide something, however politely or indirectly it is put (a wish, a 'would be great if you could', a task assigned to someone). Question: the author asks for an answer or an opinion. Problem: a bug, a failure, a delay or a risk is reported and no one in particular is asked. Update: only when nothing at all is asked of anyone and no bug, failure, delay or risk is reported, such as progress, news, a decision, a welcome"),
        Field(name: "summary", kind: .string, description: "The point of the message in one short full sentence of at most 14 words, understandable by someone who has not read the channel. When the message asks something of someone, the sentence says who asks whom to do what, starting with the author's name, and names the feature or ticket the ask is about. Otherwise it names who or what it is about, then what is wrong, decided or announced"),
    ])

    /// The benchmark's issue summary (job f), in its words.
    static let issueSummary = AnswerShape(fields: [
        Field(name: "standing", kind: .string, description: "Where the issue stands now, in one sentence of at most 25 words: the latest state of the work or the latest decision"),
        Field(name: "toSettle", kind: .string, description: "What is left to settle, in one sentence of at most 25 words: the open question, the pending decision or the next step, and who it waits for. Empty when nothing is left to settle"),
    ])

    /// The system model's `FailureShape`: the model decides, then points at the line, then writes.
    static let failure = AnswerShape(fields: [
        Field(name: "logStatesTheError", kind: .boolean, description: "True only when a line of the log reports the error that made the step fail. False when the step only stops with an exit code and no line says what went wrong"),
        Field(name: "line", kind: .string, description: "The one line of the log that states the error, copied exactly as written. Empty when the log does not state the error"),
        Field(name: "sentence", kind: .string, description: "What failed and why, in one sentence of at most 25 words, using only what the log shows. Empty when the log does not state the error"),
    ])
}

/// Gemma 4 E4B on this Mac. Loaded on first use, unloaded after `idle` without use; the one
/// generation at a time is `Intelligence`'s queue.
final class LocalLanguageModel: LanguageModel, @unchecked Sendable {
    /// The model's files once downloaded and checked; nil while there are none.
    private let location: @Sendable () -> URL?
    private let resident: ResidentModel<Engine>

    /// What one answer may hold, prompt included. The model takes 128,000 tokens; time and memory
    /// grow with the input, and no feature needs more than a long issue (about 4,000).
    static let contextLimit = 8_192

    /// How long the model stays in memory after its last use.
    static let idle: Duration = .seconds(180)

    init(location: @escaping @Sendable () -> URL?, idle: Duration = LocalLanguageModel.idle,
         report: @escaping @Sendable (ResidentPhase, Int) -> Void = { phase, order in
             Task { @MainActor in LocalModelActivity.shared.record(phase, order: order) }
         }) {
        self.location = location
        resident = ResidentModel(idle: idle, load: Engine.load, unloaded: { Memory.clearCache() }, report: report)
    }

    /// Development and real-model tests: `DEVER_LOCAL_MODEL=<folder>` points at a copy of the
    /// model's files, used as if Dever had downloaded them.
    static var developmentLocation: URL? {
        guard let path = ProcessInfo.processInfo.environment["DEVER_LOCAL_MODEL"], !path.isEmpty else { return nil }
        let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true)
        return FileManager.default.fileExists(atPath: url.appendingPathComponent("config.json").path) ? url : nil
    }

    var availability: IntelligenceAvailability { location() == nil ? .unsupported : .available }

    var isLocal: Bool { true }

    var contextSize: Int { Self.contextLimit }

    /// Counted without loading the model: the estimate leaves a margin over Gemma's tokenizer,
    /// which counts about four characters a token in English and French.
    func tokenCount(_ text: String) async -> Int { TextBudget.estimate(text) }

    /// Whether the model is in memory now.
    var isLoaded: Bool { get async { await resident.isLoaded } }

    /// Lets the memory go at once (the model was removed, Local Intelligence switched off).
    func unload() async { await resident.unload() }

    func respond(instructions: String, prompt: String, maximumTokens: Int?) async throws -> String {
        try await run { engine in
            try await engine.container.perform { context in
                let input = try await context.processor.prepare(input: Self.input(instructions, prompt))
                // The benchmark's sampling: some variety, nothing far-fetched.
                let parameters = GenerateParameters(maxTokens: maximumTokens ?? 400, temperature: 0.4, topP: 0.9)
                var text = ""
                for await piece in try MLXLMCommon.generate(input: input, parameters: parameters, context: context) {
                    if Task.isCancelled { break }
                    if case .chunk(let chunk) = piece { text += chunk }
                }
                return text.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
    }

    func summarise(instructions: String, prompt: String) async throws -> MessageSummaryAnswer {
        struct Shape: Decodable { var summary: String; var kind: String }
        let shape: Shape = try await guided(instructions: instructions, prompt: prompt, shape: .messageSummary, maximumTokens: 160)
        return MessageSummaryAnswer(kind: shape.kind, summary: shape.summary)
    }

    func explainFailure(instructions: String, prompt: String) async throws -> FailureAnswer {
        struct Shape: Decodable { var logStatesTheError: Bool; var line: String; var sentence: String }
        let shape: Shape = try await guided(instructions: instructions, prompt: prompt, shape: .failure, maximumTokens: 320)
        return FailureAnswer(stated: shape.logStatesTheError, line: shape.line, sentence: shape.sentence)
    }

    func summariseIssue(instructions: String, prompt: String) async throws -> IssueSummaryAnswer {
        struct Shape: Decodable { var standing: String; var toSettle: String }
        let shape: Shape = try await guided(instructions: instructions, prompt: prompt, shape: .issueSummary, maximumTokens: 200)
        return IssueSummaryAnswer(standing: shape.standing, toSettle: shape.toSettle)
    }

    /// One answer forced to `shape`, decoded. Greedy, though the GPU's sums make passes differ now and then.
    func guided<T: Decodable>(instructions: String, prompt: String, shape: AnswerShape, maximumTokens: Int) async throws -> T {
        let schema = shape.schema
        let instructions = instructions + "\n" + shape.instructions
        let json: String = try await run { engine in
            try await engine.container.perform { context in
                let grammar = try engine.grammar(context.tokenizer)
                let constraint = try GrammarConstraint(tokenizer: grammar, jsonSchema: schema,
                                                       fastForward: true, hostTokenizer: context.tokenizer)
                let input = try await context.processor.prepare(input: Self.input(instructions, prompt))
                var text = ""
                try GuidedGenerationLoop.run(input: input, context: context, constraint: constraint,
                                             maxTokens: maximumTokens, vocabSize: grammar.vocabSize) { piece in
                    text += piece
                    return !Task.isCancelled
                }
                return text
            }
        }
        return try JSONDecoder().decode(T.self, from: Data(json.utf8))
    }

    private func run<T: Sendable>(_ body: @Sendable (Engine) async throws -> T) async throws -> T {
        guard let url = location() else { throw IntelligenceError.unavailable }
        return try await resident.use(url, body)
    }

    /// A system turn with the instructions, a user turn with the input, no thinking.
    private static func input(_ instructions: String, _ prompt: String) -> UserInput {
        UserInput(chat: [.system(instructions), .user(prompt)], additionalContext: ["enable_thinking": false])
    }
}

/// The model in memory and what guided answers need of its vocabulary, built once per load.
private final class Engine: @unchecked Sendable {
    let container: ModelContainer
    /// Read and written only inside `container.perform`, which runs one closure at a time.
    private var grammarTokenizer: GrammarTokenizer?

    init(container: ModelContainer) { self.container = container }

    @Sendable static func load(_ url: URL) async throws -> Engine {
        // Freed buffers are kept for reuse up to this much, not up to the machine's memory.
        Memory.cacheLimit = 256 * 1_048_576
        return Engine(container: try await loadModelContainer(from: url, using: TransformersTokenizerLoader()))
    }

    func grammar(_ tokenizer: any MLXLMCommon.Tokenizer) throws -> GrammarTokenizer {
        if let grammarTokenizer { return grammarTokenizer }
        let vocab = TokenizerVocabExtractor.extractForGrammar(from: tokenizer)
        let built = try GrammarTokenizer(vocab: vocab.vocab, vocabType: vocab.vocabType,
                                         eosTokenId: Int32(tokenizer.eosTokenId ?? 0))
        grammarTokenizer = built
        return built
    }
}

/// swift-transformers' tokenizer behind mlx-swift-lm's protocol (what its Hugging Face macros
/// generate, written out to keep swift-syntax out of the build).
private struct TransformersTokenizerLoader: MLXLMCommon.TokenizerLoader {
    func load(from directory: URL) async throws -> any MLXLMCommon.Tokenizer {
        TransformersTokenizer(upstream: try await AutoTokenizer.from(modelFolder: directory))
    }
}

private struct TransformersTokenizer: MLXLMCommon.Tokenizer {
    let upstream: any Tokenizers.Tokenizer

    func encode(text: String, addSpecialTokens: Bool) -> [Int] { upstream.encode(text: text, addSpecialTokens: addSpecialTokens) }
    func decode(tokenIds: [Int], skipSpecialTokens: Bool) -> String { upstream.decode(tokens: tokenIds, skipSpecialTokens: skipSpecialTokens) }
    func convertTokenToId(_ token: String) -> Int? { upstream.convertTokenToId(token) }
    func convertIdToToken(_ id: Int) -> String? { upstream.convertIdToToken(id) }
    var bosToken: String? { upstream.bosToken }
    var eosToken: String? { upstream.eosToken }
    var unknownToken: String? { upstream.unknownToken }

    func applyChatTemplate(messages: [[String: any Sendable]], tools: [[String: any Sendable]]?,
                           additionalContext: [String: any Sendable]?) throws -> [Int] {
        do {
            return try upstream.applyChatTemplate(messages: messages, tools: tools, additionalContext: additionalContext)
        } catch Tokenizers.TokenizerError.missingChatTemplate {
            throw MLXLMCommon.TokenizerError.missingChatTemplate
        }
    }
}
