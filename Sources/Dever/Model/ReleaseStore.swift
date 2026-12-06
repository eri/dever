import AppKit
import Foundation

/// Where the team's code stands between staging and production, for the Overview's release
/// line: the last pull request merged into staging (staging deploys on merge) with the checks
/// of its head, the last one merged into production, and the release pull request waiting to
/// go there. Read for one repository: the workspace's, or the one most projects follow.
///
/// Data contract (docs/data-freshness.md):
/// - Reads: one GraphQL query per refresh (about 2 kB): the two branches' last merges, the
///   open release pull request, the checks of the staging head and of that pull request.
/// - Writes: nothing. Invalidates: nothing.
/// - Budget: 2 minutes; refreshed by the Overview's own cycle, never more often.
/// - Loading: a skeleton line until the first answer; a refresh keeps the line as it is.
/// - Failure: the last line stays, with how old it is.
/// - Exits: each part opens its pull request on GitHub; coming back reads the line again.
///
/// The Releases screen reads the same store (`feed`, `refreshFeed`): what is on staging, the QA
/// tag, the last production releases.
/// - Reads: the line above (for the branches), then the heads (one GraphQL query under two
///   kilobytes: both branches' head commits, the last commits only production has, the QA tags (or the last staging build),
///   the open release pull request). Only when a head moved, or every ten minutes: one query of
///   about 50 kB (the 100 pull requests merged into staging that changed last, 30 merged into
///   production, 50 published versions), laid over what is held by number. The first read walks
///   back up to four more pages, to know what the listed releases carried. Tickets and projects
///   are `IssueStore`'s issues: nothing is asked of Linear here.
/// - Writes: `classify` puts a label on a pull request merged after the QA tag. Shown at once,
///   replaced by GitHub's answer, put back on refusal. Invalidates: nothing another screen shows.
/// - Budget: 2 minutes while the screen is in front; never behind another screen.
/// - Loading: skeletons until the first answer; later reads change rows in place.
/// - Failure: what is held stays, with the time of the last read that went through.
/// - Exits: the release pull request, a back-merge, a pull request opened on GitHub mark the
///   feed dirty: it is read in full when Dever is in front again.
/// - Cost: one request under two kilobytes per poll, 30 an hour; a full read when something moved.
@MainActor
final class ReleaseStore: ObservableObject {
    static let shared = ReleaseStore()

    struct Merge: Equatable {
        var number: Int
        var title: String
        var author: String
        var date: Date
        var url: URL
    }

    struct Release: Equatable {
        var number: Int
        var title: String = ""
        var author: String
        var opened: Date
        var url: URL
        var checks: ProjectSnapshot.PipelineState
        var checkList: [Check] = []
    }

    /// One check of a commit: a workflow job or a commit status, its state, where to read it.
    struct Check: Equatable, Identifiable {
        var name: String
        var state: ProjectSnapshot.PipelineState
        var url: URL?
        var id: String { name }
    }

    struct State: Equatable {
        var repository: String
        var stagingBranch: String?
        var productionBranch: String
        var staging: Merge?
        var stagingChecks: ProjectSnapshot.PipelineState = .unknown
        var stagingCheckList: [Check] = []
        var production: Merge?
        var next: Release?
        /// When staging last went to production: the merge of the last release pull request
        /// (staging into production). Nil when there is no staging branch: merges go straight out.
        var lastRelease: Date?

        /// Where a pull request merged at `date` is now: on staging until a release took it.
        func environment(mergedAt date: Date) -> Environment {
            guard stagingBranch != nil else { return .production }
            guard let lastRelease else { return .staging }
            return date <= lastRelease ? .production : .staging
        }
    }

    enum Environment { case staging, production }

    @Published private(set) var state: State?
    /// When the last answer arrived; with `failed`, how old the line is.
    @Published private(set) var loadedAt: Date?
    @Published private(set) var failed = false
    /// A part was opened on GitHub: read again when Dever comes back to the front.
    private var dirty = false
    private var loading = false
    static let budget: TimeInterval = 120

    /// What the Releases screen shows of the repository; nil until its first read.
    @Published private(set) var feed: ReleaseBoard.Feed?
    /// The last read of the feed that went through (the heads at least).
    @Published private(set) var feedLoadedAt: Date?
    @Published private(set) var feedFailed = false
    /// Why there is nothing to read, when that is the case.
    @Published private(set) var feedMissing: Missing?
    /// The pull requests whose label is being written.
    @Published private(set) var classifying: Set<Int> = []
    private var feedLoading = false
    /// The last read of the lists themselves, not only of the heads.
    private var feedReadAt: Date?
    /// The lists are read again this often even when no head moved (a label changed on GitHub).
    static let listBudget: TimeInterval = 600

    enum Missing: Equatable { case github, repository, staging }

    private init() {
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in
                let store = ReleaseStore.shared
                guard store.dirty, let app = store.app else { return }
                store.dirty = false
                await store.refresh(app, force: true)
                if store.feed != nil { await store.refreshFeed(app, force: true) }
            }
        }
    }

    private weak var app: AppState?

    /// The repository the line speaks for: the workspace's, else the one most projects follow.
    static func repository(_ app: AppState) -> String? {
        if let shared = app.workspaceRepository, app.repositoryMode.usesWorkspaceRepository { return shared }
        let counts = Dictionary(app.projects.flatMap { app.repositories(for: $0) }.map { ($0, 1) }, uniquingKeysWith: +)
        return counts.max { $0.value == $1.value ? $0.key > $1.key : $0.value < $1.value }?.key
    }

    func opened() { dirty = true }

    func refresh(_ app: AppState, force: Bool = false) async {
        self.app = app
        if let demo = OverviewDemo.release { state = demo; loadedAt = Date(); return }
        guard let repository = Self.repository(app), app.github != nil else { state = nil; return }
        if !force, state?.repository == repository, let loadedAt, !failed,
           Date().timeIntervalSince(loadedAt) < Self.budget { return }
        guard !loading else { return }
        loading = true
        defer { loading = false }
        do {
            let next = try await Self.load(repository, client: try app.githubClient())
            state = next
            loadedAt = Date()
            failed = false
        } catch {
            if state?.repository != repository { state = nil }
            failed = true
        }
    }

    // MARK: Feed

    /// Reads what the Releases screen shows, within its budget: the heads, then the lists only
    /// when a head moved, the lists are old, or `force` (something was opened on GitHub).
    func refreshFeed(_ app: AppState, force: Bool = false) async {
        self.app = app
        if ReleaseDemo.isOn {
            guard let demo = ReleaseDemo.feed else { return }
            if feed == nil { feed = demo }
            if feedLoadedAt == nil { feedLoadedAt = Date().addingTimeInterval(-60) }
            return
        }
        guard app.github != nil else { feed = nil; feedMissing = .github; return }
        guard let repository = Self.repository(app) else { feed = nil; feedMissing = .repository; return }
        if !force, feed?.repository == repository, !feedFailed, let feedLoadedAt,
           Date().timeIntervalSince(feedLoadedAt) < Self.budget { return }
        guard !feedLoading else { return }
        feedLoading = true
        defer { feedLoading = false }
        // The branches come from the release line, read within its own budget.
        await refresh(app)
        guard let line = state, line.repository == repository else { feedFailed = true; return }
        guard let staging = line.stagingBranch else { feed = nil; feedMissing = .staging; return }
        feedMissing = nil
        do {
            let client = try app.githubClient()
            let heads = try await client.releaseHeads(repository, staging: staging, production: line.productionBranch,
                                                      tagPrefix: ReleaseBoard.qaTagPrefix)
            var next = feed?.repository == repository ? feed : nil
            let listsAreFresh = feedReadAt.map { Date().timeIntervalSince($0) < Self.listBudget } ?? false
            if force || next == nil || next?.heads != heads || !listsAreFresh {
                let first = next == nil
                var held = next ?? ReleaseBoard.Feed(repository: repository, stagingBranch: staging, productionBranch: line.productionBranch)
                var page = try await client.releasePage(repository, staging: staging, production: line.productionBranch)
                held.merge(staged: page.staged, shipped: page.shipped, versions: page.versions)
                // Once: as far back as the listed releases need to know what they carried.
                var pages = 0
                while first, pages < 4, let cursor = page.next, let bound = held.historyBound,
                      (page.staged.map(\.mergedAt).min() ?? .distantPast) > bound {
                    page = try await client.releaseHistory(repository, staging: staging, after: cursor)
                    held.merge(staged: page.staged)
                    pages += 1
                }
                next = held
                feedReadAt = Date()
            }
            next?.heads = heads
            // A label being written is not overwritten by a read that left before it.
            if let old = feed, !classifying.isEmpty, var merged = next {
                for number in classifying {
                    if let i = merged.staged.firstIndex(where: { $0.number == number }),
                       let was = old.staged.first(where: { $0.number == number }) { merged.staged[i].labels = was.labels }
                }
                next = merged
            }
            feed = next
            feedLoadedAt = Date()
            feedFailed = false
        } catch {
            feedFailed = true
        }
    }

    /// Classifies a pull request merged after the QA tag. The label shows at once, GitHub's
    /// answer replaces it, a refusal puts the old labels back and is thrown to be said.
    func classify(_ number: Int, as kind: ReleaseBoard.Kind, app: AppState) async throws {
        guard let held = feed, let index = held.staged.firstIndex(where: { $0.number == number }) else { return }
        let previous = held.staged[index].labels
        guard ReleaseBoard.Kind.of(previous) != kind else { return }
        setLabels(kind.applied(to: previous), on: number)
        // Canary and capture runs change the screen only.
        guard !ReleaseDemo.isOn else { return }
        classifying.insert(number)
        defer { classifying.remove(number) }
        do {
            let answer = try await app.githubClient().setReleaseKind(held.repository, number: number, kind: kind)
            setLabels(answer, on: number)
        } catch {
            setLabels(previous, on: number)
            throw error
        }
    }

    private func setLabels(_ labels: [String], on number: Int) {
        guard var held = feed, let index = held.staged.firstIndex(where: { $0.number == number }) else { return }
        held.staged[index].labels = labels
        feed = held
    }

    // MARK: Loading

    private struct Answer: Decodable {
        struct Repo: Decodable {
            struct BranchRef: Decodable { var name: String }
            struct Rollup: Decodable {
                var state: String
                struct Context: Decodable {
                    var __typename: String
                    var name: String?
                    var conclusion: String?
                    var status: String?
                    var detailsUrl: String?
                    var context: String?
                    var state: String?
                    var targetUrl: String?
                }
                struct Contexts: Decodable { var nodes: [Context] }
                var contexts: Contexts?
            }
            struct Target: Decodable { var statusCheckRollup: Rollup? }
            struct Head: Decodable { var target: Target? }
            struct Author: Decodable { var login: String }
            struct PR: Decodable {
                var number: Int
                var title: String
                var url: String
                var mergedAt: String?
                var createdAt: String
                var headRefName: String?
                var author: Author?
                struct Commits: Decodable {
                    struct Node: Decodable { struct C: Decodable { var statusCheckRollup: Rollup? }; var commit: C }
                    var nodes: [Node]
                }
                var commits: Commits?
            }
            struct PRs: Decodable { var nodes: [PR] }
            var defaultBranchRef: BranchRef?
            var main: Head?
            var master: Head?
            var stagingRef: Head?
            var mergedMain: PRs
            var mergedMaster: PRs
            var openMain: PRs
            var openMaster: PRs
            var mergedDefault: PRs?
        }
        var repository: Repo?
    }

    private static func load(_ repository: String, client: GitHubClient) async throws -> State {
        let parts = repository.split(separator: "/").map(String.init)
        guard parts.count == 2 else { throw AppError.message("Not a repository: \(repository)") }
        // Production is `main` (or `master`); staging is the default branch when it is not one
        // of them, else a branch named `staging`.
        let prFields = "number title url mergedAt createdAt headRefName author { login }"
        let query = """
        query($owner: String!, $name: String!) { repository(owner: $owner, name: $name) {
          defaultBranchRef { name }
          main: ref(qualifiedName: "refs/heads/main") { target { ... on Commit { statusCheckRollup { state } } } }
          master: ref(qualifiedName: "refs/heads/master") { target { ... on Commit { statusCheckRollup { state } } } }
          stagingRef: ref(qualifiedName: "refs/heads/staging") { target { ... on Commit { statusCheckRollup { state } } } }
          mergedMain: pullRequests(baseRefName: "main", states: MERGED, first: 6, orderBy: { field: UPDATED_AT, direction: DESC }) { nodes { \(prFields) } }
          mergedMaster: pullRequests(baseRefName: "master", states: MERGED, first: 6, orderBy: { field: UPDATED_AT, direction: DESC }) { nodes { \(prFields) } }
          openMain: pullRequests(baseRefName: "main", states: OPEN, first: 1, orderBy: { field: CREATED_AT, direction: DESC }) { nodes { \(prFields) commits(last: 1) { nodes { commit { statusCheckRollup { state contexts(first: 40) { nodes { __typename ... on CheckRun { name conclusion status detailsUrl } ... on StatusContext { context state targetUrl } } } } } } } } }
          openMaster: pullRequests(baseRefName: "master", states: OPEN, first: 1, orderBy: { field: CREATED_AT, direction: DESC }) { nodes { \(prFields) commits(last: 1) { nodes { commit { statusCheckRollup { state contexts(first: 40) { nodes { __typename ... on CheckRun { name conclusion status detailsUrl } ... on StatusContext { context state targetUrl } } } } } } } } }
        } }
        """
        let answer = try await client.graphql(query, variables: ["owner": parts[0], "name": parts[1]], as: Answer.self)
        guard let repo = answer.repository else { throw AppError.message("No access to \(repository)") }
        let production = repo.main != nil || repo.master == nil ? "main" : "master"
        let defaultBranch = repo.defaultBranchRef?.name
        let staging: String? = defaultBranch.flatMap { ["main", "master"].contains($0) ? nil : $0 } ?? (repo.stagingRef != nil ? "staging" : nil)

        var state = State(repository: repository, stagingBranch: staging, productionBranch: production)
        let merged = production == "main" ? repo.mergedMain : repo.mergedMaster
        state.production = latest(merged.nodes)
        if let staging {
            state.lastRelease = merged.nodes.filter { $0.headRefName == staging }.compactMap { $0.mergedAt.flatMap(iso) }.max()
        }
        if let open = (production == "main" ? repo.openMain : repo.openMaster).nodes.first, let url = URL(string: open.url) {
            let r = open.commits?.nodes.last?.commit.statusCheckRollup
            state.next = Release(number: open.number, title: open.title, author: open.author?.login ?? "someone",
                                 opened: iso(open.createdAt) ?? Date(), url: url,
                                 checks: rollup(r), checkList: checks(r))
        }
        if let staging {
            // The staging branch's own merges: one more small query, only when it exists.
            let q = """
            query($owner: String!, $name: String!, $base: String!) { repository(owner: $owner, name: $name) {
              pullRequests(baseRefName: $base, states: MERGED, first: 6, orderBy: { field: UPDATED_AT, direction: DESC }) { nodes { \(prFields) } }
              ref(qualifiedName: $base) { target { ... on Commit { statusCheckRollup { state contexts(first: 40) { nodes { __typename ... on CheckRun { name conclusion status detailsUrl } ... on StatusContext { context state targetUrl } } } } } } }
            } }
            """
            struct StagingAnswer: Decodable {
                struct R: Decodable { var pullRequests: Answer.Repo.PRs; var ref: Answer.Repo.Head? }
                var repository: R?
            }
            let s = try await client.graphql(q, variables: ["owner": parts[0], "name": parts[1], "base": staging], as: StagingAnswer.self)
            state.staging = latest(s.repository?.pullRequests.nodes ?? [])
            state.stagingChecks = rollup(s.repository?.ref?.target?.statusCheckRollup)
            state.stagingCheckList = checks(s.repository?.ref?.target?.statusCheckRollup)
        }
        return state
    }

    private static func latest(_ nodes: [Answer.Repo.PR]) -> Merge? {
        nodes.compactMap { pr -> Merge? in
            guard let at = pr.mergedAt.flatMap(iso), let url = URL(string: pr.url) else { return nil }
            return Merge(number: pr.number, title: pr.title, author: pr.author?.login ?? "someone", date: at, url: url)
        }
        .max { $0.date < $1.date }
    }

    private static func rollup(_ r: Answer.Repo.Rollup?) -> ProjectSnapshot.PipelineState {
        switch r?.state {
        case "SUCCESS": .passing
        case "FAILURE", "ERROR": .failing
        case "PENDING", "EXPECTED": .running
        default: .unknown
        }
    }

    /// Every check of a commit, failing first, then running, then passing.
    private static func checks(_ r: Answer.Repo.Rollup?) -> [Check] {
        let all: [Check] = (r?.contexts?.nodes ?? []).compactMap { c in
            if c.__typename == "CheckRun", let name = c.name {
                let state: ProjectSnapshot.PipelineState = switch c.conclusion {
                case "FAILURE", "TIMED_OUT", "CANCELLED", "ACTION_REQUIRED", "STARTUP_FAILURE": .failing
                case "SUCCESS", "NEUTRAL", "SKIPPED": .passing
                default: c.status == "COMPLETED" ? .unknown : .running
                }
                return Check(name: name, state: state, url: c.detailsUrl.flatMap(URL.init(string:)))
            }
            if let name = c.context {
                let state: ProjectSnapshot.PipelineState = switch c.state {
                case "FAILURE", "ERROR": .failing
                case "SUCCESS": .passing
                default: .running
                }
                return Check(name: name, state: state, url: c.targetUrl.flatMap(URL.init(string:)))
            }
            return nil
        }
        let rank: (ProjectSnapshot.PipelineState) -> Int = { [.failing: 0, .running: 1, .passing: 2][$0] ?? 3 }
        return all.sorted { rank($0.state) == rank($1.state) ? $0.name < $1.name : rank($0.state) < rank($1.state) }
    }

    private static func iso(_ s: String) -> Date? { ISO8601DateFormatter().date(from: s) }
}
