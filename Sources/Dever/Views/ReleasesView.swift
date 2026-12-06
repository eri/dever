import SwiftUI

/// Where the weekly release stands, for the whole team, in one column: the cycle and the next
/// production date, what QA covered, the few things that need someone, what is on board, and
/// what shipped lately. Counts first; the tickets of a row are behind a click.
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
    @State private var showsAllNoGo = false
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
                    head(moment, now: now, clock: context.date)
                    track(moment).padding(.top, 20)
                    if let feed = store.feed {
                        let board = ReleaseBoard.board(feed: feed, projects: followed, step: moment.step)
                        band(feed, board).padding(.top, 24)
                        if board.needsSomeone { needs(feed, board, moment) }
                        if let note {
                            Text(note.text).font(.system(size: 12)).foregroundStyle(note.failed ? Theme.negative : Soot.muted)
                                .fixedSize(horizontal: false, vertical: true).padding(.top, 10).transition(.opacity)
                        }
                        onBoard(board)
                        if !board.shipped.isEmpty { shipped(board) }
                    } else if let missing = store.feedMissing {
                        nothing(missing)
                    } else if store.feedFailed {
                        unread
                    } else {
                        loading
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

    // MARK: Head

    private func head(_ moment: ReleaseCycle.Moment, now: Date, clock: Date) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 16) {
                Text(ReleaseCycle.title(moment)).font(.system(size: 28, weight: .semibold)).tracking(-0.8).foregroundStyle(Soot.ink)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 16)
                freshness(clock)
            }
            Text(ReleaseCycle.line(moment, at: now)).font(.system(size: 14)).foregroundStyle(Soot.muted).monospacedDigit()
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

    /// The five steps of the week: the ones behind filled, the current one in lime with its name
    /// in full ink, the ones ahead neutral.
    private func track(_ moment: ReleaseCycle.Moment) -> some View {
        HStack(alignment: .top, spacing: 6) {
            ForEach(ReleaseCycle.Step.allCases, id: \.self) { step in
                let current = step == moment.step
                VStack(alignment: .leading, spacing: 8) {
                    Capsule().fill(current ? Soot.lime : Soot.ink.opacity(step < moment.step ? 0.45 : 0.12)).frame(height: 4)
                    Text(ReleaseCycle.label(step, moment)).font(.system(size: 12, weight: current ? .semibold : .regular))
                        .foregroundStyle(current ? Soot.ink : Soot.muted).monospacedDigit().lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .motion(Motion.ui, fade: true, value: moment.step)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Release cycle")
        .accessibilityValue("\(moment.step.name), step \(moment.step.rawValue + 1) of \(ReleaseCycle.Step.allCases.count)")
    }

    // MARK: QA

    /// What QA covered, and the page's one action: the release pull request.
    private func band(_ feed: ReleaseBoard.Feed, _ board: ReleaseBoard.Board) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "tag").font(.system(size: 13, weight: .semibold)).foregroundStyle(Soot.muted).frame(width: 18)
                .accessibilityHidden(true)
            if let tag = board.tag {
                Text("Tested up to").font(.system(size: 14)).foregroundStyle(Soot.ink)
                IDPill(text: tag.name).fixedSize()
            } else {
                Text("Not tested yet").font(.system(size: 14)).foregroundStyle(Soot.ink)
            }
            Text(ReleaseBoard.coverage(board)).font(.system(size: 13)).foregroundStyle(Soot.muted).monospacedDigit().lineLimit(1)
            Spacer(minLength: 12)
            if let url = feed.releaseURL {
                Link(destination: url) {
                    HStack(spacing: 5) {
                        Text(feed.heads.openRelease == nil ? "Create release request" : "Open release request")
                        Image(systemName: "arrow.up.right").font(.system(size: 11, weight: .bold)).accessibilityHidden(true)
                    }
                }
                .buttonStyle(PrimaryButton())
                .accessibilityHint("Opens GitHub")
            }
        }
        .padding(.leading, 14).padding(.trailing, 12).padding(.vertical, 12)
        .background(Soot.surface, in: RoundedRectangle(cornerRadius: 14))
    }

    // MARK: Needs you

    private func needs(_ feed: ReleaseBoard.Feed, _ board: ReleaseBoard.Board, _ moment: ReleaseCycle.Moment) -> some View {
        let late = board.late(keeping: labelled)
        let short = board.noGo
        return VStack(alignment: .leading, spacing: 10) {
            title("Needs you")
            VStack(spacing: 0) {
                if !late.isEmpty {
                    need("arrow.triangle.merge", Text("\(late.count) \(late.count == 1 ? "merge" : "merges") after \(board.tag?.words ?? "the QA tag")")) { EmptyView() }
                    ForEach(showsAllLate ? late : Array(late.prefix(3))) { pull in lateLine(pull) }
                    if late.count > 3 { more(late.count, $showsAllLate) }
                }
                if let only = short.first, short.count == 1 {
                    if !late.isEmpty { hairline }
                    need("checkmark.seal", Text(only.project.name).fontWeight(.medium) + Text(" has no go yet")) { askButton(only) }
                } else if !short.isEmpty {
                    if !late.isEmpty { hairline }
                    need("checkmark.seal", Text("\(short.count) projects have no go yet")) { EmptyView() }
                    ForEach(showsAllNoGo ? short : Array(short.prefix(2))) { ask in noGoLine(ask) }
                    if short.count > 2 { more(short.count, $showsAllNoGo) }
                }
                if !board.hotfixesOff.isEmpty, let url = feed.backMergeURL {
                    if !late.isEmpty || !short.isEmpty { hairline }
                    let count = board.hotfixesOff.count
                    need("arrow.uturn.left", Text("\(count) \(count == 1 ? "hotfix" : "hotfixes") on production \(count == 1 ? "is" : "are") not on staging")) {
                        ExternalLink("Open back-merge", destination: url, lift: Soot.ground)
                    }
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 4)
            .background(Soot.surface, in: RoundedRectangle(cornerRadius: 14))
            .dissolveWhenReduced(value: [late.count, short.count, showsAllLate ? 1 : 0, showsAllNoGo ? 1 : 0])
        }
        .padding(.top, 28)
    }

    private func more(_ count: Int, _ expanded: Binding<Bool>) -> some View {
        ShowAllButton(count: count, expanded: expanded)
            .frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 18).padding(.bottom, 6)
    }

    /// The message is drafted for the project's channel; without a channel there is nowhere to ask.
    @ViewBuilder private func askButton(_ ask: ReleaseBoard.NoGo) -> some View {
        if ask.project.slack != nil {
            Button("Draft the ask in Slack") { asking = ask }
                .buttonStyle(TertiaryButton(tint: .lime, lift: Soot.ground))
                .accessibilityHint("Opens the message for you to read before it is sent")
        }
    }

    /// A project short of its go, under the count of them.
    private func noGoLine(_ ask: ReleaseBoard.NoGo) -> some View {
        HStack(spacing: 10) {
            Text(verbatim: ask.project.name).font(.system(size: 13, weight: .medium)).foregroundStyle(Soot.ink).lineLimit(1)
            Text("\(ask.tested) of \(ask.total) tested").font(.system(size: 12)).foregroundStyle(Soot.muted).monospacedDigit().lineLimit(1)
            Spacer(minLength: 12)
            askButton(ask).padding(.trailing, -8)
        }
        .padding(.leading, 30)
        .frame(minHeight: 40)
    }

    private var hairline: some View { Rectangle().fill(Soot.line).frame(height: 1).padding(.leading, 30) }

    /// One thing that needs someone: a glyph, a sentence, an action.
    private func need<Action: View>(_ symbol: String, _ sentence: Text, @ViewBuilder action: () -> Action) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).font(.system(size: 13, weight: .semibold)).foregroundStyle(Soot.muted).frame(width: 18)
                .accessibilityHidden(true)
            sentence.font(.system(size: 14)).foregroundStyle(Soot.ink).monospacedDigit().lineLimit(1)
            Spacer(minLength: 12)
            action().padding(.trailing, -8)
        }
        .frame(minHeight: 44)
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
            .accessibilityLabel("Pull request \(pull.number), \(name)")
            .accessibilityHint("Opens GitHub")
            Spacer(minLength: 12)
            SegmentPicker(label: "What pull request \(pull.number) is",
                          options: ReleaseBoard.Kind.allCases.map { (label: $0.title, value: Optional($0)) },
                          selection: Binding(get: { pull.kind }, set: { kind in if let kind { classify(pull, kind) } }),
                          width: 232)
        }
        .padding(.leading, 22)
        .frame(minHeight: 44)
    }

    // MARK: On board

    private func onBoard(_ board: ReleaseBoard.Board) -> some View {
        let groups = board.groups(grouping)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                title("On board", detail: board.onBoard.isEmpty ? nil : ReleaseBoard.pulls(board.onBoard.count))
                Spacer(minLength: 12)
                if !groups.isEmpty {
                    SegmentPicker(label: "Group by", options: ReleaseBoard.Grouping.allCases.map { (label: $0.title, value: $0.rawValue) },
                                  selection: $groupingRaw, width: 264, track: Soot.surface)
                }
            }
            if groups.isEmpty {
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
        .padding(.top, 28)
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
            .frame(width: 88, height: 4)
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
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                title("Shipped")
                Spacer(minLength: 12)
                searchField
            }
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
        .padding(.top, 28)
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

    /// No value yet: the band and the rows at their real sizes.
    private var loading: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Skeleton(width: 18, height: 14)
                Skeleton(width: 220)
                Spacer()
                Skeleton(width: 168, height: 36, radius: Soot.radius)
            }
            .padding(.leading, 14).padding(.trailing, 12).padding(.vertical, 12)
            .background(Soot.surface, in: RoundedRectangle(cornerRadius: 14))
            .padding(.top, 24)
            Skeleton(width: 180, height: 14).frame(height: 32).padding(.top, 28).padding(.bottom, 10)
            SkeletonRows(count: 5, leading: nil, trailing: 104)
                .padding(.horizontal, 14).padding(.vertical, 4)
                .background(Soot.surface, in: RoundedRectangle(cornerRadius: 14))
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
    /// project page holds). Capture runs and Canary read nothing.
    private func keepCurrent() async {
        await store.refreshFeed(app)
        stage()
        guard Snapshotter.directory == nil, !ReleaseDemo.isOn else { return }
        for project in app.activeProjects {
            if let linear = project.linear?.id { _ = try? await issues.load(project: linear, maxAge: 300, app: app) }
        }
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 60_000_000_000)
            guard !Task.isCancelled else { return }
            if NSApp.isActive { await store.refreshFeed(app) }
        }
    }

    /// Capture runs: DEVER_SNAPSHOT_RELEASES_SHOW=tickets unfolds the first group, `ask` opens
    /// the message drafted for the first project without its go, `search` looks a ticket up.
    private func stage() {
        guard Snapshotter.directory != nil, let feed = store.feed,
              let show = ProcessInfo.processInfo.environment["DEVER_SNAPSHOT_RELEASES_SHOW"] else { return }
        let board = ReleaseBoard.board(feed: feed, projects: followed, step: ReleaseCycle.moment(at: ReleaseDemo.now ?? Date()).step)
        switch show {
        case "tickets": if let first = board.groups(grouping).first { unfolded = [first.id] }
        case "ask": asking = board.noGo.first
        case "search": search = "PAY-2003"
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

    /// One line under "Needs you", read out, gone after a few seconds (longer for a failure).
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
