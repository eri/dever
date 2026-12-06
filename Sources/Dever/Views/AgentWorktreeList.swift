import SwiftUI

/// The worktrees Dever made beside the clones, with the ones that can go: Settings › Repositories.
/// Shows nothing while there is none. Removing asks git, which refuses a worktree holding
/// uncommitted work; the branch always stays.
struct AgentWorktreeList: View {
    @EnvironmentObject var app: AppState
    @ObservedObject private var store = AgentWorktreeStore.shared
    @ObservedObject private var agents = AgentStore.shared
    @ObservedObject private var issues = IssueStore.shared
    @ObservedObject private var github = GitHubStore.shared
    @State private var removing: String?
    @State private var problem: String?

    private var worktrees: [AgentWorktreeEntry]? { store.entries }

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
        let standing = entry.standing(sessions: Array(agents.sessions.values), mergedBranches: store.merged(entry.repository, app: app),
                                      doneBranches: doneBranches)
        let name = entry.branch ?? entry.path.lastPathComponent
        let place = "\(entry.repository) · \((entry.path.path as NSString).abbreviatingWithTildeInPath)"
        return HStack(spacing: 12) {
            Image(systemName: Glyph.branch.symbol).font(.system(size: 13, weight: .medium))
                .foregroundStyle(Soot.muted).frame(width: 18).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: name)
                    .font(.system(size: 13, weight: .medium, design: .monospaced)).foregroundStyle(Soot.ink).lineLimit(1)
                    .sootTip(whenCut: Text(verbatim: name).font(.system(size: 13, weight: .medium, design: .monospaced)), title: name)
                // Where it stands first, so a long path never hides it; the path is cut in the middle.
                HStack(spacing: 0) {
                    Text(standingLabel(standing)).foregroundStyle(standing == .uncommitted ? Theme.chart3 : Soot.muted)
                        .fixedSize()
                    Text(verbatim: " · \(place)").foregroundStyle(Soot.muted).lineLimit(1).truncationMode(.middle)
                        .sootTip(whenCut: Text(verbatim: " · \(place)").font(.system(size: 12)), title: place)
                }
                .font(.system(size: 12))
            }
            Spacer(minLength: 12)
            if standing == .removable || standing == .leftover {
                Button(removing == entry.id ? "Removing…" : "Remove") { remove(entry) }
                    .buttonStyle(TertiaryButton(tint: .muted, lift: Soot.ground, font: .system(size: 13, weight: .medium)))
                    .disabled(removing != nil)
                    .sootTip("Remove the worktree", detail: standing == .removable
                             ? "Its pull request is merged and nothing is left in it. The branch stays."
                             : "Its project is marked as done and nothing uncommitted is left in it. The branch stays.")
                    .accessibilityLabel("Remove the worktree of \(name)")
            }
        }
        .frame(minHeight: 56)
    }

    /// Where a worktree stands, in a few words under its name.
    private func standingLabel(_ standing: AgentWorktreeEntry.Standing) -> String {
        switch standing {
        case .removable: "Merged"
        case .leftover: "Project done"
        case .inUse(let tool): "\(tool.label) is in it"
        case .uncommitted: "Uncommitted work"
        case .notMerged: "Not merged"
        }
    }

    private func scan() async {
        await store.scan()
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
            problem = await store.remove([entry]).map { "Not removed: \($0)" }
            removing = nil
        }
    }
}
