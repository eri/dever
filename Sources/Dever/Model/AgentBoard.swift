import Foundation

// The agents' board (docs/agents-integration.md, phase 5): a triage of the sessions Dever hears on
// the issues of the projects it follows. What needs the developer comes first, then the finished
// work not yet opened, then the agents at work, then what was already looked at. A session on no
// followed issue is not Dever's to show. When all is quiet, the issues ready to start.

enum AgentBoard {
    struct Row: Identifiable, Equatable {
        var session: AgentSession
        var issue: LinearIssue
        var project: Project
        var id: String { session.id }

        static func == (a: Row, b: Row) -> Bool { a.session == b.session && a.issue.id == b.issue.id && a.project.id == b.project.id }
    }

    struct Triage: Equatable {
        /// The agent stopped for an answer or a permission.
        var needsYou: [Row] = []
        /// The agent finished and its line was not opened yet.
        var toReview: [Row] = []
        /// At work, or open and not started.
        var working: [Row] = []
        /// Finished and opened, closed, or left on a project marked as done.
        var recent: [Row] = []

        /// Nothing waits and nothing runs.
        var isQuiet: Bool { needsYou.isEmpty && toReview.isEmpty && working.isEmpty }

        /// The board as one list, by what each line asks: the agents that wait, then the finished
        /// work not opened yet, then the agents at work. What was already looked at is not in it.
        var inbox: [Entry] {
            needsYou.map { Entry(row: $0, standing: .needsYou) } + toReview.map { Entry(row: $0, standing: .toReview) }
                + working.map { Entry(row: $0, standing: .working) }
        }

        /// "1 needs you · 1 to review · 2 working", or "All quiet".
        var summary: String {
            let parts = [needsYou.isEmpty ? nil : "\(needsYou.count) \(needsYou.count == 1 ? "needs" : "need") you",
                         toReview.isEmpty ? nil : "\(toReview.count) to review",
                         working.isEmpty ? nil : "\(working.count) working"].compactMap { $0 }
            return parts.isEmpty ? "All quiet" : parts.joined(separator: " · ")
        }
    }

    /// What a line of the board asks of the developer.
    enum Standing: Equatable { case needsYou, toReview, working, recent }

    struct Entry: Identifiable, Equatable {
        var row: Row
        var standing: Standing
        var id: String { row.id }
    }

    /// A session's state in a word with its age, for a line that already shows the agent's mark:
    /// "Waiting 3 min", "Finished 6 min ago", "Working 12 min". A working session that went quiet
    /// is never drawn as current: "Last heard 14 min ago".
    static func words(_ session: AgentSession, at now: Date) -> String {
        switch session.state {
        case .ready: return "Not started"
        case .working:
            return session.stale(at: now) ? "Last heard \(AgentSession.span(now.timeIntervalSince(session.heard))) ago"
                                          : "Working \(AgentSession.span(now.timeIntervalSince(session.since)))"
        case .waiting: return "Waiting \(AgentSession.span(now.timeIntervalSince(session.since)))"
        case .finished: return "Finished \(AgentSession.span(now.timeIntervalSince(session.since))) ago"
        case .ended: return "Closed"
        }
    }

    /// - Parameters:
    ///   - projects: the followed projects, in their order; a done project's sessions are only "recent".
    ///   - seen: the finished sessions the developer opened or marked as reviewed.
    static func triage(sessions: [AgentSession], projects: [Project], seen: Set<String>, issues: (Project) -> [LinearIssue]) -> Triage {
        var out = Triage()
        var left = sessions.sorted { ($0.heard, $1.id) > ($1.heard, $0.id) }
        for project in projects {
            var byBranch: [String: LinearIssue] = [:]
            for issue in issues(project) {
                if let branch = issue.branchName?.lowercased(), !branch.isEmpty, byBranch[branch] == nil { byBranch[branch] = issue }
            }
            guard !byBranch.isEmpty else { continue }
            left.removeAll { session in
                guard let branch = session.branch?.lowercased(), let issue = byBranch[branch] else { return false }
                let row = Row(session: session, issue: issue, project: project)
                if project.isDone { out.recent.append(row); return true }
                switch session.state {
                case .waiting: out.needsYou.append(row)
                case .finished: if seen.contains(session.id) { out.recent.append(row) } else { out.toReview.append(row) }
                case .working, .ready: out.working.append(row)
                case .ended: out.recent.append(row)
                }
                return true
            }
        }
        // Each list by what was heard last; the one waiting the longest leads "needs you".
        out.needsYou.sort { ($0.session.since, $0.id) < ($1.session.since, $1.id) }
        out.recent.sort { ($0.session.heard, $1.id) > ($1.session.heard, $0.id) }
        return out
    }

    /// How many sessions on a followed issue wait for the developer: the rail's dot.
    static func waiting(sessions: [AgentSession], projects: [Project], issues: (Project) -> [LinearIssue]) -> Int {
        triage(sessions: sessions, projects: projects, seen: [], issues: issues).needsYou.count
    }

    /// An issue an agent can be started on, for the quiet board.
    struct Startable: Identifiable, Equatable {
        var project: Project
        var issue: LinearIssue
        var id: String { issue.id }

        static func == (a: Startable, b: Startable) -> Bool { a.issue.id == b.issue.id && a.project.id == b.project.id }
    }

    /// The issues ready to start, by Delivery's own rules: each project's start pick first, then
    /// what comes next for the viewer. Only issues not begun, with a branch name to start on.
    static func startable(_ plans: [(project: Project, plan: DeliveryPlan)], limit: Int = 3) -> [Startable] {
        func fits(_ item: DeliveryPlan.Item) -> Bool {
            item.situation == .todo && !(item.issue.branchName ?? "").isEmpty
        }
        let picks = plans.compactMap { entry in entry.plan.start.flatMap { fits($0) ? Startable(project: entry.project, issue: $0.issue) : nil } }
        let next = plans.flatMap { entry in entry.plan.next.filter(fits).map { Startable(project: entry.project, issue: $0.issue) } }
        return Array((picks + next).prefix(limit))
    }
}

/// A worktree Dever made for an agent, and whether it can go.
struct AgentWorktreeEntry: Identifiable, Equatable {
    var path: URL
    var clone: URL
    var repository: String
    var branch: String?
    /// Uncommitted or untracked work in it.
    var dirty: Bool
    var id: String { path.path }

    enum Standing: Equatable {
        /// A session is open in it.
        case inUse(AgentTool)
        case uncommitted
        case notMerged
        /// Its pull request is merged and nothing is left in it: it can be removed.
        case removable
        /// Its issue belongs to a project marked as done and nothing uncommitted is left in
        /// it: a leftover that can go, merged or not (the branch stays).
        case leftover
    }

    /// - Parameter doneBranches: the branches of the issues of projects marked as done.
    func standing(sessions: [AgentSession], mergedBranches: Set<String>, doneBranches: Set<String> = []) -> Standing {
        if let session = sessions.first(where: { $0.state != .ended && $0.cwd.map { URL(fileURLWithPath: $0).standardizedFileURL.path } == path.standardizedFileURL.path }) {
            return .inUse(session.tool)
        }
        if dirty { return .uncommitted }
        guard let branch else { return .notMerged }
        if mergedBranches.contains(branch.lowercased()) { return .removable }
        return doneBranches.contains(branch.lowercased()) ? .leftover : .notMerged
    }
}

enum AgentWorktrees {
    /// The folders under `<the clone's parent>/.dever/worktrees/<clone>`: the ones Dever made.
    static func folders(clone: URL, files: FileManager = .default) -> [URL] {
        let root = AgentWorktree.folder(clone: clone, branch: "x").deletingLastPathComponent()
        let children = (try? files.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
        return children.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }.sorted { $0.path < $1.path }
    }

    /// Every worktree Dever made beside the clones it knows, read with git.
    static func scan(clones: [String: String]) -> [AgentWorktreeEntry] {
        var out: [AgentWorktreeEntry] = []
        for (repository, path) in clones.sorted(by: { $0.key < $1.key }) {
            let clone = URL(fileURLWithPath: path, isDirectory: true)
            for folder in folders(clone: clone) {
                let branch = AgentLauncher.git(["rev-parse", "--abbrev-ref", "HEAD"], in: folder, timeout: 5)
                let status = AgentLauncher.git(["status", "--porcelain"], in: folder, timeout: 10)
                // A folder git cannot read is left alone: counted as having work in it.
                out.append(AgentWorktreeEntry(path: folder, clone: clone, repository: repository,
                                              branch: branch.status == 0 && branch.output != "HEAD" && !branch.output.isEmpty ? branch.output : nil,
                                              dirty: status.status != 0 || !status.output.isEmpty))
            }
        }
        return out
    }

    /// Among `entries`, the worktrees on one of `branches` (a project's issues) that can go: nothing
    /// uncommitted, no session open in them, and their pull request merged. With `done` (the project
    /// is being marked as done), a clean and free one goes merged or not.
    static func removable(_ entries: [AgentWorktreeEntry], branches: Set<String>, sessions: [AgentSession], done: Bool = false,
                          merged: (String) -> Set<String>) -> [AgentWorktreeEntry] {
        entries.filter { entry in
            guard let branch = entry.branch?.lowercased(), branches.contains(branch) else { return false }
            switch entry.standing(sessions: sessions, mergedBranches: merged(entry.repository), doneBranches: done ? branches : []) {
            case .removable, .leftover: return true
            case .inUse, .uncommitted, .notMerged: return false
            }
        }
    }

    /// Removes a worktree with git, which itself refuses one that holds uncommitted work: nothing is forced.
    static func remove(_ entry: AgentWorktreeEntry) throws {
        let removed = AgentLauncher.git(["worktree", "remove", entry.path.path], in: entry.clone, timeout: 60)
        guard removed.status == 0 else {
            throw AgentLaunchError.git(removed.error.split(whereSeparator: \.isNewline).last.map(String.init) ?? "could not remove the worktree")
        }
    }
}
