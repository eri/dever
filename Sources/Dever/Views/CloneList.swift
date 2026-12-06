import SwiftUI

/// Where each repository a project follows is cloned on this Mac: Settings › Repositories.
/// An agent starts in a worktree beside the clone. Nothing remote: the folders are read when the
/// page opens and at each launch.
struct CloneList: View {
    @EnvironmentObject var app: AppState
    @State private var clones = AgentPreferences.clones
    /// What the last pick or search did, or why it was refused.
    @State private var note: (text: String, failed: Bool)?
    @State private var searching = false

    /// Every repository a project follows, once.
    private var repositories: [String] {
        var seen = Set<String>()
        return app.projects.flatMap { app.repositories(for: $0) }.filter { seen.insert($0.lowercased()).inserted }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text("Clones").font(.system(size: 13, weight: .semibold)).foregroundStyle(Soot.ink)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 16)
                if !repositories.isEmpty {
                    Button(searching ? "Looking…" : "Find them in a folder…", action: search)
                        .buttonStyle(TertiaryButton(tint: .lime, lift: Soot.surface, font: .system(size: 13, weight: .medium)))
                        .disabled(searching)
                        .sootTip("Find them in a folder", detail: "Pick a folder: Dever finds the clones under it by their GitHub remote.")
                }
            }
            .padding(.top, 32)
            Text("Where each repository is on this Mac. An agent starts in a worktree beside it, or where its branch is already checked out.")
                .font(.system(size: 13)).foregroundStyle(Soot.muted)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 4).padding(.bottom, 10)
            if repositories.isEmpty {
                Text("No project follows a repository yet.").font(.system(size: 13)).foregroundStyle(Soot.muted)
            } else {
                SettingRows {
                    ForEach(Array(repositories.enumerated()), id: \.element) { index, name in
                        row(name)
                        if index < repositories.count - 1 { Rectangle().fill(Soot.line).frame(height: 1) }
                    }
                }
            }
            if let note {
                Text(note.text).font(.system(size: 12)).foregroundStyle(note.failed ? Theme.negative : Soot.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 10)
                    .transition(.opacity)
            }
        }
        .motion(Motion.ui, fade: true, value: note?.text)
        .onAppear { clones = AgentPreferences.clones }
    }

    private func row(_ name: String) -> some View {
        let clone = AgentPreferences.clone(of: name, in: clones)
        let path = clone.map { ($0.path as NSString).abbreviatingWithTildeInPath }
        let detail = path ?? "Asked at the first start on it"
        return HStack(spacing: 12) {
            BrandLogo(service: .github, size: 20).foregroundStyle(Soot.ink).opacity(clone == nil ? 0.55 : 1)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: name).font(.system(size: 14, weight: .medium)).foregroundStyle(Soot.ink).lineLimit(1)
                Text(verbatim: detail)
                    .font(.system(size: 12)).foregroundStyle(Soot.muted).lineLimit(1).truncationMode(.middle)
                    .sootTip(whenCut: Text(verbatim: detail).font(.system(size: 12)), title: detail)
            }
            Spacer(minLength: 16)
            Button(clone == nil ? "Choose…" : "Change…") { choose(name) }
                .buttonStyle(SecondaryButton())
                .accessibilityLabel("\(clone == nil ? "Choose" : "Change") the folder of \(name)")
        }
        .frame(minHeight: 56)
    }

    private func choose(_ repository: String) {
        guard let folder = AgentFolderPanel.choose(clone: repository) else { return }
        do {
            try AgentLauncher.register(folder, as: repository)
            note = nil
        } catch {
            note = (error.localizedDescription, true)
        }
        clones = AgentPreferences.clones
    }

    /// Fills in the repositories whose clone is under the folder picked; those already set are kept.
    private func search() {
        guard let folder = AgentFolderPanel.chooseSearchFolder() else { return }
        searching = true
        let wanted = repositories
        Task {
            let found = await Task.detached { CloneFinder.clones(under: folder) }.value
            var added = 0
            for name in wanted where AgentPreferences.clone(of: name) == nil {
                if let clone = found[name.lowercased()] { AgentPreferences.setClone(clone, for: name); added += 1 }
            }
            clones = AgentPreferences.clones
            searching = false
            note = (added == 0 ? "No new clone found under \((folder.path as NSString).abbreviatingWithTildeInPath)"
                               : "\(added) clone\(added == 1 ? "" : "s") found", false)
        }
    }
}
