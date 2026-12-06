import SwiftUI

/// Under a project's Delivery panel, when a pull request has merged and the worktree Dever made
/// for its branch is still there, clean and free: one quiet line that proposes to remove it.
/// "Not now" keeps it until the app quits; Settings › Repositories lists every worktree at any time.
struct AgentWorktreeProposal: View {
    @EnvironmentObject var app: AppState
    @ObservedObject private var store = AgentWorktreeStore.shared
    @ObservedObject private var agents = AgentStore.shared
    @ObservedObject private var issues = IssueStore.shared
    @ObservedObject private var github = GitHubStore.shared
    let project: Project
    @State private var removing = false
    @State private var problem: String?

    private var list: [AgentWorktreeEntry] {
        store.removable(for: project, app: app).filter { !store.declined.contains($0.id) }
    }

    var body: some View {
        let list = list
        VStack(alignment: .leading, spacing: 6) {
            if !list.isEmpty {
                HStack(spacing: 10) {
                    Image(systemName: "arrow.triangle.branch").font(.system(size: 12, weight: .medium)).foregroundStyle(Soot.muted)
                        .frame(width: 18).accessibilityHidden(true)
                    Group {
                        if list.count == 1, let entry = list.first {
                            Text(verbatim: entry.branch ?? entry.path.lastPathComponent).font(.system(size: 13, weight: .medium, design: .monospaced))
                                .foregroundStyle(Soot.ink)
                            + Text(" is merged: its worktree can go").font(.system(size: 13)).foregroundStyle(Soot.muted)
                        } else {
                            Text("\(list.count) merged branches still have a worktree").font(.system(size: 13)).foregroundStyle(Soot.muted)
                        }
                    }
                    .lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 12)
                    Button("Not now") { Motion.run(Motion.ui, fade: true) { store.decline(list) } }
                        .buttonStyle(TertiaryButton(tint: .muted, lift: Soot.ground, font: .system(size: 13, weight: .medium)))
                        .disabled(removing)
                    Button(removing ? "Removing…" : list.count == 1 ? "Remove worktree" : "Remove \(list.count)") { remove(list) }
                        .buttonStyle(TertiaryButton(tint: .lime, lift: Soot.ground, font: .system(size: 13, weight: .medium)))
                        .disabled(removing)
                        .help("Nothing uncommitted is left in \(list.count == 1 ? "it" : "them"). The \(list.count == 1 ? "branch stays" : "branches stay").")
                }
                .frame(minHeight: 32)
                .transition(.opacity)
            }
            if let problem {
                Text("Not removed: \(problem)").font(.system(size: 12)).foregroundStyle(Theme.negative)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .motion(Motion.ui, fade: true, value: list.map(\.id))
        .task { await store.scan(maxAge: 60) }
    }

    private func remove(_ list: [AgentWorktreeEntry]) {
        removing = true
        problem = nil
        Task {
            problem = await store.remove(list)
            removing = false
        }
    }
}
