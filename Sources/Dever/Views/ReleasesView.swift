import SwiftUI

/// The weekly release as a path to walk: a verdict (how many steps are left, how many tickets
/// QA validated, how long is left), then the steps in the order they are done, the first one
/// not done carrying what to do. What is on board and what shipped are folded at the foot.
/// The cycle is read off the calendar; the rest is `ReleaseStore`'s feed laid over the issues
/// `IssueStore` holds (`ReleaseBoard`). Its data contract is on `ReleaseStore`.
struct ReleasesView: View {
    @EnvironmentObject var app: AppState
    @ObservedObject private var store = ReleaseStore.shared
    @ObservedObject private var issues = IssueStore.shared
    @AppStorage("releases.grouping") private var groupingRaw = ReleaseBoard.Grouping.project.rawValue
    /// The groups whose tickets are shown, and those listing every one of them.
    @State private var unfolded: Set<String> = []
    @State private var whole: Set<String> = []
    @State private var search = ""
    @State private var showsAllShipped = false
    @State private var showsAllLate = false
    /// The project whose tickets are shown under the tiles; the two lists folded at the foot.
    @State private var picked: String?
    @State private var showsBoard = false
    @State private var showsShipped = false
    /// The late merges labelled on this screen: they stay listed, so a wrong pick can be changed.
    @State private var labelled: Set<Int> = []
    @State private var noteTask: Task<Void, Never>?
    @Environment(\.openSettings) private var openSettings
    @State private var asking: ReleaseBoard.NoGo?
    @State private var note: (text: String, failed: Bool)?
    @FocusState private var searching: Bool

    private var grouping: ReleaseBoard.Grouping { ReleaseBoard.Grouping(rawValue: groupingRaw) ?? .project }

    /// The followed projects with the issues already held: the one copy the project pages use.
    private var followed: [(project: Project, issues: [LinearIssue])] {
        ReleaseDemo.projects ?? app.projects.map { project in (project, project.linear.map { issues.issues(project: $0.id) } ?? []) }
    }

    var body: some View {
        ScrollView {
            TimelineView(.periodic(from: .now, by: 30)) { context in
                let now = ReleaseDemo.now ?? context.date
                let moment = ReleaseCycle.moment(at: now)
                VStack(alignment: .leading, spacing: 0) {
                    if let feed = store.feed {
                        let board = ReleaseBoard.board(feed: feed, projects: followed, step: moment.step)
                        let path = ReleaseBoard.path(board, moment: moment, requestOpen: feed.heads.openRelease != nil)
                        hero(moment, now: now, clock: context.date, feed: feed, board: board, path: path)
                        steps(feed, board, path)
                        if let note {
                            Text(note.text).font(.system(size: 12)).foregroundStyle(note.failed ? Theme.negative : Soot.muted)
                                .fixedSize(horizontal: false, vertical: true).padding(.top, 10).padding(.leading, 42).transition(.opacity)
                        }
                        VStack(spacing: 0) {
                            onBoard(board)
                            if !board.shipped.isEmpty { shipped(board) }
                        }
                        .padding(.top, 24)
                    } else {
                        hero(moment, now: now, clock: context.date, feed: nil, board: nil, path: nil)
                        if let missing = store.feedMissing {
                            nothing(missing)
                        } else if store.feedFailed {
                            unread
                        } else {
                            loading
                        }
                    }
                }
                .dissolveWhenReduced(value: store.feed)
                .motion(Motion.ui, value: store.feed)
                .motion(Motion.ui, fade: true, value: note?.text)
            }
            .frame(maxWidth: 860, alignment: .leading)
            .padding(.horizontal, 40)
            .padding(.vertical, 28)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Soot.ground)
        .navigationTitle("Releases")
        .windowTitleHidden()
        // What leaves for GitHub from here may change the feed: read again on the way back.
        .environment(\.openURL, OpenURLAction { url in
            LookAgain.shared.openedExternally(url)
            if url.host()?.hasSuffix("github.com") == true { store.opened() }
            return .systemAction
        })
        .sheet(item: $asking) { ask in
            GoAskSheet(ask: ask, release: ReleaseCycle.title(ReleaseCycle.moment(at: ReleaseDemo.now ?? Date()))) { channel in
                say("Posted in #\(channel)")
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .lookAgain)) { _ in
            guard Snapshotter.directory == nil else { return }
            Task { await store.refreshFeed(app) }
        }
        .task { await keepCurrent() }
    }

    // MARK: Verdict

    /// Where the release stands, in words and on the week's dates: when merging should stop,
    /// when testing started and how far it is, when the go is due, when production is planned.
    /// The release request is offered here only once everything before it is done (or when it
    /// is already open); until then it sits, quiet, at the end of the list.
    private func hero(_ moment: ReleaseCycle.Moment, now: Date, clock: Date, feed: ReleaseBoard.Feed?, board: ReleaseBoard.Board?,
                      path: ReleaseBoard.Path?) -> some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(ReleaseCycle.title(moment)).font(.system(size: 13, weight: .medium)).foregroundStyle(Soot.muted).monospacedDigit()
                    Text(ReleaseCycle.standing(moment, tested: path?.tested ?? 0, total: path?.total ?? 0))
                        .font(.system(size: 28, weight: .semibold)).tracking(-0.8)
                        .foregroundStyle(Soot.ink).monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
                        .accessibilityAddTraits(.isHeader)
                }
                Spacer(minLength: 16)
                VStack(alignment: .trailing, spacing: 12) {
                    freshness(clock)
                    if let path, let feed, path.ready, let url = feed.releaseURL {
                        Link(destination: url) {
                            HStack(spacing: 5) {
                                Text(path.requestOpen ? "Open release request" : "Create release request")
                                Image(systemName: "arrow.up.right").font(.system(size: 11, weight: .bold)).accessibilityHidden(true)
                            }
                        }
                        .buttonStyle(PrimaryButton())
                        .accessibilityHint("Opens GitHub")
                    }
                }
            }
            timeline(moment, now: now, path: path)
        }
    }

    /// The week on one line: four dates evenly spread, the line filled up to now.
    private func timeline(_ moment: ReleaseCycle.Moment, now: Date, path: ReleaseBoard.Path?) -> some View {
        let dates = ReleaseCycle.milestones(moment, at: now)
        let fraction = ReleaseCycle.progress(moment, at: now)
        let current = dates.last(where: \.passed)?.kind
        return HStack(alignment: .top, spacing: 0) {
            ForEach(dates) { date in
                VStack(alignment: .leading, spacing: 8) {
                    dot(date, current: date.kind == current)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(name(date)).font(.system(size: 13, weight: date.kind == current ? .semibold : .medium))
                            .foregroundStyle(date.passed ? Soot.ink : Soot.muted).lineLimit(1)
                        Text(ReleaseCycle.stamp(date.date)).font(.system(size: 12)).foregroundStyle(Soot.muted).monospacedDigit().lineLimit(1)
                        if date.kind == .testing, date.passed, let path, path.total > 0 {
                            HStack(spacing: 8) {
                                progress(Double(path.tested) / Double(path.total), done: path.tested == path.total)
                                Text("\(ReleaseCycle.percent(path.tested, path.total)) % · \(path.tested) of \(path.total)")
                                    .font(.system(size: 12, weight: .medium)).foregroundStyle(Soot.ink).monospacedDigit().lineLimit(1)
                            }
                            .padding(.top, 4)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
                .accessibilityLabel("\(name(date)), \(ReleaseCycle.stamp(date.date))\(date.passed ? ", passed" : "")")
            }
        }
        .background(alignment: .topLeading) {
            GeometryReader { geo in
                // From the first date's mark to the last one's: three of the four columns.
                let span = geo.size.width * 0.75
                ZStack(alignment: .leading) {
                    Capsule().fill(Soot.ink.opacity(0.12)).frame(width: span, height: 3)
                    Capsule().fill(Soot.lime).frame(width: max(0, span * fraction), height: 3)
                }
                .offset(x: 12, y: 10.5)
            }
            .accessibilityHidden(true)
        }
        .motion(Motion.ui, value: fraction)
    }

    /// A date's mark: a check once passed, lime for the stretch the week is in, an outline ahead.
    private func dot(_ date: ReleaseCycle.Milestone, current: Bool) -> some View {
        ZStack {
            Circle().fill(Soot.ground)
            if current {
                Circle().fill(Soot.lime)
                Image(systemName: symbol(date.kind)).font(.system(size: 11, weight: .bold)).foregroundStyle(Soot.limeInk)
            } else if date.passed {
                Circle().fill(Soot.lime)
                Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(Soot.limeInk)
            } else {
                Circle().strokeBorder(Soot.edge.opacity(0.7))
                Image(systemName: symbol(date.kind)).font(.system(size: 11, weight: .medium)).foregroundStyle(Soot.muted)
            }
        }
        .frame(width: 24, height: 24)
        .accessibilityHidden(true)
    }

    private func symbol(_ kind: ReleaseCycle.Milestone.Kind) -> String {
        switch kind {
        case .freeze: "snowflake"
        case .testing: "checklist"
        case .go: "checkmark.seal"
        case .production: "paperplane"
        }
    }

    private func name(_ date: ReleaseCycle.Milestone) -> String {
        switch date.kind {
        case .freeze: date.passed ? "Merging stopped" : "Stop merging"
        case .testing: date.passed ? "Testing started" : "Testing starts"
        case .go: date.passed ? "Go was due" : "Go due"
        case .production: "Production"
        }
    }

    /// The age of the last read that went through. Once a refresh failed, or the value is twice
    /// its budget old, it says so and offers to read again.
    @ViewBuilder private func freshness(_ clock: Date) -> some View {
        if let read = store.feedLoadedAt, store.feed != nil {
            let seconds = clock.timeIntervalSince(read)
            let age = seconds < 60 ? "now" : "\(AgentSession.span(seconds)) ago"
            let old = store.feedFailed || seconds > ReleaseStore.budget * 2
            HStack(spacing: 2) {
                Text(old && store.feedFailed ? "Read \(age), couldn't refresh" : "Updated \(age)")
                    .font(.system(size: 12)).foregroundStyle(Soot.muted).monospacedDigit().lineLimit(1)
                if old {
                    Button("Check now") { Task { await store.refreshFeed(app, force: true) } }
                        .buttonStyle(TertiaryButton(lift: Soot.surface, font: .system(size: 12, weight: .medium), height: 24))
                }
            }
        }
    }

    // MARK: Path

    private func steps(_ feed: ReleaseBoard.Feed, _ board: ReleaseBoard.Board, _ path: ReleaseBoard.Path) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            // The freeze is one of the dates above; the list keeps what is done by someone.
            let shown = path.steps.filter { $0.kind != .freeze }
            let left = shown.filter { $0.kind != .request && $0.state != .done }.count
            title("Before the release", detail: left > 0 ? "\(left) to do" : nil).padding(.bottom, 4)
            ForEach(Array(shown.enumerated()), id: \.element.id) { index, step in
                stepRow(step, number: index + 1, last: index == shown.count - 1, feed: feed, board: board, path: path)
            }
        }
        .padding(.top, 28)
        .dissolveWhenReduced(value: path.steps)
        .motion(Motion.ui, value: path.steps.map(\.id))
    }

    /// A step: its mark (done, to do now, ahead), its sentence, the one action it has, and under
    /// it what it is about when there is something to do.
    private func stepRow(_ step: ReleaseBoard.Path.Step, number: Int, last: Bool, feed: ReleaseBoard.Feed, board: ReleaseBoard.Board,
                         path: ReleaseBoard.Path) -> some View {
        HStack(alignment: .top, spacing: 14) {
            mark(step, number: number)
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Text(verbatim: step.title).font(.system(size: 14, weight: step.state == .now ? .semibold : .regular))
                        .foregroundStyle(Soot.ink).monospacedDigit().lineLimit(1)
                    if step.kind == .qa, step.state == .done, let detail = step.detail {
                        IDPill(text: detail).fixedSize()
                    } else if let detail = step.detail {
                        Text(verbatim: "· \(detail)").font(.system(size: 13)).foregroundStyle(Soot.muted).monospacedDigit().lineLimit(1)
                    }
                    Spacer(minLength: 12)
                    stepAction(step, feed: feed, path: path)
                }
                .frame(minHeight: 28)
                stepContent(step, board: board)
            }
        }
        .padding(.vertical, 9)
        .background(alignment: .topLeading) {
            if !last {
                Rectangle().fill(Soot.line).frame(width: 1).padding(.top, 41).padding(.bottom, -5)
                    .frame(maxHeight: .infinity, alignment: .top).padding(.leading, 13.5)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Step \(number), \(step.state == .done ? "done" : step.state == .now ? "to do now" : "ahead"): \(step.title)")
    }

    /// Done: a green check. To do now: the step's glyph on lime. Ahead: the glyph, outlined.
    private func mark(_ step: ReleaseBoard.Path.Step, number: Int) -> some View {
        ZStack {
            switch step.state {
            case .done:
                Circle().fill(Theme.positive.opacity(0.16))
                Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.positive)
            case .now:
                Circle().fill(Soot.lime)
                Image(systemName: glyph(step.kind)).font(.system(size: 12, weight: .bold)).foregroundStyle(Soot.limeInk)
            case .ahead:
                Circle().strokeBorder(Soot.edge.opacity(0.6))
                Image(systemName: glyph(step.kind)).font(.system(size: 12, weight: .medium)).foregroundStyle(Soot.muted)
            }
        }
        .frame(width: 28, height: 28)
        .accessibilityHidden(true)
    }

    private func glyph(_ kind: ReleaseBoard.Path.Kind) -> String {
        switch kind {
        case .freeze: "snowflake"
        case .qa: "tag"
        case .classify: "arrow.triangle.merge"
        case .go: "checkmark.seal"
        case .backMerge: "arrow.uturn.backward"
        case .request: "paperplane"
        }
    }

    @ViewBuilder private func stepAction(_ step: ReleaseBoard.Path.Step, feed: ReleaseBoard.Feed, path: ReleaseBoard.Path) -> some View {
        switch step.kind {
        case .backMerge:
            if let url = feed.backMergeURL { ExternalLink("Open back-merge", destination: url, lift: Soot.surface).padding(.trailing, -8) }
        case .request:
            // Before the rest is done the request is still a click away, without being proposed.
            if !path.ready, let url = feed.releaseURL {
                ExternalLink(path.requestOpen ? "Open release request" : "Create it anyway", destination: url, tint: .muted, lift: Soot.surface)
                    .padding(.trailing, -8)
            }
        default: EmptyView()
        }
    }

    @ViewBuilder private func stepContent(_ step: ReleaseBoard.Path.Step, board: ReleaseBoard.Board) -> some View {
        switch step.kind {
        case .classify:
            let late = board.late(keeping: labelled)
            if !late.isEmpty {
                Text("QA has not seen these. Say what each one is: QA reads it as a label on the pull request.")
                    .font(.system(size: 12)).foregroundStyle(Soot.muted).fixedSize(horizontal: false, vertical: true)
                    .padding(.top, -6)
                VStack(spacing: 0) {
                    ForEach(Array((showsAllLate ? late : Array(late.prefix(3))).enumerated()), id: \.element.id) { index, pull in
                        if index > 0 { Rectangle().fill(Soot.line).frame(height: 1) }
                        lateLine(pull)
                    }
                    if late.count > 3 { ShowAllButton(count: late.count, expanded: $showsAllLate).frame(maxWidth: .infinity, alignment: .leading) }
                }
                .padding(.horizontal, 14).padding(.vertical, 2)
                .background(Soot.surface, in: RoundedRectangle(cornerRadius: 14))
            }
        case .go:
            projectTiles(board)
        default: EmptyView()
        }
    }

    /// What is on board, one tile each: a followed project with its go or how many tickets are
    /// left to test, then what no project covers (tickets of other teams, pull requests that
    /// name no ticket), so nothing ships unseen. A tile opens its list and, for a project with a
    /// channel, the ask for the go.
    private func projectTiles(_ board: ReleaseBoard.Board) -> some View {
        let all = board.groups(.project)
        let groups = all.filter { $0.standing != .none }.sorted { ($0.total - $0.tested, $0.title) < ($1.total - $1.tested, $1.title) }
            + all.filter { $0.standing == .none }
        return VStack(alignment: .leading, spacing: 8) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 8)], alignment: .leading, spacing: 8) {
                ForEach(groups) { group in tile(group) }
            }
            if let group = groups.first(where: { $0.id == picked }) {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 10) {
                        Text(verbatim: group.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Soot.ink).lineLimit(1)
                        Text(group.count).font(.system(size: 12)).foregroundStyle(Soot.muted).monospacedDigit()
                        Spacer(minLength: 12)
                        if let ask = board.noGo.first(where: { $0.project.id == group.project?.id }) { askButton(ask).padding(.trailing, -8) }
                    }
                    .padding(.horizontal, 8).frame(minHeight: 40)
                    lines(of: leftFirst(group))
                }
                .padding(.horizontal, 6).padding(.top, 2)
                .background(Soot.surface, in: RoundedRectangle(cornerRadius: 14))
                .transition(.opacity)
            }
        }
        .dissolveWhenReduced(value: picked)
    }

    /// The tickets still to test before the tested ones.
    private func leftFirst(_ group: ReleaseBoard.Group) -> ReleaseBoard.Group {
        var group = group
        group.tickets = group.tickets.filter { !$0.tested } + group.tickets.filter(\.tested)
        return group
    }

    private func tile(_ group: ReleaseBoard.Group) -> some View {
        let left = group.total - group.tested
        let go = group.standing == .go
        let loose = group.standing == .none
        let on = picked == group.id
        return Button { Motion.run(Motion.ui, fade: true) { picked = on ? nil : group.id } } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Image(systemName: go ? "checkmark.circle.fill" : loose ? (group.id == "none" ? "questionmark.circle" : "tray") : "circle.dotted")
                        .font(.system(size: 12, weight: .medium)).foregroundStyle(go ? Theme.positive : Soot.muted).accessibilityHidden(true)
                    Text(verbatim: group.title).font(.system(size: 13, weight: .medium)).foregroundStyle(Soot.ink).lineLimit(1)
                }
                Text(go ? "Go" : loose ? group.count : "\(left) left to test").font(.system(size: 12, weight: go ? .semibold : .regular))
                    .foregroundStyle(go ? Theme.positive : Soot.muted).monospacedDigit().lineLimit(1)
                if loose {
                    Color.clear.frame(height: 4).padding(.top, 6)
                } else {
                    progress(Double(group.tested) / Double(max(group.total, 1)), done: go).padding(.top, 6)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12).padding(.vertical, 10)
        }
        .buttonStyle(RowButton(lift: .ground, radius: 12))
        .background(Soot.surface, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Soot.edge.opacity(on ? 1 : 0)))
        .accessibilityLabel("\(group.title), \(go ? "go" : loose ? group.count : "\(left) of \(group.total) tickets left to test")")
        .accessibilityValue(on ? "Expanded" : "Collapsed")
    }

    /// The message is drafted for the project's channel; without a channel there is nowhere to ask.
    @ViewBuilder private func askButton(_ ask: ReleaseBoard.NoGo) -> some View {
        if ask.project.slack != nil {
            Button("Draft the ask in Slack") { asking = ask }
                .buttonStyle(TertiaryButton(tint: .lime, lift: Soot.ground))
                .accessibilityHint("Opens the message for you to read before it is sent")
        }
    }

    private func symbol(_ kind: ReleaseBoard.Kind) -> String {
        switch kind {
        case .fix: "wrench.adjustable"
        case .hotfix: "flame"
        case .toCheck: "eye"
        }
    }

    /// What a choice tells QA.
    private func meaning(_ kind: ReleaseBoard.Kind) -> String {
        switch kind {
        case .fix: "Fixes something QA found in this release"
        case .hotfix: "Urgent, ships with this release as it is"
        case .toCheck: "New work QA must test before the go"
        }
    }

    /// A merge that landed after the QA tag, and what it is: a label on its pull request.
    private func lateLine(_ pull: ReleaseBoard.Pull) -> some View {
        let name = PullTitle.split(pull.title).title
        return HStack(spacing: 8) {
            Link(destination: pull.url) {
                HStack(spacing: 8) {
                    IDPill(text: "#\(pull.number)").fixedSize()
                    let title = Text(verbatim: name)
                    title.lineLimit(1).sootTip(whenCut: title.font(.system(size: 13)), title: name)
                }
            }
            .buttonStyle(TertiaryButton(tint: .ink, lift: Soot.ground, font: .system(size: 13)))
            .padding(.leading, -8)
            .accessibilityLabel("Pull request \(pull.number), \(name)")
            .accessibilityHint("Opens GitHub")
            Spacer(minLength: 12)
            HStack(spacing: 6) {
                ForEach(ReleaseBoard.Kind.allCases) { kind in
                    let on = pull.kind == kind
                    Button { classify(pull, kind) } label: {
                        Label(kind.title, systemImage: on ? "checkmark" : symbol(kind))
                            .labelStyle(.titleAndIcon).font(.system(size: 12, weight: .medium))
                            .foregroundStyle(on ? Soot.limeInk : Soot.ink)
                            .padding(.horizontal, 10).frame(height: 26)
                    }
                    .buttonStyle(ChipButton(on: on, fill: Soot.surface))
                    .sootTip(meaning(kind), detail: "Puts the label \(kind.label) on the pull request")
                    .accessibilityLabel("\(kind.title): \(meaning(kind))")
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
        }
        .frame(minHeight: 46)
    }

    // MARK: On board

    private func onBoard(_ board: ReleaseBoard.Board) -> some View {
        let groups = board.groups(grouping)
        let loose = board.ticketless.count
        let detail = board.onBoard.isEmpty ? "nothing merged since the last release"
            : ReleaseBoard.pulls(board.onBoard.count) + (loose > 0 ? " · \(loose) without a ticket" : "")
        return VStack(alignment: .leading, spacing: 10) {
            fold("On board", symbol: "shippingbox", detail: detail, open: $showsBoard)
            if showsBoard, !groups.isEmpty {
                SegmentPicker(label: "Group by", options: ReleaseBoard.Grouping.allCases.map { (label: $0.title, value: $0.rawValue) },
                              selection: $groupingRaw, width: 264, track: Soot.surface)
            }
            if !showsBoard {
            } else if groups.isEmpty {
                QuietEmpty(symbol: "shippingbox", text: "Nothing merged into staging since the last release")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Soot.surface, in: RoundedRectangle(cornerRadius: 14))
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(groups.enumerated()), id: \.element.id) { index, group in
                        if index > 0 { Rectangle().fill(Soot.line).frame(height: 1) }
                        groupRow(group)
                        if unfolded.contains(group.id) { lines(of: group) }
                    }
                }
                .padding(.horizontal, 14).padding(.vertical, 4)
                .background(Soot.surface, in: RoundedRectangle(cornerRadius: 14))
                .dissolveWhenReduced(value: groups.map(\.id) + unfolded.sorted() + whole.sorted())
                .motion(Motion.ui, value: groups.map(\.id))
            }
        }
        .dissolveWhenReduced(value: showsBoard)
    }

    /// A list kept folded at the foot of the page: its name, what it holds in a few words.
    private func fold(_ name: String, symbol: String, detail: String, open: Binding<Bool>) -> some View {
        Button { Motion.run(Motion.ui, fade: true) { open.wrappedValue.toggle() } } label: {
            HStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 13, weight: .semibold)).foregroundStyle(Soot.muted).frame(width: 20)
                    .accessibilityHidden(true)
                Text(name).font(.system(size: 14, weight: .semibold)).foregroundStyle(Soot.ink)
                Text(verbatim: "· \(detail)").font(.system(size: 13)).foregroundStyle(Soot.muted).monospacedDigit().lineLimit(1)
                Spacer(minLength: 12)
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold)).foregroundStyle(Soot.muted)
                    .rotationEffect(.degrees(open.wrappedValue ? 90 : 0)).accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10).frame(minHeight: 40)
        }
        .buttonStyle(RowButton(lift: .surface, radius: 10))
        .padding(.horizontal, -10)
        .accessibilityLabel("\(name), \(detail)")
        .accessibilityValue(open.wrappedValue ? "Expanded" : "Collapsed")
        .overlay(alignment: .top) { Rectangle().fill(Soot.line).frame(height: 1) }
    }

    /// A group in one line: its name, how many tickets, how far QA is, and a pill that says it.
    private func groupRow(_ group: ReleaseBoard.Group) -> some View {
        let open = unfolded.contains(group.id)
        return Button { Motion.run(Motion.ui) { if open { unfolded.remove(group.id) } else { unfolded.insert(group.id) } } } label: {
            HStack(spacing: 12) {
                Text(verbatim: group.title).font(.system(size: 14, weight: .medium)).foregroundStyle(Soot.ink).lineLimit(1)
                Text(group.count).font(.system(size: 12)).foregroundStyle(Soot.muted).monospacedDigit().lineLimit(1)
                Spacer(minLength: 12)
                switch group.standing {
                case .go:
                    progress(1, done: true)
                    Pill(text: "Go", tone: .positive).frame(width: 104, alignment: .trailing)
                case .progress(let tested, let total):
                    progress(Double(tested) / Double(max(total, 1)), done: false)
                    Pill(text: "\(tested) of \(total) tested", tone: .neutral).frame(width: 104, alignment: .trailing)
                case .none:
                    if group.id == "none" { Text("Link to a ticket").font(.system(size: 12)).foregroundStyle(Soot.muted) }
                }
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold)).foregroundStyle(Soot.muted)
                    .rotationEffect(.degrees(open ? 90 : 0)).accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 8).frame(minHeight: 44)
        }
        .buttonStyle(RowButton(lift: .ground, radius: 8))
        .padding(.horizontal, -8).padding(.vertical, 2)
        .accessibilityLabel("\(group.title), \(group.count)\(spoken(group.standing))")
        .accessibilityValue(open ? "Expanded" : "Collapsed")
    }

    private func spoken(_ standing: ReleaseBoard.Group.Standing) -> String {
        switch standing {
        case .go: ", go"
        case .progress(let tested, let total): ", \(tested) of \(total) tested"
        case .none: ""
        }
    }

    private func progress(_ fraction: Double, done: Bool) -> some View {
        Capsule().fill(Soot.ink.opacity(0.12))
            .overlay(alignment: .leading) {
                GeometryReader { geo in
                    Capsule().fill(done ? Theme.positive : Soot.muted).frame(width: max(4, geo.size.width * fraction))
                }
            }
            .frame(maxWidth: 88).frame(height: 4)
            .accessibilityHidden(true)
    }

    /// The tickets of a group (or the pull requests that name none), a few at first.
    @ViewBuilder private func lines(of group: ReleaseBoard.Group) -> some View {
        let all = whole.contains(group.id)
        VStack(spacing: 0) {
            ForEach(all ? group.tickets : Array(group.tickets.prefix(8))) { ticket in ticketLine(ticket) }
            ForEach(all ? group.pulls : Array(group.pulls.prefix(8))) { pull in
                Link(destination: pull.url) {
                    line(id: "#\(pull.number)", text: PullTitle.split(pull.title).title) {
                        Image(systemName: "arrow.up.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(Soot.muted).accessibilityHidden(true)
                    }
                }
                .buttonStyle(RowButton(lift: .ground, radius: 8)).padding(.horizontal, -8)
                .accessibilityHint("Opens GitHub, where a ticket's identifier in the title links it")
            }
            let count = max(group.tickets.count, group.pulls.count)
            if count > 8 {
                ShowAllButton(count: count, expanded: Binding(get: { all }, set: { if $0 { whole.insert(group.id) } else { whole.remove(group.id) } }))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.bottom, 8)
        .transition(.opacity)
    }

    /// A ticket: its page in Dever when its project is followed here, else its pull request.
    @ViewBuilder private func ticketLine(_ ticket: ReleaseBoard.Ticket) -> some View {
        let face = line(id: ticket.identifier, text: ticket.title) {
            if ticket.afterTag {
                Text("Not tested").font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.pillWarning.ink)
            } else if ticket.tested {
                Label("Tested", systemImage: "checkmark").labelStyle(.titleAndIcon).font(.system(size: 12)).foregroundStyle(Soot.muted)
            } else if let issue = ticket.issue {
                Text(verbatim: issue.state.name).font(.system(size: 12)).foregroundStyle(Soot.muted)
            }
        }
        if let issue = ticket.issue, let project = ticket.project, app.projects.contains(where: { $0.id == project.id }) {
            NavigationLink(value: IssueRoute(project: project, issue: issue)) { face }
                .buttonStyle(RowButton(lift: .ground, radius: 8)).padding(.horizontal, -8)
                .accessibilityHint("Opens the issue")
        } else if let url = ticket.pulls.first?.url {
            Link(destination: url) { face }
                .buttonStyle(RowButton(lift: .ground, radius: 8)).padding(.horizontal, -8)
                .accessibilityHint("Opens its pull request on GitHub")
        } else {
            face
        }
    }

    private func line<Trailing: View>(id: String, text: String, @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack(spacing: 10) {
            IDPill(text: id).fixedSize().frame(minWidth: 72, alignment: .leading)
            let title = Text(MarkdownTheme.inline(text, size: 13)).font(.system(size: 13))
            title.foregroundStyle(Soot.ink).lineLimit(1).sootTip(whenCut: title, title: text)
            Spacer(minLength: 12)
            trailing().lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 8).frame(minHeight: 34)
    }

    // MARK: Shipped

    private func shipped(_ board: ReleaseBoard.Board) -> some View {
        let found = board.search(search)
        let short = search.isEmpty && !showsAllShipped
        let rows = short ? Array(found.prefix(3)) : found
        let last = board.shipped.first.map { "last \($0.version ?? "#\($0.pull.number)"), \(ReleaseCycle.day($0.pull.mergedAt))" } ?? ""
        return VStack(alignment: .leading, spacing: 10) {
            fold("Shipped", symbol: "checkmark.circle", detail: last, open: $showsShipped)
            if showsShipped {
            searchField
            VStack(spacing: 0) {
                if rows.isEmpty {
                    QuietEmpty(symbol: "magnifyingglass", text: "Nothing shipped matches \u{201C}\(search)\u{201D}").padding(.horizontal, -12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                ForEach(Array(rows.enumerated()), id: \.element.release.id) { index, row in
                    if index > 0 { Rectangle().fill(Soot.line).frame(height: 1) }
                    shippedRow(row.release, match: row.match)
                }
                if search.isEmpty, found.count > 3 {
                    ShowAllButton(count: found.count, expanded: $showsAllShipped)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.leading, -4).padding(.bottom, 4)
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 4)
            .background(Soot.surface, in: RoundedRectangle(cornerRadius: 14))
            .dissolveWhenReduced(value: rows.map(\.release.id))
            .motion(Motion.ui, value: rows.map(\.release.id))
            }
        }
        .dissolveWhenReduced(value: showsShipped)
    }

    /// "4.12.0 · Wed 2 Dec · 5 projects · 41 tickets": opens the release's pull request.
    private func shippedRow(_ release: ReleaseBoard.Shipped, match: String?) -> some View {
        let name = release.version ?? "#\(release.pull.number)"
        let detail = match ?? release.summary
        return Link(destination: release.pull.url) {
            HStack(spacing: 10) {
                Text(verbatim: name).font(.system(size: 14, weight: .medium)).foregroundStyle(Soot.ink).monospacedDigit()
                    .frame(minWidth: 56, alignment: .leading)
                Text(ReleaseCycle.day(release.pull.mergedAt)).font(.system(size: 13)).foregroundStyle(Soot.muted).monospacedDigit()
                if release.hotfix { Pill(text: "Hotfix", tone: .neutral) }
                Spacer(minLength: 12)
                if let detail {
                    Text(verbatim: detail).font(.system(size: 13)).foregroundStyle(match == nil ? Soot.muted : Soot.ink).monospacedDigit().lineLimit(1)
                }
                Image(systemName: "arrow.up.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(Soot.muted).accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 8).frame(minHeight: 44)
        }
        .buttonStyle(RowButton(lift: .ground, radius: 8))
        .padding(.horizontal, -8).padding(.vertical, 2)
        .accessibilityLabel("\(release.hotfix ? "Hotfix" : "Release") \(name), \(ReleaseCycle.day(release.pull.mergedAt))\(detail.map { ", \($0)" } ?? "")")
        .accessibilityHint("Opens GitHub")
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").font(.system(size: 12, weight: .semibold)).foregroundStyle(Soot.muted).accessibilityHidden(true)
            TextField("Ticket or project", text: $search, prompt: Text("Ticket or project").foregroundStyle(Soot.muted))
                .textFieldStyle(.plain).font(.system(size: 13)).foregroundStyle(Soot.ink)
                .focused($searching)
                .accessibilityLabel("Search what shipped, by ticket or project")
            if !search.isEmpty {
                GlyphButton(symbol: "xmark", label: "Clear search", size: 20, glyphSize: 9, fill: Soot.ground) { search = "" }
            }
        }
        .padding(.leading, 12).padding(.trailing, 6)
        .frame(width: 232, height: 32)
        .background(Soot.surface, in: Capsule())
        .overlay(Capsule().strokeBorder(Soot.lime, lineWidth: 2).opacity(searching ? 1 : 0))
        .motion(Motion.quick, fade: true, value: searching)
    }

    // MARK: Pieces

    private func title(_ text: String, detail: String? = nil) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(text).font(.system(size: 15, weight: .semibold)).foregroundStyle(Soot.ink).accessibilityAddTraits(.isHeader)
            if let detail { Text(verbatim: "· \(detail)").font(.system(size: 13)).foregroundStyle(Soot.muted).monospacedDigit() }
        }
        .frame(minHeight: 32)
    }

    /// No value yet: the steps at their real sizes.
    private var loading: some View {
        VStack(alignment: .leading, spacing: 0) {
            Skeleton(width: 120, height: 14).frame(height: 32).padding(.top, 24).padding(.bottom, 4)
            SkeletonRows(count: 5, leading: 22, trailing: nil)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Loading the release")
    }

    private func nothing(_ missing: ReleaseStore.Missing) -> some View {
        let text = switch missing {
        case .github: "GitHub is not connected"
        case .repository: "No project follows a repository yet"
        case .staging: "This repository has no staging branch to release from"
        }
        return HStack(spacing: 12) {
            QuietEmpty(symbol: "shippingbox", text: text)
            Spacer(minLength: 12)
            if missing == .github { Button("Open Settings") { openSettings() }.buttonStyle(SecondaryButton()) }
        }
        .padding(.trailing, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Soot.surface, in: RoundedRectangle(cornerRadius: 14))
        .padding(.top, 24)
    }

    /// The first read failed: nothing to keep on screen, so the reason and a way to try again.
    private var unread: some View {
        HStack(spacing: 12) {
            QuietEmpty(symbol: "wifi.exclamationmark", text: "GitHub could not be read")
            Spacer(minLength: 12)
            Button("Try again") { Task { await store.refreshFeed(app, force: true) } }.buttonStyle(SecondaryButton())
        }
        .padding(.trailing, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Soot.surface, in: RoundedRectangle(cornerRadius: 14))
        .padding(.top, 24)
    }

    // MARK: Data

    /// On opening, then every minute while the screen is in front: the feed within its budget,
    /// and the active projects' issues when they are older than five minutes (the list the
    /// project page holds). Made-up data (Canary, a capture scene) reads nothing.
    private func keepCurrent() async {
        await store.refreshFeed(app)
        stage()
        guard !ReleaseDemo.isOn else { return }
        for project in app.activeProjects {
            if let linear = project.linear?.id { _ = try? await issues.load(project: linear, maxAge: 300, app: app) }
        }
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 60_000_000_000)
            guard !Task.isCancelled else { return }
            if NSApp.isActive { await store.refreshFeed(app) }
        }
    }

    /// Capture runs: DEVER_SNAPSHOT_RELEASES_SHOW=tickets opens a project's tickets, `board` unfolds what is on board, `ask` opens
    /// the message drafted for the first project without its go, `search` looks a ticket up.
    private func stage() {
        guard Snapshotter.directory != nil, let feed = store.feed,
              let show = ProcessInfo.processInfo.environment["DEVER_SNAPSHOT_RELEASES_SHOW"] else { return }
        let board = ReleaseBoard.board(feed: feed, projects: followed, step: ReleaseCycle.moment(at: ReleaseDemo.now ?? Date()).step)
        switch show {
        case "tickets": picked = board.noGo.first?.project.linear.flatMap { id in board.groups(.project).first { $0.project?.linear?.id == id.id }?.id }
        case "board": showsBoard = true
        case "ask": asking = board.noGo.first
        case "search": showsShipped = true; search = "PAY-2003"
        default: break
        }
    }

    private func classify(_ pull: ReleaseBoard.Pull, _ kind: ReleaseBoard.Kind) {
        labelled.insert(pull.number)
        Task {
            do {
                try await store.classify(pull.number, as: kind, app: app)
            } catch {
                say("#\(pull.number) was not labelled: \(error.localizedDescription). Pick again to retry.", failed: true)
            }
        }
    }

    /// One line under the path, read out, gone after a few seconds (longer for a failure).
    private func say(_ text: String, failed: Bool = false) {
        noteTask?.cancel()
        Motion.run(Motion.ui, fade: true) { note = (text, failed) }
        AccessibilityNotification.Announcement(text).post()
        noteTask = Task {
            try? await Task.sleep(nanoseconds: failed ? 8_000_000_000 : 3_000_000_000)
            if !Task.isCancelled { Motion.run(Motion.ui, fade: true) { note = nil } }
        }
    }
}

/// The ask for a go, drafted for the project's channel: the user reads it, changes it, and sends
/// it. Nothing is posted before "Send"; Canary posts nothing at all.
private struct GoAskSheet: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss
    let ask: ReleaseBoard.NoGo
    let release: String
    let sent: (String) -> Void
    @State private var text = ""
    @State private var working = false
    @State private var problem: String?

    private var channel: String { ask.project.slack?.name ?? "" }

    var body: some View {
        SheetScaffold(width: 520) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Ask for the go").font(.system(size: 22, weight: .semibold)).tracking(-0.4).foregroundStyle(Soot.ink)
                    .accessibilityAddTraits(.isHeader)
                Text(verbatim: "\(ask.project.name) · #\(channel), as you").font(.system(size: 14)).foregroundStyle(Soot.muted).lineLimit(1)
            }
        } content: {
            VStack(alignment: .leading, spacing: 8) {
                TextEditor(text: $text)
                    .font(.system(size: 13)).foregroundStyle(Soot.ink)
                    .scrollContentBackground(.hidden)
                    .padding(8)
                    .frame(height: 168)
                    .background(Soot.surface, in: RoundedRectangle(cornerRadius: Soot.radius))
                    .overlay(RoundedRectangle(cornerRadius: Soot.radius).strokeBorder(Soot.edge))
                    .accessibilityLabel("Message to post in #\(channel)")
                    .disabled(working)
                if let problem { ErrorLabel("Not posted: \(problem)") }
            }
        } footer: {
            HStack(spacing: 12) {
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(SecondaryButton(size: .sheet)).keyboardShortcut(.cancelAction)
                Button(working ? "Sending…" : "Send in #\(channel)") { send() }
                    .buttonStyle(PrimaryButton(size: .sheet))
                    .keyboardShortcut(.defaultAction)
                    .disabled(working || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .onAppear { if text.isEmpty { text = ReleaseBoard.goAsk(ask, release: release) } }
    }

    private func send() {
        guard let slack = ask.project.slack else { return }
        let message = text.trimmingCharacters(in: .whitespacesAndNewlines)
        working = true
        problem = nil
        Task {
            defer { working = false }
            do {
                if !ReleaseDemo.isOn { try await app.withSlack { try await $0.post(slack.id, text: message) } }
                sent(slack.name)
                dismiss()
            } catch {
                problem = error.localizedDescription
            }
        }
    }
}
