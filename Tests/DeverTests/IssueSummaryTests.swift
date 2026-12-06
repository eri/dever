import XCTest
@testable import Dever

/// An issue detail as Linear's API returns it, with only what the summary reads.
func issueDetail(id: String = "i1", title: String = "Streak counter", description: String?,
                 comments: [(String, String)], updatedAt: String = "2026-11-03T10:00:00.000Z") throws -> LinearIssueDetail {
    let nodes: [[String: Any]] = comments.enumerated().map { index, comment in
        let stamp = String(format: "2026-11-%02dT09:00:00.000Z", index + 1)
        return ["id": "c\(index)", "body": comment.1, "createdAt": stamp, "updatedAt": stamp, "user": ["name": comment.0]]
    }
    var object: [String: Any] = [
        "id": id, "identifier": "APP-1", "title": title, "url": "https://linear.app/x/issue/APP-1",
        "createdAt": "2026-11-01T09:00:00.000Z", "updatedAt": updatedAt, "priority": 0, "priorityLabel": "No priority",
        "state": ["name": "In Progress", "type": "started"], "comments": ["nodes": nodes],
    ]
    if let description { object["description"] = description }
    return try JSONDecoder().decode(LinearIssueDetail.self, from: JSONSerialization.data(withJSONObject: object))
}

/// Local Intelligence as a fake: answers what it is told, records the prompt.
private final class IssueModel: LanguageModel, @unchecked Sendable {
    var availability: IntelligenceAvailability = .available
    var contextSize = 8_192
    var answer = IssueSummaryAnswer(standing: "Option A is preferred for 3.4.1.", toSettle: "Objections are due by Wednesday noon.")
    private(set) var prompts: [String] = []
    func tokenCount(_ text: String) async -> Int { TextBudget.estimate(text) }
    func respond(instructions: String, prompt: String, maximumTokens: Int?) async throws -> String { "" }
    func summarise(instructions: String, prompt: String) async throws -> MessageSummaryAnswer { .init(kind: "Update", summary: "") }
    func explainFailure(instructions: String, prompt: String) async throws -> FailureAnswer { .init(stated: false, line: "", sentence: "") }
    func summariseIssue(instructions: String, prompt: String) async throws -> IssueSummaryAnswer {
        prompts.append(prompt)
        return answer
    }
}

private struct SystemOnly: LanguageModel {
    var availability: IntelligenceAvailability { .available }
    var contextSize: Int { 4096 }
    func tokenCount(_ text: String) async -> Int { TextBudget.estimate(text) }
    func respond(instructions: String, prompt: String, maximumTokens: Int?) async throws -> String { "" }
    func summarise(instructions: String, prompt: String) async throws -> MessageSummaryAnswer { .init(kind: "Update", summary: "") }
    func explainFailure(instructions: String, prompt: String) async throws -> FailureAnswer { .init(stated: false, line: "", sentence: "") }
}

final class IssueSummaryTests: XCTestCase {
    private let english: (String) -> String = { _ in "en" }

    func testOnlyALongIssueIsSummed() throws {
        let short = try issueDetail(description: "A short bug.", comments: [("Ada", "Seen."), ("Sam", "Fixed.")])
        XCTAssertNil(IssueSummary.input(short, languageCode: english))
        let long = try issueDetail(description: String(repeating: "The export drops rows. ", count: 80), comments: [])
        XCTAssertNotNil(IssueSummary.input(long, languageCode: english))
        let chatty = try issueDetail(description: "Short.", comments: (0..<6).map { ("P\($0)", "Comment \($0).") })
        XCTAssertNotNil(IssueSummary.input(chatty, languageCode: english))
    }

    func testANewOrEditedCommentIsAnotherVersion() throws {
        let one = try issueDetail(description: "d", comments: [("Ada", "a")])
        let two = try issueDetail(description: "d", comments: [("Ada", "a"), ("Sam", "b")])
        XCTAssertNotEqual(IssueSummary.version(one), IssueSummary.version(two))
        XCTAssertEqual(IssueSummary.version(one), IssueSummary.version(try issueDetail(description: "d", comments: [("Ada", "a")])))
    }

    func testMarkdownIsReadAsText() {
        XCTAssertEqual(IssueSummary.plain("See ![shot](https://x/y.png) the [PR-12](https://github.com/x) <br>now   please"),
                       "See the PR-12 now please")
    }

    func testTheDescriptionAlwaysAndTheNewestCommentsThatFit() async throws {
        let input = IssueSummary.Input(title: "T", description: "D", comments: (1...5).map { .init(author: "P\($0)", text: String(repeating: "x", count: 90)) }, language: "English")
        let cost: (String) async -> Int = { TextBudget.estimate($0) }
        let all = await IssueSummary.prompt(input, room: 10_000, cost: cost)
        XCTAssertEqual(all?.covered, 5)
        let maybe = await IssueSummary.prompt(input, room: 100, cost: cost)
        let some = try XCTUnwrap(maybe)
        XCTAssertEqual(some.covered, 2)
        XCTAssertTrue(some.text.hasPrefix("Title: T\n\nDescription: D"))
        XCTAssertTrue(some.text.contains("Comment 5 — P5"))
        XCTAssertFalse(some.text.contains("Comment 3 — P3"))
        let none = await IssueSummary.prompt(IssueSummary.Input(title: "T", description: String(repeating: "y", count: 3_000), comments: [], language: "English"), room: 100, cost: cost)
        XCTAssertNil(none, "a description that does not fit: no summary")
    }

    func testWhatIsShown() {
        let both = IssueSummary.text(from: .init(standing: "option A is preferred.", toSettle: "Objections by Wednesday."), covered: 12, of: 12)
        XCTAssertEqual(both?.sentences.map(\.text), ["Option A is preferred.", "Objections by Wednesday."])
        XCTAssertNil(both?.note)
        let settled = IssueSummary.text(from: .init(standing: "Merged in PR-2188.", toSettle: ""), covered: 30, of: 50)
        XCTAssertEqual(settled?.sentences.count, 1)
        XCTAssertEqual(settled?.note, "Covers the description and the last 30 of 50 comments")
        XCTAssertNil(IssueSummary.text(from: .init(standing: "", toSettle: "x"), covered: 1, of: 1))
        XCTAssertNil(IssueSummary.text(from: .init(standing: String(repeating: "w ", count: 200), toSettle: ""), covered: 1, of: 1))
    }

    func testWrittenByLocalIntelligenceAndNeverByTheSystemModel() async throws {
        let local = IssueModel()
        let input = IssueSummary.Input(title: "T", description: "D", comments: [.init(author: "Ada", text: "A")], language: "English")
        let text = try await IssueSummary.write(input, with: Intelligence(model: SystemOnly(), local: local))
        XCTAssertEqual(text.sentences.count, 2)
        XCTAssertEqual(local.prompts.count, 1)
        do {
            _ = try await IssueSummary.write(input, with: Intelligence(model: SystemOnly(), local: nil))
            XCTFail("expected silence without Local Intelligence")
        } catch {
            XCTAssertEqual(error as? IntelligenceError, .unavailable)
        }
    }

    func testTheSwitchShowsOnlyWhereAModelRunsIt() {
        XCTAssertTrue(IntelligenceFeature.built.contains(.issueSummary))
        XCTAssertNil(Intelligence.route(.issueSummary, system: .available, local: .unsupported))
    }
}

extension RealLocalModelTests {
    /// The benchmark's three issues on the real model, through the app's own path. Prints each
    /// summary and checks the words a faithful one keeps.
    func testIssueSummariesOfTheBenchmark() async throws {
        let location = try XCTUnwrap(LocalLanguageModel.developmentLocation)
        let intelligence = Intelligence(model: SystemOnly(), local: LocalLanguageModel(location: { location }))
        for issue in benchmarkIssues {
            let detail = try issueDetail(title: issue.title, description: issue.description, comments: issue.comments)
            let input = try XCTUnwrap(IssueSummary.input(detail, languageCode: { _ in issue.language }))
            let start = Date()
            let text = try await IssueSummary.write(input, with: intelligence)
            let sentences = text.sentences.map(\.text)
            print("issue \(issue.id) in \(String(format: "%.1f", Date().timeIntervalSince(start))) s: \(sentences.joined(separator: " | "))\(text.note.map { " (\($0))" } ?? "")")
            if let keep = issue.expect["keep_any_standing"] {
                XCTAssertTrue(keep.contains { sentences[0].contains($0) }, "\(issue.id): \(sentences[0])")
            }
        }
    }
}
