import Foundation

// A long Linear issue in two sentences (docs/on-device-ai.md, 5.5): where it stands, what is left
// to settle. Local Intelligence only: Apple's model got 0 of 3 right (local-model-benchmark.md,
// section 4), Gemma 4 E4B 3 of 3. Reads the issue detail `IssueStore` already holds; memory only,
// keyed by issue and its version.

enum IssueSummary {
    /// Starting points (on-device-ai.md, 10): an issue shorter than this is read faster than its summary.
    static let minimumCharacters = 1_500
    static let minimumComments = 6
    /// Characters a sentence may hold (25 words, with room); past it the sentence is not shown.
    static let longestSentence = 220
    /// Raised when the instructions change: texts of an earlier revision are written again.
    static let revision = 1

    struct Comment: Equatable, Sendable {
        let author: String
        let text: String
    }

    struct Input: Equatable, Sendable {
        let title: String
        let description: String
        /// Oldest first.
        let comments: [Comment]
        /// English name of the language to write in ("French").
        let language: String

        var length: Int { description.count + comments.reduce(0) { $0 + $1.text.count } }
    }

    static func subject(_ issueID: String) -> IntelligenceStore.Subject {
        .init(feature: .issueSummary, id: issueID)
    }

    /// What the summary was written from: an edit, a new or changed comment is another input.
    static func version(_ detail: LinearIssueDetail) -> String {
        let latest = detail.thread.map(\.updatedAt).max() ?? ""
        return "\(revision)|\(detail.updatedAt)|\(detail.thread.count)|\(latest)"
    }

    /// The issue as the model reads it, or nil when it is short enough to read.
    static func input(_ detail: LinearIssueDetail, languageCode: (String) -> String) -> Input? {
        let comments = detail.thread.map { Comment(author: $0.authorName, text: plain($0.body)) }
            .filter { !$0.text.isEmpty }
        let description = plain(detail.description ?? "")
        let sample = ([detail.title, description] + comments.map(\.text)).joined(separator: "\n")
        let language = Locale(identifier: "en_US").localizedString(forLanguageCode: languageCode(sample)) ?? "English"
        let input = Input(title: detail.title, description: description, comments: comments, language: language)
        return isLong(input) ? input : nil
    }

    static func isLong(_ input: Input) -> Bool {
        input.length >= minimumCharacters || input.comments.count >= minimumComments
    }

    /// Markdown as plain text: pictures and HTML go, a link keeps its words, runs of space shrink.
    static func plain(_ markdown: String) -> String {
        markdown
            .replacingOccurrences(of: #"!\[[^\]]*\]\([^)]*\)"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\[([^\]]*)\]\([^)]*\)"#, with: "$1", options: .regularExpression)
            .replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"[ \t]+"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The instructions measured in the benchmark (job f).
    static func instructions(_ language: String) -> String {
        """
        You sum up one issue of an issue tracker for someone who has to pick it up: its title and description, then its comments, oldest first.
        Write in \(language). Two sentences of at most 25 words each. The first says where the issue stands now: the latest state of the work or the latest decision, not its history. When a later comment changes or reverses an earlier one, the later one counts. The second says what is left to settle: the open question, the pending decision or the next step, and who it waits for when the comments say so; leave it empty when nothing is left to settle.
        Keep names, numbers and identifiers exactly as written. Use only what the issue says, and do not make a statement stronger than the issue does.
        """
    }

    /// Title and description always; then the newest comments that fit `room`, in their order.
    /// Nil when the title and description alone do not fit (rule 4: no summary). `covered` is the
    /// number of comments kept.
    static func prompt(_ input: Input, room: Int, cost: (String) async -> Int) async -> (text: String, covered: Int)? {
        let head = "Title: \(input.title)\n\nDescription: \(input.description.isEmpty ? "(none)" : input.description)"
        let lines = input.comments.enumerated().map { "Comment \($0.offset + 1) — \($0.element.author): \($0.element.text)" }
        var costs = [await cost(head)]
        for line in lines { costs.append(await cost(line)) }
        guard let kept = TextBudget.newestThatFit([head] + lines, costs: costs, room: room, required: 1) else { return nil }
        return (kept.joined(separator: "\n\n"), kept.count - 1)
    }

    /// What is shown of the answer: one or two sentences, each a whole one of reasonable length;
    /// the note says what was read when the comments did not all fit.
    static func text(from answer: IssueSummaryAnswer, covered: Int, of total: Int) -> GeneratedText? {
        func clean(_ text: String) -> String? {
            let plain = text.replacingOccurrences(of: "*", with: "").replacingOccurrences(of: "`", with: "")
                .split(whereSeparator: \.isNewline).joined(separator: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard plain.count > 2, plain.count <= longestSentence else { return nil }
            return plain.prefix(1).uppercased() + plain.dropFirst()
        }
        guard let standing = clean(answer.standing) else { return nil }
        var sentences = [GeneratedText.Sentence(text: standing)]
        if let toSettle = clean(answer.toSettle), toSettle != standing { sentences.append(.init(text: toSettle)) }
        let note = covered < total ? "Covers the description and the last \(covered) of \(total) comments" : nil
        return GeneratedText(sentences: sentences, note: note)
    }

    static let sample = GeneratedText(sentences: [
        .init(text: "Option B is chosen: local dates keep their time zone, and the calendar query changes too."),
        .init(text: "Sam's calendar change waits for review before the 3.5 release."),
    ])

    /// Asks Local Intelligence, ahead of what waits in the background: the issue is on screen.
    static func write(_ input: Input, with intelligence: Intelligence = .shared) async throws -> GeneratedText {
        if IntelligenceStatus.snapshotOverride != nil { return sample }
        return try await intelligence.perform(.onScreen, for: .issueSummary) { model in
            let instructions = instructions(input.language)
            let room = TextBudget.room(contextSize: model.contextSize, instructions: await model.tokenCount(instructions), reserve: 300)
            guard let prompt = await prompt(input, room: room, cost: model.tokenCount) else {
                MessageSummary.log.notice("issue summary: silent, the description alone does not fit")
                throw IntelligenceError.tooLong
            }
            let answer = try await model.summariseIssue(instructions: instructions, prompt: prompt.text)
            guard let text = text(from: answer, covered: prompt.covered, of: input.comments.count) else {
                MessageSummary.log.notice("issue summary: silent, the answer was empty or too long")
                throw IntelligenceError.unavailable
            }
            MessageSummary.log.notice("issue summary: written from \(input.length) characters, \(prompt.covered) of \(input.comments.count) comments")
            return text
        }
    }
}
