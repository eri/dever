import Foundation

// The Releases screen, worked out: where the weekly release stands (from the calendar), what is on
// staging and not yet in production (pull requests matched to the Linear issues Dever already
// holds), what QA covered (a tag on staging), what needs someone, and what shipped lately.
// Pure functions of what `ReleaseStore` and `IssueStore` hold; nothing here fetches.

// MARK: - Cycle

/// The weekly release cycle, read off the calendar: open until the freeze, frozen until QA
/// starts, QA until its deadline, the go, then production day.
enum ReleaseCycle {
    enum Step: Int, CaseIterable, Comparable {
        case open, frozen, qa, go, production
        static func < (a: Step, b: Step) -> Bool { a.rawValue < b.rawValue }

        var name: String {
            switch self {
            case .open: "Open"
            case .frozen: "Frozen"
            case .qa: "QA"
            case .go: "Go"
            case .production: "Production"
            }
        }
    }

    /// A weekday (1 Sunday … 7 Saturday) and a time of that day.
    struct Point: Equatable {
        var weekday: Int
        var hour = 0
        var minute = 0
    }

    /// The team's week: freeze Friday 12:00, QA Monday to Tuesday 17:00, production Wednesday.
    struct Rules: Equatable {
        var freeze = Point(weekday: 6, hour: 12)
        var qaStart = Point(weekday: 2)
        var qaEnd = Point(weekday: 3, hour: 17)
        var productionWeekday = 4
        static let weekly = Rules()
    }

    /// The cycle of the next production day, as seen at one instant.
    struct Moment: Equatable {
        var step: Step
        /// The start of production day.
        var production: Date
        var freeze: Date
        var qaStart: Date
        var qaEnd: Date

        /// When the current step gives way to the next one.
        var ends: Date {
            switch step {
            case .open: freeze
            case .frozen: qaStart
            case .qa: qaEnd
            case .go: production
            case .production: production.addingTimeInterval(86_400)
            }
        }
    }

    static func moment(at now: Date, calendar: Calendar = .current, rules: Rules = .weekly) -> Moment {
        let today = calendar.startOfDay(for: now)
        let ahead = (rules.productionWeekday - calendar.component(.weekday, from: today) + 7) % 7
        let production = calendar.date(byAdding: .day, value: ahead, to: today) ?? today
        func before(_ point: Point) -> Date {
            // A point on production's own weekday belongs to the week before.
            let back = (rules.productionWeekday - point.weekday + 7) % 7
            let day = calendar.date(byAdding: .day, value: -(back == 0 ? 7 : back), to: production) ?? production
            return calendar.date(bySettingHour: point.hour, minute: point.minute, second: 0, of: day) ?? day
        }
        let freeze = before(rules.freeze), qaStart = before(rules.qaStart), qaEnd = before(rules.qaEnd)
        let step: Step = now < freeze ? .open : now < qaStart ? .frozen : now < qaEnd ? .qa : now < production ? .go : .production
        return Moment(step: step, production: production, freeze: freeze, qaStart: qaStart, qaEnd: qaEnd)
    }

    private static func format(_ date: Date, _ pattern: String, _ calendar: Calendar) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = pattern
        return formatter.string(from: date)
    }

    /// "Wed 9 Dec".
    static func day(_ date: Date, calendar: Calendar = .current) -> String { format(date, "EEE d MMM", calendar) }
    /// "Fri 12:00", or "Mon" for the start of a day.
    static func point(_ date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return format(date, parts.hour == 0 && parts.minute == 0 ? "EEE" : "EEE HH:mm", calendar)
    }

    /// "3 days left", "31 h left", "20 min left": hours under two days, so a deadline tomorrow
    /// is never said to be two days away.
    static func left(_ seconds: TimeInterval) -> String {
        let s = max(0, seconds)
        if s < 3600 { return "\(max(1, Int((s / 60).rounded(.up)))) min left" }
        if s < 2 * 86_400 { return "\(Int((s / 3600).rounded(.down))) h left" }
        return "\(Int((s / 86_400).rounded(.down))) days left"
    }

    /// "Release of Wed 9 Dec".
    static func title(_ moment: Moment, calendar: Calendar = .current) -> String {
        "Release of \(day(moment.production, calendar: calendar))"
    }

    /// The one line under the title: the step's deadline and what is left of it.
    static func line(_ moment: Moment, at now: Date, calendar: Calendar = .current) -> String {
        let left = left(moment.ends.timeIntervalSince(now))
        switch moment.step {
        case .open: return "Open until \(point(moment.freeze, calendar: calendar)) · \(left)"
        case .frozen: return "Frozen · QA starts \(point(moment.qaStart, calendar: calendar))"
        case .qa: return "QA until \(point(moment.qaEnd, calendar: calendar)) · \(left)"
        case .go: return "Waiting for the go · production \(point(moment.production, calendar: calendar))"
        case .production: return "Production today"
        }
    }

    /// A segment of the track: "Open", "Frozen · Fri 12:00", "QA", "Go", "Production · Wed".
    static func label(_ step: Step, _ moment: Moment, calendar: Calendar = .current) -> String {
        switch step {
        case .frozen: "\(step.name) · \(point(moment.freeze, calendar: calendar))"
        case .production: "\(step.name) · \(point(moment.production, calendar: calendar))"
        default: step.name
        }
    }
}

// MARK: - Board

enum ReleaseBoard {
    /// What QA tested is a tag on staging whose name starts with this.
    static let qaTagPrefix = "qa-"
    /// Linear states that say QA validated the ticket; a completed state does too.
    static let testedStates: Set<String> = ["waiting to be published", "in production"]
    /// How many production releases the screen lists.
    static let shippedCount = 5

    /// What a merge that landed after the QA tag is: written as a label on its pull request.
    enum Kind: String, CaseIterable, Identifiable {
        case fix, hotfix, toCheck
        var id: String { rawValue }
        var title: String {
            switch self {
            case .fix: "Fix"
            case .hotfix: "Hotfix"
            case .toCheck: "To check"
            }
        }
        /// The GitHub label.
        var label: String {
            switch self {
            case .fix: "release-fix"
            case .hotfix: "release-hotfix"
            case .toCheck: "release-to-check"
            }
        }

        static func of(_ labels: [String]) -> Kind? {
            let lower = Set(labels.map { $0.lowercased() })
            return allCases.first { lower.contains($0.label) }
        }

        /// The labels once the pull request is classified: the other kinds' labels leave.
        func applied(to labels: [String]) -> [String] {
            let kinds = Set(Kind.allCases.map(\.label))
            return labels.filter { !kinds.contains($0.lowercased()) } + [label]
        }
    }

    struct Pull: Equatable, Identifiable {
        var number: Int
        var title: String
        var url: URL
        /// The head branch.
        var branch: String
        var author: String
        var mergedAt: Date
        var mergeCommit: String?
        var labels: [String] = []
        var id: Int { number }
        var kind: Kind? { Kind.of(labels) }
    }

    struct Tag: Equatable {
        var name: String
        /// The tagged commit and its date.
        var sha: String
        var date: Date

        /// A tag QA put by hand; otherwise the last staging build (a prerelease), which stands
        /// in for it where a team tags nothing.
        var isQA: Bool { name.hasPrefix(ReleaseBoard.qaTagPrefix) }
        /// How a merge that came after it is said: "2 merges after the QA tag".
        var words: String { isQA ? "the QA tag" : "the last staging build" }
    }

    struct Version: Equatable {
        var name: String
        var date: Date
    }

    struct OpenRelease: Equatable {
        var number: Int
        var url: URL
    }

    /// The small things a poll reads first: when none of them moved, nothing else is read.
    struct Heads: Equatable {
        var staging: String?
        var production: String?
        /// The QA tags, the latest first; where there is none, the last staging build.
        var tags: [Tag] = []
        var openRelease: OpenRelease?
        /// The latest commits production has and staging does not. The merge commit of a release
        /// stays among them for good, so a count says nothing: a hotfix is off staging while its
        /// own merge commit is in here.
        var productionOnly: [String] = []
    }

    /// What `ReleaseStore` holds of a repository for this screen.
    struct Feed: Equatable {
        var repository: String
        var stagingBranch: String
        var productionBranch: String
        var heads = Heads()
        /// Pull requests merged into staging, as far back as the listed releases need.
        var staged: [Pull] = []
        /// Pull requests merged into production: releases (from staging) and hotfixes.
        var shipped: [Pull] = []
        var versions: [Version] = []

        var releaseURL: URL? {
            heads.openRelease?.url ?? URL(string: "https://github.com/\(repository)/compare/\(productionBranch)...\(stagingBranch)?expand=1")
        }
        var backMergeURL: URL? {
            URL(string: "https://github.com/\(repository)/compare/\(stagingBranch)...\(productionBranch)?expand=1")
        }

        /// A newer read laid over what is held: by number, the newer copy wins.
        mutating func merge(staged newer: [Pull], shipped newerShipped: [Pull] = [], versions newerVersions: [Version] = []) {
            func laid<T>(_ old: [T], _ new: [T], key: (T) -> AnyHashable, date: (T) -> Date) -> [T] {
                var byKey: [AnyHashable: T] = [:]
                for item in old + new { byKey[key(item)] = item }
                return byKey.values.sorted { date($0) > date($1) }
            }
            staged = laid(staged, newer, key: { $0.number }, date: \.mergedAt)
            shipped = laid(shipped, newerShipped, key: { $0.number }, date: \.mergedAt)
            versions = laid(versions, newerVersions, key: { $0.name }, date: \.date)
        }

        /// How far back the staging merges must reach for the listed releases to know their
        /// content: the release before the oldest one listed. Nil when history is that short.
        var historyBound: Date? {
            let listed = shipped.sorted { $0.mergedAt > $1.mergedAt }.prefix(ReleaseBoard.shippedCount)
            guard let oldest = listed.last?.mergedAt else { return nil }
            return shipped.filter { $0.branch == stagingBranch && $0.mergedAt < oldest }.map(\.mergedAt).max()
        }
    }

    /// A ticket on board: a Linear issue Dever holds, or an identifier it only read off a pull request.
    struct Ticket: Equatable, Identifiable {
        var identifier: String
        var issue: LinearIssue?
        var project: Project?
        var pulls: [Pull] = []
        /// One of its pull requests landed after the QA tag.
        var afterTag = false
        var id: String { identifier }

        var title: String { issue?.title ?? pulls.first.map { PullTitle.split($0.title).title } ?? identifier }
        /// The Linear team's key: "APP" of "APP-311".
        var squad: String { identifier.split(separator: "-").first.map { $0.uppercased() } ?? identifier }
        /// QA validated it, by its Linear state, and nothing of it landed since the tag.
        var tested: Bool { !afterTag && (issue.map { ReleaseBoard.isTested($0.state) } ?? false) }
    }

    static func isTested(_ state: LinearIssue.State) -> Bool {
        state.type == "completed" || testedStates.contains(state.name.lowercased())
    }

    enum Grouping: String, CaseIterable, Identifiable {
        case project, squad, state
        var id: String { rawValue }
        var title: String {
            switch self {
            case .project: "Project"
            case .squad: "Squad"
            case .state: "Test state"
            }
        }
    }

    struct Group: Equatable, Identifiable {
        enum Standing: Equatable { case go, progress(tested: Int, total: Int), none }
        var id: String
        var title: String
        var project: Project?
        var tickets: [Ticket] = []
        /// Pull requests without a ticket ("No ticket" only).
        var pulls: [Pull] = []
        /// Whether the row says how far QA is: project and squad rows do.
        var measured = true

        /// Only tickets whose state Dever knows count.
        var total: Int { tickets.filter { $0.issue != nil }.count }
        var tested: Int { tickets.filter(\.tested).count }
        var standing: Standing {
            guard measured, total > 0 else { return .none }
            return tested == total ? .go : .progress(tested: tested, total: total)
        }
        /// "9 tickets", "18 pull requests".
        var count: String {
            tickets.isEmpty ? "\(pulls.count) pull \(pulls.count == 1 ? "request" : "requests")"
                            : "\(tickets.count) \(tickets.count == 1 ? "ticket" : "tickets")"
        }
    }

    /// A project QA has not finished; with a channel, its go can be asked there.
    struct NoGo: Equatable, Identifiable {
        var project: Project
        var tested: Int
        var total: Int
        /// The tickets still to test.
        var waiting: [Ticket]
        var id: UUID { project.id }
    }

    /// A production release, or a hotfix, and what it carried.
    struct Shipped: Equatable, Identifiable {
        var pull: Pull
        var version: String?
        var hotfix: Bool
        var tickets: [Ticket] = []
        var pullCount = 0
        var id: Int { pull.number }
        var projects: [String] {
            var seen = Set<String>()
            return tickets.compactMap { $0.project?.name }.filter { seen.insert($0).inserted }
        }

        /// "6 projects · 41 tickets"; a release whose content is older than what is held says nothing.
        var summary: String? {
            guard !tickets.isEmpty || pullCount > 0 else { return nil }
            var parts: [String] = []
            if !projects.isEmpty { parts.append("\(projects.count) \(projects.count == 1 ? "project" : "projects")") }
            parts.append(tickets.isEmpty ? "\(pullCount) pull \(pullCount == 1 ? "request" : "requests")"
                                         : "\(tickets.count) \(tickets.count == 1 ? "ticket" : "tickets")")
            return parts.joined(separator: " · ")
        }

        /// What of this release matches a search: a ticket ("APP-311 Export a report"), a project, the version.
        func match(_ query: String) -> String? {
            let q = query.trimmingCharacters(in: .whitespaces).lowercased()
            guard !q.isEmpty else { return nil }
            if let ticket = tickets.first(where: { $0.identifier.lowercased().contains(q) || $0.title.lowercased().contains(q) }) {
                return "\(ticket.identifier) \(ticket.title)"
            }
            if let project = projects.first(where: { $0.lowercased().contains(q) }) { return project }
            if let version, version.lowercased().contains(q) { return version }
            return nil
        }
    }

    struct Board: Equatable {
        /// The last time staging went to production.
        var lastRelease: Date?
        /// The QA tag of this cycle; nil while QA tagged nothing since the last release.
        var tag: Tag?
        /// Everything merged into staging since the last release.
        var onBoard: [Pull] = []
        /// What landed after the QA tag, the oldest first.
        var afterTag: [Pull] = []
        var tickets: [Ticket] = []
        var ticketless: [Pull] = []
        var noGo: [NoGo] = []
        /// Hotfixes merged into production that staging does not have.
        /// The Test state group of what merged after the tag.
        var lateTitle: String { "After \(tag?.words ?? "the QA tag")" }
        var hotfixesOff: [Pull] = []
        var shipped: [Shipped] = []

        /// The late merges nobody said the kind of yet.
        var lateToClassify: [Pull] { afterTag.filter { $0.kind == nil } }
        /// Those, and the ones labelled a moment ago on this screen (`kept`), so a wrong pick can be changed.
        func late(keeping kept: Set<Int>) -> [Pull] { afterTag.filter { $0.kind == nil || kept.contains($0.number) } }
        var needsSomeone: Bool { !lateToClassify.isEmpty || !noGo.isEmpty || !hotfixesOff.isEmpty }

        func groups(_ grouping: Grouping) -> [Group] {
            let outside = tickets.filter { $0.project == nil }
            let none = ticketless.isEmpty ? [] : [Group(id: "none", title: "No ticket", pulls: ticketless, measured: false)]
            func bySize(_ a: Group, _ b: Group) -> Bool {
                a.tickets.count == b.tickets.count ? a.title < b.title : a.tickets.count > b.tickets.count
            }
            switch grouping {
            case .project:
                var groups: [UUID: Group] = [:]
                for ticket in tickets {
                    guard let project = ticket.project else { continue }
                    groups[project.id, default: Group(id: project.id.uuidString, title: project.name, project: project)].tickets.append(ticket)
                }
                let rest = outside.isEmpty ? [] : [Group(id: "outside", title: "Outside a project", tickets: outside, measured: false)]
                return groups.values.sorted(by: bySize) + rest + none
            case .squad:
                var groups: [String: Group] = [:]
                for ticket in tickets {
                    groups[ticket.squad, default: Group(id: "squad-\(ticket.squad)", title: ticket.squad)].tickets.append(ticket)
                }
                return groups.values.sorted(by: bySize) + none
            case .state:
                let known = tickets.filter { $0.project != nil }
                let parts: [(String, String, [Ticket])] = [
                    ("late", lateTitle, known.filter(\.afterTag)),
                    ("totest", "To test", known.filter { !$0.afterTag && !$0.tested }),
                    ("tested", "Tested", known.filter(\.tested)),
                    ("outside", "Outside a project", outside),
                ]
                return parts.filter { !$0.2.isEmpty }.map { Group(id: $0.0, title: $0.1, tickets: $0.2, measured: false) } + none
            }
        }

        /// The releases a search finds, with what matched; every listed one when the query is empty.
        func search(_ query: String) -> [(release: Shipped, match: String?)] {
            guard !query.trimmingCharacters(in: .whitespaces).isEmpty else {
                return shipped.prefix(ReleaseBoard.shippedCount).map { ($0, nil) }
            }
            return shipped.compactMap { release in release.match(query).map { (release, $0) } }
        }
    }

    // MARK: Derivation

    /// - Parameters:
    ///   - projects: the followed projects, in their order, each with the issues `IssueStore` holds.
    ///   - step: where the cycle stands; a project is asked for its go from QA on.
    static func board(feed: Feed, projects: [(project: Project, issues: [LinearIssue])], step: ReleaseCycle.Step) -> Board {
        let resolver = Resolver(projects)
        var board = Board()
        let releases = feed.shipped.filter { $0.branch == feed.stagingBranch }.sorted { $0.mergedAt > $1.mergedAt }
        board.lastRelease = releases.first?.mergedAt
        // A back-merge of production into staging brings nothing new on board.
        let staged = feed.staged.filter { $0.branch != feed.productionBranch }.sorted { $0.mergedAt > $1.mergedAt }
        board.onBoard = staged.filter { pull in board.lastRelease.map { pull.mergedAt > $0 } ?? true }

        // The QA tag counts for this cycle only; a merge is covered up to the tagged commit.
        if let tag = feed.heads.tags.max(by: { $0.date < $1.date }), board.lastRelease.map({ tag.date > $0 }) ?? true {
            board.tag = tag
            let cutoff = feed.staged.first { $0.mergeCommit == tag.sha }?.mergedAt ?? tag.date
            board.afterTag = board.onBoard.filter { $0.mergedAt > cutoff }.sorted { $0.mergedAt < $1.mergedAt }
        }
        let late = Set(board.afterTag.map(\.number))
        (board.tickets, board.ticketless) = resolver.tickets(board.onBoard, late: late)

        if step >= .qa {
            board.noGo = board.groups(.project).compactMap { group -> NoGo? in
                guard let project = group.project,
                      case .progress(let tested, let total) = group.standing else { return nil }
                return NoGo(project: project, tested: tested, total: total, waiting: group.tickets.filter { $0.issue != nil && !$0.tested })
            }
            // Those with a channel to ask in first, then the closest to its go; the screen shows a few.
            .sorted { ($0.project.slack == nil ? 1 : 0, $0.total - $0.tested, $0.project.name) < ($1.project.slack == nil ? 1 : 0, $1.total - $1.tested, $1.project.name) }
        }

        // A hotfix is off staging while staging does not have its merge commit.
        let productionOnly = Set(feed.heads.productionOnly)
        board.hotfixesOff = feed.shipped.filter { pull in
            pull.branch != feed.stagingBranch && pull.mergeCommit.map(productionOnly.contains) == true
        }

        let production = feed.shipped.sorted { $0.mergedAt > $1.mergedAt }
        let versions = feed.versions.sorted { $0.date < $1.date }
        board.shipped = production.enumerated().map { index, pull in
            let hotfix = pull.branch != feed.stagingBranch
            // The version published once this merge was out, before the next one.
            let next = index > 0 ? production[index - 1].mergedAt : Date.distantFuture
            let version = versions.first { $0.date >= pull.mergedAt.addingTimeInterval(-60) && $0.date < next }?.name
            var content: [Pull] = []
            if hotfix {
                content = [pull]
            } else if let before = releases.first(where: { $0.mergedAt < pull.mergedAt })?.mergedAt {
                content = staged.filter { $0.mergedAt > before && $0.mergedAt <= pull.mergedAt }
            }
            return Shipped(pull: pull, version: version, hotfix: hotfix, tickets: resolver.tickets(content, late: []).tickets,
                           pullCount: content.count)
        }
        return board
    }

    /// Ties a pull request to its ticket: an issue Dever holds (by the link Linear attached, the
    /// issue's branch, or its identifier in the branch or the title), else an identifier that
    /// reads like a ticket of a known team or is written in capitals in the title.
    struct Resolver {
        private var byIdentifier: [String: (LinearIssue, Project)] = [:]
        private var byBranch: [String: (LinearIssue, Project)] = [:]
        private var byURL: [String: (LinearIssue, Project)] = [:]
        private var keys = Set<String>()

        init(_ projects: [(project: Project, issues: [LinearIssue])]) {
            for (project, issues) in projects {
                for issue in issues {
                    let id = issue.identifier.lowercased()
                    if byIdentifier[id] == nil { byIdentifier[id] = (issue, project) }
                    if let key = id.split(separator: "-").first { keys.insert(String(key)) }
                    if let branch = issue.branchName?.lowercased(), !branch.isEmpty, byBranch[branch] == nil { byBranch[branch] = (issue, project) }
                    for node in issue.attachments?.nodes ?? [] {
                        let url = ProjectPullRequests.normalized(node.url)
                        if byURL[url] == nil { byURL[url] = (issue, project) }
                    }
                }
            }
        }

        private static let capitals = try! NSRegularExpression(pattern: #"\b[A-Z][A-Z0-9]+-[0-9]+\b"#)

        func ticket(of pull: Pull) -> (identifier: String, issue: LinearIssue?, project: Project?)? {
            if let (issue, project) = byURL[ProjectPullRequests.normalized(pull.url.absoluteString)] ?? byBranch[pull.branch.lowercased()] {
                return (issue.identifier, issue, project)
            }
            let tokens = ProjectPullRequests.identifierTokens(in: pull.branch + " " + pull.title)
            for token in tokens { if let (issue, project) = byIdentifier[token] { return (issue.identifier, issue, project) } }
            if let token = tokens.first(where: { keys.contains(String($0.split(separator: "-").first ?? "")) }) { return (token.uppercased(), nil, nil) }
            let range = NSRange(pull.title.startIndex..., in: pull.title)
            if let hit = Self.capitals.firstMatch(in: pull.title, range: range), let r = Range(hit.range, in: pull.title) {
                return (String(pull.title[r]), nil, nil)
            }
            return nil
        }

        /// The tickets of `pulls`, each once, and the pull requests that name none.
        func tickets(_ pulls: [Pull], late: Set<Int>) -> (tickets: [Ticket], ticketless: [Pull]) {
            var order: [String] = []
            var tickets: [String: Ticket] = [:]
            var ticketless: [Pull] = []
            for pull in pulls {
                guard let hit = ticket(of: pull) else { ticketless.append(pull); continue }
                if tickets[hit.identifier] == nil {
                    order.append(hit.identifier)
                    tickets[hit.identifier] = Ticket(identifier: hit.identifier, issue: hit.issue, project: hit.project)
                }
                tickets[hit.identifier]?.pulls.append(pull)
                if late.contains(pull.number) { tickets[hit.identifier]?.afterTag = true }
            }
            // By identifier, numbers in their order: a list that does not move as merges land.
            order.sort { $0.localizedStandardCompare($1) == .orderedAscending }
            return (order.compactMap { tickets[$0] }, ticketless)
        }
    }

    // MARK: Words

    /// "Tested up to" is said with the tag; this is the muted half of the band.
    static func coverage(_ board: Board) -> String {
        guard board.tag != nil else { return board.onBoard.isEmpty ? "Nothing on staging yet" : "\(pulls(board.onBoard.count)) on staging" }
        return board.afterTag.isEmpty ? "Nothing merged since" : "\(pulls(board.afterTag.count)) merged since · not tested"
    }

    static func pulls(_ count: Int) -> String { "\(count) pull \(count == 1 ? "request" : "requests")" }

    /// The message Dever drafts for a project's channel; the user reads it, changes it, and sends it.
    static func goAsk(_ ask: NoGo, release: String) -> String {
        var lines = ["\(release): can we have the go for \(ask.project.name)? \(ask.tested) of \(ask.total) tickets are tested. Still to test:"]
        lines += ask.waiting.prefix(8).map { "• \($0.identifier) \($0.title)" }
        if ask.waiting.count > 8 { lines.append("and \(ask.waiting.count - 8) more") }
        return lines.joined(separator: "\n")
    }
}
