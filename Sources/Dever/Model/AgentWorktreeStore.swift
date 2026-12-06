import Foundation

/// The worktrees Dever made beside the clones, for the whole app: one reading shared by Settings ›
/// Agents, a project's Delivery panel and the "Mark as done" confirmation. Local only: read with
/// git (two short commands per worktree), never polled; a reading younger than the caller's budget
/// is reused. What the developer answered "Not now" to is remembered until the app quits.
@MainActor
final class AgentWorktreeStore: ObservableObject {
    static let shared = AgentWorktreeStore()

    /// Nil until the first reading.
    @Published private(set) var entries: [AgentWorktreeEntry]?
    /// The worktrees whose removal was declined on a project's page.
    @Published private(set) var declined: Set<String> = []
    private var readAt: Date?
    private var reading: Task<[AgentWorktreeEntry], Never>?

    /// Captures: DEVER_SNAPSHOT_WORKTREES=1 puts one made-up worktree, merged and clean, on the demo project.
    private let demo = ProcessInfo.processInfo.environment["DEVER_SNAPSHOT_WORKTREES"] == "1"

    init() {
        if demo {
            entries = [.init(path: URL(fileURLWithPath: "/Users/sam/code/.dever/worktrees/app/sam-app-311"),
                             clone: URL(fileURLWithPath: "/Users/sam/code/app"), repository: "demo/app", branch: "sam/app-311", dirty: false)]
        }
    }

    /// Reads the worktrees again, unless the last reading is younger than `maxAge`.
    func scan(maxAge: TimeInterval = 0) async {
        guard !demo else { return }
        if let readAt, entries != nil, Date().timeIntervalSince(readAt) < maxAge { return }
        if let reading { _ = await reading.value; return }
        let clones = AgentPreferences.clones
        let task = Task.detached(priority: .utility) { AgentWorktrees.scan(clones: clones) }
        reading = task
        let found = await task.value
        reading = nil
        if entries != found { entries = found }
        readAt = Date()
    }

    /// Removes worktrees with git, which refuses one holding uncommitted work; the list is read again.
    /// - Returns: why the first one that stayed was refused.
    @discardableResult
    func remove(_ list: [AgentWorktreeEntry]) async -> String? {
        if demo {
            entries?.removeAll { entry in list.contains { $0.id == entry.id } }
            return nil
        }
        var problem: String?
        for entry in list {
            do {
                try await Task.detached { try AgentWorktrees.remove(entry) }.value
            } catch {
                problem = problem ?? error.localizedDescription
            }
        }
        await scan()
        return problem
    }

    func decline(_ list: [AgentWorktreeEntry]) { declined.formUnion(list.map(\.id)) }

    /// Branches whose pull request is merged in a repository, as GitHub was last read.
    func merged(_ repository: String, app: AppState) -> Set<String> {
        let known = GitHubStore.shared.repository(repository) ?? app.projects.flatMap { app.repositories(for: $0) }
            .first { $0.lowercased() == repository.lowercased() }.flatMap { GitHubStore.shared.repository($0) }
        return Set((known?.merged ?? []).map { $0.head.ref.lowercased() })
    }

    /// The worktrees of a project's issues that can go now: clean, no session in them, and their
    /// pull request merged; with `done`, merged or not (the project is being marked as done).
    func removable(for project: Project, done: Bool = false, app: AppState) -> [AgentWorktreeEntry] {
        guard let entries else { return [] }
        if demo { return project.id == app.activeProjects.first?.id || done ? entries : [] }
        let branches = Set((project.linear.map { IssueStore.shared.issues(project: $0.id) } ?? [])
            .compactMap { $0.branchName?.lowercased() }.filter { !$0.isEmpty })
        return AgentWorktrees.removable(entries, branches: branches, sessions: Array(AgentStore.shared.sessions.values),
                                        done: done) { merged($0, app: app) }
    }
}
