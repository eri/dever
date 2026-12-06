import SwiftUI

/// The worktrees Dever made beside the clones, with the ones that can go: Settings › Agents.
/// Shows nothing while there is none. Removing asks git, which refuses a worktree holding
/// uncommitted work; the branch always stays.
struct AgentWorktreeList: View {
    @EnvironmentObject var app: AppState
    @ObservedObject private var agents = AgentStore.shared
    @ObservedObject private var issues = IssueStore.shared
    @ObservedObject private var github = GitHubStore.shared
    @State private var worktrees: [AgentWorktreeEntry]?
    @State private var removing: String?
    @State private var problem: String?

    /// Branches whose pull request is merged, per repository, as GitHub was last read.
    private func merged(_ repository: String) -> Set<String> {
        let known = github.repository(repository) ?? app.projects.flatMap { app.repositories(for: $0) }
            .first { $0.lowercased() == repository.lowercased() }.flatMap { github.repository($0) }
        return Set((known?.merged ?? []).map { $0.head.ref.lowercased() })
    }

    /// The branches of the issues of done projects, as far as their issues are held.
    private var doneBranches: Set<String> {
        Set(app.doneProjects.flatMap { p in p.linear.map { issues.issues(project: $0.id) } ?? [] }
            .compactMap { $0.branchName?.lowercased() }.filter { !$0.isEmpty })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let worktrees, !worktrees.isEmpty {
                Text("Worktrees").font(.system(size: 13, weight: .semibold)).foregroundStyle(Soot.ink)
                    .padding(.top, 28).padding(.bottom, 10)
                    .accessibilityAddTraits(.isHeader)
                SettingRows {
                    ForEach(Array(worktrees.enumerated()), id: \.element.id) { index, entry in
                        row(entry)
                        if index < worktrees.count - 1 { Rectangle().fill(Soot.line).frame(height: 1) }
                    }
                }
                Text(problem ?? "Made by Dever beside your clones. One can go once its pull request is merged, or its project is done, and nothing uncommitted is left in it.")
                    .font(.system(size: 12)).foregroundStyle(problem == nil ? Soot.muted : Theme.negative)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 10)
            }
        }
        .task { await scan() }
    }

    private func row(_ entry: AgentWorktreeEntry) -> some View {
        let standing = entry.standing(sessions: Array(agents.sessions.values), mergedBranches: merged(entry.repository),
                                      doneBranches: doneBranches)
        let name = entry.branch ?? entry.path.lastPathComponent
        return HStack(spacing: 12) {
            Image(systemName: "arrow.triangle.branch").font(.system(size: 13, weight: .medium))
                .foregroundStyle(Soot.muted).frame(width: 18).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: name)
                    .font(.system(size: 13, weight: .medium, design: .monospaced)).foregroundStyle(Soot.ink).lineLimit(1)
                Text(verbatim: "\(entry.repository) · \((entry.path.path as NSString).abbreviatingWithTildeInPath)")
                    .font(.system(size: 12)).foregroundStyle(Soot.muted).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 12)
            switch standing {
            case .removable, .leftover:
                Text(standing == .removable ? "Merged" : "Project done").font(.system(size: 13)).foregroundStyle(Soot.muted)
                Button(removing == entry.id ? "Removing…" : "Remove") { remove(entry) }
                    .buttonStyle(TertiaryButton(tint: .muted, lift: Soot.ground, font: .system(size: 13, weight: .medium)))
                    .disabled(removing != nil)
                    .help(standing == .removable ? "Its pull request is merged and nothing is left in it. The branch stays."
                                                 : "Its project is marked as done and nothing uncommitted is left in it. The branch stays.")
                    .accessibilityLabel("Remove the worktree of \(name)")
            case .inUse(let tool):
                Text("\(tool.label) is in it").font(.system(size: 13)).foregroundStyle(Soot.muted)
            case .uncommitted:
                Text("Uncommitted work").font(.system(size: 13)).foregroundStyle(Theme.chart3)
            case .notMerged:
                Text("Not merged").font(.system(size: 13)).foregroundStyle(Soot.muted)
            }
        }
        .frame(minHeight: 56)
    }

    private func scan() async {
        let clones = AgentPreferences.clones
        worktrees = await Task.detached(priority: .utility) { AgentWorktrees.scan(clones: clones) }.value
        // Done projects are no longer read behind the scenes: with worktrees to judge, their
        // issues are read once here (an hour at most apart), to know which branches were theirs.
        guard worktrees?.isEmpty == false, Snapshotter.directory == nil else { return }
        for project in app.doneProjects {
            if let linear = project.linear?.id { _ = try? await issues.load(project: linear, maxAge: 3600, app: app) }
        }
    }

    private func remove(_ entry: AgentWorktreeEntry) {
        removing = entry.id
        problem = nil
        Task {
            do {
                try await Task.detached { try AgentWorktrees.remove(entry) }.value
            } catch {
                problem = "Not removed: \(error.localizedDescription)"
            }
            removing = nil
            await scan()
        }
    }
}
