import SwiftUI

/// The agents' board, as a triage: the agent that waits for an answer, then the finished work not
/// opened yet, then the agents at work on one line each, then what was already looked at, folded.
/// Only sessions on an issue of a followed project. When all is quiet, the issues ready to start.
/// The board answers nothing in the agent's place: it opens the session in its tool.
struct AgentBoardView: View {
    @EnvironmentObject var app: AppState
    @Environment(\.openSettings) private var openSettings
    @ObservedObject private var agents = AgentStore.shared
    @ObservedObject private var issues = IssueStore.shared
    @ObservedObject private var proposals = ProposalStore.shared
    @ObservedObject private var usage = AgentUsageStore.shared
    @State private var showsRecent = false
    /// The issue whose "Start with" menu is open, to raise its row above the next ones.
    @State private var menu: String?
    @State private var note: (text: String, failed: Bool)?

    private func held(_ project: Project) -> [LinearIssue] {
        // Canary's project lists its made-up issues.
        if Canary.isOn, project.id == Canary.projectID { return DeliveryPlan.canaryIssues }
        return project.linear.map { issues.issues(project: $0.id) } ?? []
    }

    private var triage: AgentBoard.Triage {
        AgentBoard.triage(sessions: Array(agents.sessions.values), projects: app.activeProjects + app.doneProjects,
                          seen: proposals.reviewed.union(proposals.opened), issues: held)
    }

    /// The issues ready to start, by Delivery's rules, from the issues already held.
    private var startable: [AgentBoard.Startable] {
        let viewer = DeliveryPlan.Viewer(linearID: issues.viewerID, linearName: app.linear?.account.userName, githubLogin: app.github?.login)
        return AgentBoard.startable(app.activeProjects.map { project in
            // Canary's project has its made-up plan.
            if Canary.isOn, project.id == Canary.projectID, let plan = DeliveryPlan.snapshotDemo() { return (project, plan) }
            return (project, DeliveryPlan(issues: held(project), open: [:], merged: [:],
                                   blockers: project.linear.flatMap { issues.blockers[$0.id] } ?? [:], viewer: viewer))
        })
    }

    /// A capture and Canary ask no tool: DEVER_SNAPSHOT_AGENT_SESSION shows the agents as followed.
    private var followed: Bool {
        AgentTool.allCases.contains(where: AgentPreferences.followed) || ProcessInfo.processInfo.environment["DEVER_SNAPSHOT_AGENT_SESSION"] != nil
    }

    var body: some View {
        ScrollView {
            TimelineView(.periodic(from: .now, by: 30)) { context in
                let now = context.date
                let triage = triage
                VStack(alignment: .leading, spacing: 0) {
                    head(triage, now: now)
                    if !followed && triage.isQuiet && triage.recent.isEmpty {
                        unfollowed
                    } else {
                        if !triage.needsYou.isEmpty {
                            section("Needs you", symbol: "questionmark.bubble") {
                                rows(triage.needsYou) { needsRow($0, now: now) }
                            }
                        }
                        if !triage.toReview.isEmpty {
                            section("To review", symbol: "checklist") {
                                rows(triage.toReview) { reviewRow($0, now: now) }
                            }
                        }
                        if !triage.working.isEmpty {
                            section("Working", symbol: "circle.dotted") {
                                rows(triage.working) { compactRow($0, now: now) }
                            }
                        }
                        if triage.isQuiet { quiet }
                        if !triage.recent.isEmpty { recent(triage.recent, now: now) }
                    }
                    if let note {
                        Text(note.text).font(.system(size: 12)).foregroundStyle(note.failed ? Theme.negative : Soot.muted)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, 12)
                            .transition(.opacity)
                    }
                }
                .motion(Motion.ui, fade: true, value: triage)
                .motion(Motion.ui, fade: true, value: note?.text)
            }
            .frame(maxWidth: 860, alignment: .leading)
            .padding(.horizontal, 40)
            .padding(.vertical, 28)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Soot.ground)
        .navigationTitle("Agents")
        .windowTitleHidden()
        .task { await load() }
    }

    // MARK: Head

    private func head(_ triage: AgentBoard.Triage, now: Date) -> some View {
        HStack(alignment: .lastTextBaseline, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Agents").font(.system(size: 28, weight: .semibold)).tracking(-0.8).foregroundStyle(Soot.ink)
                    .accessibilityAddTraits(.isHeader)
                Text(triage.summary).font(.system(size: 13)).foregroundStyle(Soot.muted)
            }
            Spacer(minLength: 16)
            HStack(spacing: 16) {
                ForEach(AgentTool.allCases) { tool in
                    if let reading = usage.entries[tool]?.usage { gauge(tool, reading, now: now) }
                }
            }
        }
        .padding(.bottom, 8)
    }

    /// What is left of an agent's plan, quietly: its mark, a thin bar, the figure with its age once
    /// it is old. Nothing while the reading says nothing (no window, or every window reset since).
    @ViewBuilder private func gauge(_ tool: AgentTool, _ reading: AgentUsage, now: Date) -> some View {
        if !reading.lapsed(at: now), reading.limitReached || reading.live(at: now).first != nil {
            let left = reading.limitReached ? 0 : reading.live(at: now).first?.leftPercent ?? 0
            let tight = reading.tight(at: now)
            let seconds = now.timeIntervalSince(reading.readAt)
            let age = seconds > AgentUsage.fresh ? " · \(AgentSession.span(seconds)) ago" : ""
            HStack(spacing: 6) {
                AgentMark(tool: tool, size: 14)
                Capsule().fill(Soot.line).frame(width: 44, height: 4)
                    .overlay(alignment: .leading) {
                        Capsule().fill(tight ? Theme.chart3 : Soot.muted).frame(width: max(2, 44 * CGFloat(left) / 100), height: 4)
                    }
                    .accessibilityHidden(true)
                Text(reading.limitReached ? "Limit reached\(age)" : "\(left)% left\(age)")
                    .font(.system(size: 12)).foregroundStyle(tight ? Soot.ink : Soot.muted).lineLimit(1)
            }
            .sootTip(tool.label, detail: reading.line(at: now))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(tool.label): \(reading.line(at: now))")
        }
    }

    // MARK: Sections

    private func section<Content: View>(_ title: String, symbol: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 12, weight: .medium)).accessibilityHidden(true)
                Text(title).font(.system(size: 12, weight: .semibold))
            }
            .foregroundStyle(Soot.muted)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            content()
        }
        .padding(.top, 20)
    }

    private func rows<Content: View>(_ list: [AgentBoard.Row], @ViewBuilder row: @escaping (AgentBoard.Row) -> Content) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(list.enumerated()), id: \.element.id) { index, item in
                row(item)
                if index < list.count - 1 { Rectangle().fill(Soot.line).frame(height: 1) }
            }
        }
        .padding(.horizontal, 16)
        .background(Soot.surface, in: RoundedRectangle(cornerRadius: 12))
    }

    /// The agent's mark, its name and the project: under a row that says more than one line.
    private func meta(_ row: AgentBoard.Row) -> some View {
        HStack(spacing: 6) {
            AgentMark(tool: row.session.tool, size: 14)
            Text(verbatim: "\(row.session.tool.label) · \(row.project.name)").font(.system(size: 12)).foregroundStyle(Soot.muted).lineLimit(1)
        }
    }

    /// The agent waits: what it asks, in full ink, and the one button of the page, which opens its
    /// session where the answer is given.
    private func needsRow(_ row: AgentBoard.Row, now: Date) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                NavigationLink(value: IssueRoute(project: row.project, issue: row.issue)) {
                    HStack(spacing: 8) {
                        IDPill(text: row.issue.identifier)
                        Text(MarkdownTheme.inline(row.issue.title, size: 14)).font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Soot.ink).lineLimit(1)
                    }
                }
                .buttonStyle(TertiaryButton(tint: .ink, lift: Soot.ground, font: .system(size: 14, weight: .semibold), height: 26))
                .padding(.horizontal, -6)
                .accessibilityHint("Opens the issue")
                Spacer(minLength: 8)
                Pill(text: "Waiting \(AgentSession.span(now.timeIntervalSince(row.session.since)))", tone: .warning)
            }
            if let sentence = row.session.sentence {
                Text(verbatim: sentence).font(.system(size: 13)).foregroundStyle(Soot.ink)
                    .lineLimit(3).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 12) {
                meta(row)
                Spacer(minLength: 12)
                if let link = row.session.link {
                    Link(destination: link) {
                        HStack(spacing: 5) {
                            Text("Answer in \(row.session.tool.label)")
                            Image(systemName: "arrow.up.right").font(.system(size: 11, weight: .bold)).accessibilityHidden(true)
                        }
                    }
                    .buttonStyle(PrimaryButton())
                    .accessibilityHint("Opens outside Dever")
                }
            }
        }
        .padding(.vertical, 14)
    }

    /// The agent finished: the whole row opens the issue, where its account is read and applied.
    /// Opening it is what takes the row out of "To review".
    private func reviewRow(_ row: AgentBoard.Row, now: Date) -> some View {
        NavigationLink(value: IssueRoute(project: row.project, issue: row.issue)) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    IDPill(text: row.issue.identifier)
                    Text(MarkdownTheme.inline(row.issue.title, size: 14)).font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Soot.ink).lineLimit(1)
                    Spacer(minLength: 8)
                    Text(row.session.words(at: now)).font(.system(size: 12)).foregroundStyle(Soot.muted).lineLimit(1)
                    Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold)).foregroundStyle(Soot.muted)
                        .accessibilityHidden(true)
                }
                // The agent's own account, never its last sentence: without one, the line stays short.
                if let summary = proposals.proposal(for: row.issue.identifier)?.summary {
                    Text(verbatim: summary).font(.system(size: 13)).foregroundStyle(Soot.ink.opacity(0.85))
                        .lineLimit(2).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                }
                meta(row)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 12).padding(.horizontal, 8)
        }
        .buttonStyle(RowButton(lift: .ground, radius: 8))
        .padding(.horizontal, -8).padding(.vertical, 2)
        .simultaneousGesture(TapGesture().onEnded { proposals.markOpened(row.session.id) })
        .accessibilityHint("Opens the issue")
    }

    /// One line: the issue, the agent's mark, the project and the state with its age.
    private func compactRow(_ row: AgentBoard.Row, now: Date) -> some View {
        NavigationLink(value: IssueRoute(project: row.project, issue: row.issue)) {
            HStack(spacing: 8) {
                IDPill(text: row.issue.identifier)
                Text(MarkdownTheme.inline(row.issue.title, size: 14)).font(.system(size: 14))
                    .foregroundStyle(Soot.ink).lineLimit(1)
                Spacer(minLength: 8)
                AgentMark(tool: row.session.tool, size: 14)
                Text(verbatim: "\(row.project.name) · \(row.session.words(at: now))")
                    .font(.system(size: 12)).foregroundStyle(Soot.muted).lineLimit(1)
            }
            .padding(.vertical, 10).padding(.horizontal, 8)
        }
        .buttonStyle(RowButton(lift: .ground, radius: 8))
        .padding(.horizontal, -8).padding(.vertical, 2)
        .accessibilityLabel("\(row.issue.identifier), \(row.issue.title): \(row.session.tool.label), \(row.session.words(at: now))")
        .accessibilityHint("Opens the issue")
    }

    private func recent(_ list: [AgentBoard.Row], now: Date) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { Motion.run(Motion.ui, fade: true) { showsRecent.toggle() } } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold))
                        .rotationEffect(.degrees(showsRecent ? 90 : 0)).accessibilityHidden(true)
                    Text("Recent · \(list.count)")
                }
            }
            .buttonStyle(TertiaryButton(tint: .muted, lift: Soot.surface, font: .system(size: 13, weight: .medium)))
            .padding(.leading, -8)
            .accessibilityLabel("Recent, \(list.count) \(list.count == 1 ? "session" : "sessions")")
            .accessibilityValue(showsRecent ? "Expanded" : "Collapsed")
            if showsRecent { rows(list) { compactRow($0, now: now) } }
        }
        .padding(.top, 20)
    }

    // MARK: Quiet

    /// Nothing waits and nothing runs: the issues an agent can be started on, or one quiet line.
    @ViewBuilder private var quiet: some View {
        let list = startable
        if list.isEmpty {
            QuietEmpty(symbol: "moon.zzz", text: "No session open right now")
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Soot.surface, in: RoundedRectangle(cornerRadius: 12))
                .padding(.top, 20)
        } else {
            section("Ready to start", symbol: "play") {
                VStack(spacing: 0) {
                    ForEach(Array(list.enumerated()), id: \.element.id) { index, item in
                        HStack(spacing: 12) {
                            NavigationLink(value: IssueRoute(project: item.project, issue: item.issue)) {
                                HStack(spacing: 8) {
                                    IDPill(text: item.issue.identifier)
                                    Text(MarkdownTheme.inline(item.issue.title, size: 14)).font(.system(size: 14, weight: .medium))
                                        .foregroundStyle(Soot.ink).lineLimit(1)
                                }
                            }
                            .buttonStyle(TertiaryButton(tint: .ink, lift: Soot.ground, font: .system(size: 14, weight: .medium), height: 26))
                            .padding(.horizontal, -6)
                            .accessibilityHint("Opens the issue")
                            Spacer(minLength: 8)
                            Text(verbatim: item.project.name).font(.system(size: 12)).foregroundStyle(Soot.muted).lineLimit(1)
                            AgentStartMenu(project: item.project, issue: item.issue, fill: Soot.ground,
                                           open: Binding(get: { menu == item.id }, set: { menu = $0 ? item.id : nil }),
                                           started: { tool, _ in started(item, with: tool) },
                                           failed: { note = ($0, true) })
                        }
                        .frame(minHeight: 52)
                        .zIndex(menu == item.id ? 1 : 0)
                        if index < list.count - 1 { Rectangle().fill(Soot.line).frame(height: 1) }
                    }
                }
                .padding(.horizontal, 16)
                .background(Soot.surface, in: RoundedRectangle(cornerRadius: 12))
            }
            .zIndex(menu == nil ? 0 : 1)
        }
    }

    private var unfollowed: some View {
        VStack(alignment: .leading, spacing: 12) {
            QuietEmpty(symbol: "antenna.radiowaves.left.and.right.slash", text: "Dever follows no agent yet")
            Button("Follow an agent in Settings") {
                openSettings()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                    NotificationCenter.default.post(name: .showSettingsSection, object: SettingsView.Section.agents.rawValue)
                }
            }
            .buttonStyle(SecondaryButton())
            .padding(.leading, 12)
        }
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Soot.surface, in: RoundedRectangle(cornerRadius: 12))
        .padding(.top, 20)
    }

    // MARK: Data

    /// On opening: the active projects' issues if they are older than five minutes (the same
    /// list the project page holds, never a second copy), and the agents' usage within its budget.
    private func load() async {
        guard Snapshotter.directory == nil else { return }
        await usage.refresh()
        guard !Canary.isOn else { return }
        for project in app.activeProjects {
            if let linear = project.linear?.id { _ = try? await issues.load(project: linear, maxAge: 300, app: app) }
        }
    }

    /// An agent was opened on the issue: the issue moves to the team's first started state, as a
    /// start from Delivery does. Shown at once, put back if Linear refuses.
    private func started(_ item: AgentBoard.Startable, with tool: AgentTool) {
        let opened = "\(item.issue.identifier) opened in \(tool.label)"
        Task {
            guard !Canary.isOn, let team = item.issue.team?.id,
                  let state = (try? await issues.team(team, app: app))?.states.sorted(by: { $0.position < $1.position })
                    .first(where: { $0.type == "started" && !Delivery.isReviewState($0.name) }) else {
                note = (opened, false)
                return
            }
            let current = issues.row(item.issue.id) ?? item.issue
            var optimistic = current
            optimistic.state = .init(id: state.id, name: state.name, type: state.type, color: state.color)
            do {
                try await issues.update(current.id, change: .init(stateID: state.id), optimistic: optimistic, previous: current, app: app)
                note = ("\(opened) · moved to \(state.name)", false)
            } catch {
                note = ("\(opened), but not moved in Linear: \(error.localizedDescription)", true)
            }
        }
    }
}
