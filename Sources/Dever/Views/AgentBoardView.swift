import SwiftUI

/// The agents' board, as one list sorted by what each agent asks: the agent that waits for an
/// answer, then the finished work not opened yet, then the agents at work; what was already looked
/// at is folded under it. A line starts with the agent's mark, which carries the state as a badge,
/// and says that state once, in a word with its age. Only sessions on an issue of a followed
/// project. When all is quiet, the issues ready to start, in the same lines.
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
                        let inbox = triage.inbox
                        if !inbox.isEmpty {
                            list(inbox) { entry in
                                if entry.standing == .needsYou { needsRow(entry.row, now: now) } else { openRow(entry, now: now) }
                            }
                            .padding(.top, 16)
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

    /// The title, and what is left of each agent's plan. The count of each kind of line is said
    /// by the lines themselves; it stays in the title's accessible value.
    private func head(_ triage: AgentBoard.Triage, now: Date) -> some View {
        HStack(alignment: .center, spacing: 16) {
            Text("Agents").font(.system(size: 28, weight: .semibold)).tracking(-0.8).foregroundStyle(Soot.ink)
                .accessibilityAddTraits(.isHeader)
                .accessibilityValue(triage.summary)
            Spacer(minLength: 16)
            HStack(spacing: 16) {
                ForEach(AgentTool.allCases) { tool in
                    if let reading = usage.entries[tool]?.usage { gauge(tool, reading, now: now) }
                }
            }
        }
    }

    /// What is left of an agent's plan: its mark in a ring that empties, the figure beside it, with
    /// its age once it is old. Nothing while the reading says nothing (no window, or every window
    /// reset since). The windows and their reset times are in the tip.
    @ViewBuilder private func gauge(_ tool: AgentTool, _ reading: AgentUsage, now: Date) -> some View {
        if !reading.lapsed(at: now), reading.limitReached || reading.live(at: now).first != nil {
            let left = reading.limitReached ? 0 : reading.live(at: now).first?.leftPercent ?? 0
            let tight = reading.tight(at: now)
            let seconds = now.timeIntervalSince(reading.readAt)
            let age = seconds > AgentUsage.fresh ? " · \(AgentSession.span(seconds)) ago" : ""
            HStack(spacing: 7) {
                ZStack {
                    Circle().stroke(Soot.line, lineWidth: 2)
                    Circle().trim(from: 0, to: CGFloat(left) / 100)
                        .stroke(tight ? Theme.chart3 : Soot.muted, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .motion(Motion.ui, value: left)
                    AgentMark(tool: tool, size: 14)
                }
                .frame(width: 26, height: 26)
                .accessibilityHidden(true)
                Text(verbatim: "\(left)%\(age)").font(.system(size: 12, weight: tight ? .medium : .regular)).monospacedDigit()
                    .foregroundStyle(tight ? Soot.ink : Soot.muted).lineLimit(1)
            }
            .sootTip(tool.label, detail: reading.line(at: now))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(tool.label): \(reading.line(at: now))")
        }
    }

    // MARK: Lines

    /// One panel of lines, a hairline between two, starting where the text starts. The panel's
    /// corner is the hovered line's corner plus what separates them.
    private func list<Item: Identifiable, Content: View>(_ items: [Item], raised: Item.ID? = nil,
                                                          @ViewBuilder line: @escaping (Item) -> Content) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                line(item).zIndex(raised == item.id ? 1 : 0)
                if index < items.count - 1 { Rectangle().fill(Soot.line).frame(height: 1).padding(.leading, 40) }
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 4)
        .background(Soot.surface, in: RoundedRectangle(cornerRadius: 14))
    }

    private func title(_ issue: LinearIssue, weight: Font.Weight, ink: Color = Soot.ink) -> some View {
        HStack(spacing: 8) {
            let text = Text(MarkdownTheme.inline(issue.title, size: 14)).font(.system(size: 14, weight: weight))
            text.foregroundStyle(ink).lineLimit(1)
                .sootTip(whenCut: text, title: issue.title)
            IDPill(text: issue.identifier).fixedSize()
        }
    }

    /// The project, then the state in a word with its age; a wait is the one that takes a colour.
    private func meta(_ row: AgentBoard.Row, _ standing: AgentBoard.Standing, now: Date) -> some View {
        let waits = standing == .needsYou
        return (Text(verbatim: "\(row.project.name) · ").foregroundStyle(Soot.muted)
                + Text(AgentBoard.words(row.session, at: now)).fontWeight(waits ? .medium : .regular)
                    .foregroundStyle(waits ? Theme.pillWarning.ink : Soot.muted))
            .font(.system(size: 12)).monospacedDigit().lineLimit(1)
            .layoutPriority(1)
    }

    private func spoken(_ row: AgentBoard.Row, now: Date) -> String {
        "\(row.issue.identifier), \(row.issue.title): \(row.session.tool.label), \(AgentBoard.words(row.session, at: now)), \(row.project.name)"
    }

    /// The agent waits: what it asks, in full ink, and the one lime button of the page, which
    /// opens its session where the answer is given.
    private func needsRow(_ row: AgentBoard.Row, now: Date) -> some View {
        HStack(alignment: .top, spacing: 12) {
            AgentBadge(session: row.session, standing: .needsYou, now: now)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    NavigationLink(value: IssueRoute(project: row.project, issue: row.issue)) {
                        title(row.issue, weight: .semibold)
                    }
                    .buttonStyle(TertiaryButton(tint: .ink, lift: Soot.ground, font: .system(size: 14, weight: .semibold), height: 28))
                    .padding(.horizontal, -8)
                    .accessibilityLabel(spoken(row, now: now))
                    .accessibilityHint("Opens the issue")
                    Spacer(minLength: 8)
                    meta(row, .needsYou, now: now).accessibilityHidden(true)
                }
                HStack(alignment: .center, spacing: 16) {
                    if let sentence = row.session.sentence {
                        Text(verbatim: sentence).font(.system(size: 13)).foregroundStyle(Soot.ink).lineSpacing(2)
                            .lineLimit(3).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                    if let link = row.session.link {
                        Link(destination: link) {
                            HStack(spacing: 5) {
                                Text("Answer")
                                Image(systemName: "arrow.up.right").font(.system(size: 11, weight: .bold)).accessibilityHidden(true)
                            }
                        }
                        .buttonStyle(PrimaryButton())
                        .accessibilityLabel("Answer in \(row.session.tool.label)")
                        .accessibilityHint("Opens outside Dever")
                    }
                }
            }
        }
        .padding(.vertical, 12)
    }

    /// A line that opens its issue as a whole: finished work (opening it is what takes it out of
    /// the list), an agent at work, or a session already looked at.
    private func openRow(_ entry: AgentBoard.Entry, now: Date) -> some View {
        let row = entry.row, review = entry.standing == .toReview
        return NavigationLink(value: IssueRoute(project: row.project, issue: row.issue)) {
            HStack(spacing: 12) {
                AgentBadge(session: row.session, standing: entry.standing, now: now)
                title(row.issue, weight: review ? .semibold : .regular, ink: entry.standing == .recent ? Soot.muted : Soot.ink)
                Spacer(minLength: 8)
                meta(row, entry.standing, now: now)
                if review {
                    Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold)).foregroundStyle(Soot.muted)
                        .accessibilityHidden(true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 10).padding(.horizontal, 8)
        }
        .buttonStyle(RowButton(lift: .ground, radius: 8))
        .padding(.horizontal, -8).padding(.vertical, 2)
        .simultaneousGesture(TapGesture().onEnded { if review { proposals.markOpened(row.session.id) } })
        .accessibilityLabel(spoken(row, now: now))
        .accessibilityHint("Opens the issue")
    }

    private func recent(_ rows: [AgentBoard.Row], now: Date) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { Motion.run(Motion.ui, fade: true) { showsRecent.toggle() } } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold))
                        .rotationEffect(.degrees(showsRecent ? 90 : 0)).accessibilityHidden(true)
                    Text("Recent · \(rows.count)").monospacedDigit()
                }
            }
            .buttonStyle(TertiaryButton(tint: .muted, lift: Soot.surface, font: .system(size: 13, weight: .medium)))
            .padding(.leading, -8)
            .accessibilityLabel("Recent, \(rows.count) \(rows.count == 1 ? "session" : "sessions")")
            .accessibilityValue(showsRecent ? "Expanded" : "Collapsed")
            if showsRecent {
                list(rows.map { AgentBoard.Entry(row: $0, standing: .recent) }) { openRow($0, now: now) }
            }
        }
        .padding(.top, 16)
    }

    // MARK: Quiet

    /// Nothing waits and nothing runs: the issues an agent can be started on, as lines of the same
    /// list with an empty place where the agent's mark will be, or one quiet line.
    @ViewBuilder private var quiet: some View {
        let ready = startable
        if ready.isEmpty {
            QuietEmpty(symbol: "moon.zzz", text: "No session open right now")
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Soot.surface, in: RoundedRectangle(cornerRadius: 14))
                .padding(.top, 16)
        } else {
            list(ready, raised: menu) { item in
                HStack(spacing: 12) {
                    Circle().strokeBorder(Soot.edge, style: StrokeStyle(lineWidth: 1.5, dash: [3, 3]))
                        .frame(width: 28, height: 28).accessibilityHidden(true)
                    NavigationLink(value: IssueRoute(project: item.project, issue: item.issue)) {
                        title(item.issue, weight: .medium)
                    }
                    .buttonStyle(TertiaryButton(tint: .ink, lift: Soot.ground, font: .system(size: 14, weight: .medium), height: 28))
                    .padding(.horizontal, -8)
                    .accessibilityLabel("\(item.issue.identifier), \(item.issue.title): ready to start, \(item.project.name)")
                    .accessibilityHint("Opens the issue")
                    Spacer(minLength: 8)
                    Text(verbatim: item.project.name).font(.system(size: 12)).foregroundStyle(Soot.muted).lineLimit(1)
                    AgentStartMenu(project: item.project, issue: item.issue, fill: Soot.ground, quiet: true,
                                   open: Binding(get: { menu == item.id }, set: { menu = $0 ? item.id : nil }),
                                   started: { tool, _ in started(item, with: tool) },
                                   failed: { note = ($0, true) })
                }
                .frame(minHeight: 52)
            }
            .padding(.top, 16)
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

/// An agent's mark with its state at its corner, never by colour alone: a question mark on amber
/// while it waits, a check on green once it finished, a lime dot that breathes while it works
/// (muted and still once it went quiet), a hollow one before it started. Nothing on a line
/// already looked at. The corner is cut out of the mark, so the badge sits on whatever is behind.
private struct AgentBadge: View {
    let session: AgentSession
    let standing: AgentBoard.Standing
    let now: Date

    var body: some View {
        if standing == .recent {
            AgentMark(tool: session.tool, size: 28).opacity(0.6)
        } else {
            AgentMark(tool: session.tool, size: 28)
                .mask {
                    Path { path in
                        path.addRect(CGRect(x: 0, y: 0, width: 28, height: 28))
                        path.addEllipse(in: CGRect(x: 15, y: 15, width: 18, height: 18))
                    }
                    .fill(style: FillStyle(eoFill: true))
                }
                .overlay(alignment: .bottomTrailing) { badge.frame(width: 14, height: 14).offset(x: 3, y: 3) }
        }
    }

    @ViewBuilder private var badge: some View {
        switch standing {
        case .needsYou: glyph("questionmark", on: Theme.chart3)
        case .toReview: glyph("checkmark", on: Theme.positive)
        case .working, .recent:
            if session.state == .ready {
                Circle().strokeBorder(Soot.muted, lineWidth: 1.5).frame(width: 9, height: 9)
            } else {
                let live = !session.stale(at: now)
                Circle().fill(live ? Soot.lime : Soot.muted).frame(width: 9, height: 9).breathes(live)
            }
        }
    }

    private func glyph(_ symbol: String, on fill: Color) -> some View {
        Circle().fill(fill)
            .overlay(Image(systemName: symbol).font(.system(size: 8, weight: .heavy)).foregroundStyle(Soot.surface))
    }
}
