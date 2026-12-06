import XCTest
@testable import Dever

final class ReleaseBoardTests: XCTestCase {
    private var calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/Paris")!
        return c
    }()

    /// A moment of December 2026 (the 9th is a Wednesday), in the calendar's time zone.
    private func date(_ day: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }

    // MARK: Cycle

    func testTheStepFollowsTheWeek() {
        func step(_ day: Int, _ hour: Int, _ minute: Int = 0) -> ReleaseCycle.Step {
            ReleaseCycle.moment(at: date(day, hour, minute), calendar: calendar).step
        }
        XCTAssertEqual(step(3, 10), .open)          // Thursday
        XCTAssertEqual(step(4, 11, 59), .open)      // Friday, before the freeze
        XCTAssertEqual(step(4, 12), .frozen)
        XCTAssertEqual(step(6, 23, 59), .frozen)    // Sunday night
        XCTAssertEqual(step(7, 0), .qa)             // Monday
        XCTAssertEqual(step(8, 16, 59), .qa)
        XCTAssertEqual(step(8, 17), .go)            // Tuesday 17:00
        XCTAssertEqual(step(9, 0), .production)     // Wednesday, all day
        XCTAssertEqual(step(9, 23, 59), .production)
        XCTAssertEqual(step(10, 0), .open)          // Thursday: the next release's week
    }

    func testTheNextProductionDayAndItsWords() {
        let monday = ReleaseCycle.moment(at: date(7, 10), calendar: calendar)
        XCTAssertEqual(monday.production, date(9))
        XCTAssertEqual(monday.freeze, date(4, 12))
        XCTAssertEqual(monday.qaEnd, date(8, 17))
        XCTAssertEqual(ReleaseCycle.title(monday, calendar: calendar), "Release of Wed 9 Dec")
        XCTAssertEqual(ReleaseCycle.line(monday, at: date(7, 10), calendar: calendar), "QA until Tue 17:00 · 31 h left")
        XCTAssertEqual(ReleaseCycle.label(.frozen, monday, calendar: calendar), "Frozen · Fri 12:00")
        XCTAssertEqual(ReleaseCycle.label(.production, monday, calendar: calendar), "Production · Wed")
        XCTAssertEqual(ReleaseCycle.label(.qa, monday, calendar: calendar), "QA")

        // On production day the release is today's; the day after, next week's.
        XCTAssertEqual(ReleaseCycle.moment(at: date(9, 15), calendar: calendar).production, date(9))
        let thursday = ReleaseCycle.moment(at: date(10, 9), calendar: calendar)
        XCTAssertEqual(thursday.production, date(16))
        XCTAssertEqual(ReleaseCycle.line(thursday, at: date(10, 9), calendar: calendar), "Open until Fri 12:00 · 27 h left")
        XCTAssertEqual(ReleaseCycle.line(ReleaseCycle.moment(at: date(8, 14), calendar: calendar), at: date(8, 14), calendar: calendar),
                       "QA until Tue 17:00 · 3 h left")
        XCTAssertEqual(ReleaseCycle.left(20 * 60), "20 min left")
        XCTAssertEqual(ReleaseCycle.left(47.5 * 3600), "47 h left")
        XCTAssertEqual(ReleaseCycle.left(3 * 86_400 + 60), "3 days left")
    }

    // MARK: Board

    private func pull(_ n: Int, _ title: String, branch: String, _ at: Date, labels: [String] = [], sha: String? = nil) -> ReleaseBoard.Pull {
        .init(number: n, title: title, url: URL(string: "https://github.com/demo/app/pull/\(n)")!, branch: branch, author: "sam",
              mergedAt: at, mergeCommit: sha ?? "c\(n)", labels: labels)
    }

    private func issue(_ id: String, _ title: String = "T", state: String = "In Staging", type: String = "started",
                       branch: String? = nil, attached: String? = nil) -> LinearIssue {
        LinearIssue(id: id.lowercased(), identifier: id, title: title, url: "", updatedAt: "",
                    state: .init(id: nil, name: state, type: type, color: nil), assignee: nil, branchName: branch,
                    attachments: attached.map { Attachments(nodes: [.init(url: $0)]) }, priority: nil, dueDate: nil, labels: nil, archivedAt: nil)
    }

    private func project(_ name: String, channel: String? = nil) -> Project {
        var p = Project(name: name)
        p.slack = channel.map { .init(id: "C-\(name)", name: $0) }
        return p
    }

    /// A week: the last release on Wednesday the 2nd, a hotfix on Friday, a QA tag on Monday
    /// morning on pull request 12's merge commit, two merges after it.
    private func scene() -> (feed: ReleaseBoard.Feed, projects: [(project: Project, issues: [LinearIssue])]) {
        let web = project("Web", channel: "proj-web"), api = project("API"), docs = project("Docs", channel: "proj-docs")
        let projects: [(project: Project, issues: [LinearIssue])] = [
            (web, [issue("WEB-1", "Sign-in", state: "Waiting to be published"), issue("WEB-2", "Inbox", branch: "sam/inbox"),
                   issue("WEB-3", "Export", state: "Waiting to be published"), issue("WEB-9", "Old one", state: "In Production", type: "completed")]),
            (api, [issue("API-1", "Rate limit", state: "Done", type: "completed", attached: "https://github.com/demo/app/pull/14/"),
                   issue("API-2", "Webhooks", state: "Waiting to be published")]),
            (docs, [issue("DOC-1", "Guide")]),
        ]
        var feed = ReleaseBoard.Feed(repository: "demo/app", stagingBranch: "staging", productionBranch: "main")
        feed.shipped = [
            pull(50, "Release", branch: "staging", date(2, 10)), pull(40, "Release", branch: "staging", date(-5 + 0, 10)),
            pull(51, "fix: sign-in loop [WEB-9]", branch: "hotfix/web-9", date(4, 16)),
        ]
        feed.versions = [.init(name: "2.4.0", date: date(2, 10, 5)), .init(name: "2.4.1", date: date(4, 16, 3)), .init(name: "2.3.0", date: date(-5, 10, 4))]
        feed.staged = [
            // Before the last release: shipped with it.
            pull(5, "feat: old work [WEB-9]", branch: "sam/web-9", date(1, 9)),
            // On board.
            pull(10, "feat: sign-in WEB-1", branch: "sam/web-1-sign-in", date(2, 15)),
            pull(11, "feat: inbox", branch: "sam/inbox", date(3, 9)),
            pull(12, "feat: export", branch: "ana/web-3-export", date(3, 11), sha: "tagged"),
            pull(14, "feat: limits", branch: "leo/limits", date(3, 12)),
            pull(15, "chore: bump the lockfile", branch: "chore/lockfile", date(3, 13)),
            pull(16, "chore: rotate keys [OPS-7]", branch: "leo/keys", date(3, 14)),
            // After the tag (the tagged commit is pull request 12's merge, but these merged later).
            pull(17, "fix: export encoding [WEB-3]", branch: "ana/encoding", date(7, 9)),
            pull(18, "chore: raise a limit", branch: "chore/limit", date(7, 9, 30), labels: ["release-fix"]),
            pull(19, "feat: webhooks", branch: "leo/api-2", date(3, 10)),
        ]
        feed.heads = .init(staging: "s", production: "p", tags: [.init(name: "qa-2026-12-07", sha: "tagged", date: date(7, 8))],
                           productionOnly: ["c50", "c51"])
        return (feed, projects)
    }

    func testWhatIsOnBoardIsWhatMergedSinceTheLastRelease() {
        let (feed, projects) = scene()
        let board = ReleaseBoard.board(feed: feed, projects: projects, step: .qa)
        XCTAssertEqual(board.lastRelease, date(2, 10))
        XCTAssertEqual(Set(board.onBoard.map(\.number)), [10, 11, 12, 14, 15, 16, 17, 18, 19])
        // Matched by the identifier, the issue's branch, the link Linear attached; an identifier
        // of no followed project is a ticket outside; the rest names no ticket.
        XCTAssertEqual(Set(board.tickets.map(\.identifier)), ["WEB-1", "WEB-2", "WEB-3", "API-1", "API-2", "OPS-7"])
        XCTAssertEqual(board.tickets.first { $0.identifier == "API-1" }?.project?.name, "API")
        XCTAssertNil(board.tickets.first { $0.identifier == "OPS-7" }?.project)
        XCTAssertEqual(Set(board.ticketless.map(\.number)), [15, 18])
        XCTAssertEqual(board.tickets.first { $0.identifier == "WEB-3" }?.pulls.count, 2)
    }

    func testTheQATagCoversUpToItsCommit() {
        var (feed, projects) = scene()
        var board = ReleaseBoard.board(feed: feed, projects: projects, step: .qa)
        XCTAssertEqual(board.tag?.name, "qa-2026-12-07")
        // Pull request 12 carries the tagged commit: what merged after it is not covered, even
        // though the tag's own date is later than some of them; 19 merged before it and is covered.
        XCTAssertEqual(board.afterTag.map(\.number), [14, 15, 16, 17, 18])
        // Without the commit among the merges, the tag's date decides.
        feed.heads.tags = [.init(name: "qa-2026-12-07", sha: "elsewhere", date: date(7, 8))]
        board = ReleaseBoard.board(feed: feed, projects: projects, step: .qa)
        XCTAssertEqual(board.afterTag.map(\.number), [17, 18])
        XCTAssertEqual(ReleaseBoard.coverage(board), "2 pull requests merged since · not tested")
        // A ticket with a merge after the tag is not tested, whatever Linear says.
        let export = board.tickets.first { $0.identifier == "WEB-3" }
        XCTAssertEqual(export?.afterTag, true)
        XCTAssertEqual(export?.tested, false)
        XCTAssertEqual(board.tickets.first { $0.identifier == "WEB-1" }?.tested, true)

        // A tag of the cycle before says nothing of this one.
        feed.heads.tags = [.init(name: "qa-2026-11-30", sha: "x", date: date(1, 8))]
        board = ReleaseBoard.board(feed: feed, projects: projects, step: .qa)
        XCTAssertNil(board.tag)
        XCTAssertTrue(board.afterTag.isEmpty)
        XCTAssertEqual(ReleaseBoard.coverage(board), "9 pull requests on staging")
    }

    func testGroupsByProjectSquadAndTestState() {
        var (feed, projects) = scene()
        feed.heads.tags = [.init(name: "qa-2026-12-07", sha: "elsewhere", date: date(7, 8))]
        let board = ReleaseBoard.board(feed: feed, projects: projects, step: .qa)

        let byProject = board.groups(.project)
        XCTAssertEqual(byProject.map(\.title), ["Web", "API", "Outside a project", "No ticket"])
        XCTAssertEqual(byProject[0].standing, .progress(tested: 1, total: 3))
        XCTAssertEqual(byProject[1].standing, .go)
        XCTAssertEqual(byProject[2].standing, .none)
        XCTAssertEqual(byProject[0].count, "3 tickets")
        XCTAssertEqual(byProject[3].count, "2 pull requests")

        let bySquad = board.groups(.squad)
        XCTAssertEqual(bySquad.map(\.title), ["WEB", "API", "OPS", "No ticket"])
        XCTAssertEqual(bySquad[2].standing, .none)

        let byState = board.groups(.state)
        XCTAssertEqual(byState.map(\.title), ["After the QA tag", "To test", "Tested", "Outside a project", "No ticket"])
        XCTAssertEqual(byState[0].tickets.map(\.identifier), ["WEB-3"])
        XCTAssertEqual(byState[1].tickets.map(\.identifier), ["WEB-2"])
        XCTAssertEqual(Set(byState[2].tickets.map(\.identifier)), ["WEB-1", "API-1", "API-2"])
    }

    func testWhatNeedsSomeone() {
        var (feed, projects) = scene()
        feed.heads.tags = [.init(name: "qa-2026-12-07", sha: "elsewhere", date: date(7, 8))]
        var board = ReleaseBoard.board(feed: feed, projects: projects, step: .qa)
        // One of the two late merges has no kind yet; the other stays listed only while it was
        // labelled a moment ago on the screen.
        XCTAssertEqual(board.lateToClassify.map(\.number), [17])
        XCTAssertEqual(board.late(keeping: [18]).map(\.kind), [nil, .fix])
        // Web is not all tested; API has its go.
        XCTAssertEqual(board.noGo.map(\.project.name), ["Web"])
        XCTAssertEqual(board.noGo.first?.waiting.map(\.identifier), ["WEB-2", "WEB-3"])
        // The hotfix is on production and staging does not have its merge commit.
        XCTAssertEqual(board.hotfixesOff.map(\.number), [51])
        XCTAssertTrue(board.needsSomeone)

        // Before QA nobody is asked for a go.
        XCTAssertTrue(ReleaseBoard.board(feed: feed, projects: projects, step: .frozen).noGo.isEmpty)

        // Everything classified, the hotfix merged back: nothing left to do.
        if let i = feed.staged.firstIndex(where: { $0.number == 17 }) { feed.staged[i].labels = ["Release-Hotfix"] }
        feed.staged.append(pull(20, "Merge main into staging", branch: "main", date(5, 9)))
        // A release's own merge commit never reaches staging: it asks for nothing.
        feed.heads.productionOnly = ["c50"]
        board = ReleaseBoard.board(feed: feed, projects: projects, step: .open)
        XCTAssertTrue(board.lateToClassify.isEmpty)
        XCTAssertTrue(board.hotfixesOff.isEmpty)
        XCTAssertFalse(board.needsSomeone)
        // The back-merge itself brings nothing on board.
        XCTAssertFalse(board.onBoard.contains { $0.number == 20 })

        // Production level with staging: no back-merge to ask for, whatever the pull requests say.
        feed.staged.removeAll { $0.number == 20 }
        feed.heads.productionOnly = []
        XCTAssertTrue(ReleaseBoard.board(feed: feed, projects: projects, step: .open).hotfixesOff.isEmpty)
    }

    func testWithoutAQATagTheLastStagingBuildStandsIn() {
        var (feed, projects) = scene()
        // The build's tag is the merge commit of pull request 12; its commit is dated before the merge.
        feed.heads.tags = [.init(name: "2.5.0-staging.14", sha: "tagged", date: date(3, 10, 59))]
        let board = ReleaseBoard.board(feed: feed, projects: projects, step: .qa)
        XCTAssertEqual(board.tag?.isQA, false)
        XCTAssertFalse(board.afterTag.contains { $0.number == 12 })
        XCTAssertEqual(board.lateTitle, "After the last staging build")
        XCTAssertEqual(ReleaseBoard.Tag(name: "qa-2026-12-07", sha: "s", date: date(7, 8)).words, "the QA tag")
    }

    func testThePathLeadsToTheReleaseRequestOneStepAtATime() {
        var (feed, projects) = scene()
        feed.heads.tags = [.init(name: "qa-2026-12-07", sha: "elsewhere", date: date(7, 8))]
        let monday = ReleaseCycle.moment(at: date(7, 10), calendar: calendar)
        var board = ReleaseBoard.board(feed: feed, projects: projects, step: monday.step)
        var path = ReleaseBoard.path(board, moment: monday, requestOpen: false, calendar: calendar)
        XCTAssertEqual(path.steps.map(\.kind), [.freeze, .qa, .classify, .go, .backMerge, .request])
        XCTAssertEqual(path.steps.map(\.state), [.done, .done, .now, .ahead, .ahead, .ahead])
        XCTAssertEqual(path.now, .classify)
        XCTAssertEqual(path.left, 3)
        XCTAssertEqual(path.verdict, "3 steps before the release")
        XCTAssertFalse(path.ready)
        XCTAssertEqual(path.steps[1].detail, "qa-2026-12-07")
        XCTAssertEqual(path.total, board.groups(.project).map(\.total).reduce(0, +))

        // Classified, merged back: what is left is the go, and the request waits for it.
        if let i = feed.staged.firstIndex(where: { $0.number == 17 }) { feed.staged[i].labels = ["release-fix"] }
        feed.heads.productionOnly = []
        board = ReleaseBoard.board(feed: feed, projects: projects, step: monday.step)
        path = ReleaseBoard.path(board, moment: monday, requestOpen: false, calendar: calendar)
        XCTAssertEqual(path.steps.map(\.kind), [.freeze, .qa, .classify, .go, .request])
        XCTAssertEqual(path.now, .go)
        XCTAssertEqual(path.steps.last?.state, .ahead)
        XCTAssertEqual(path.verdict, "1 step before the release")

        // Nothing after the tag, no followed project on board: the steps that do not apply are left out.
        feed.staged.removeAll { $0.number >= 10 }
        board = ReleaseBoard.board(feed: feed, projects: projects, step: monday.step)
        path = ReleaseBoard.path(board, moment: monday, requestOpen: false, calendar: calendar)
        XCTAssertFalse(path.steps.contains { $0.kind == .classify || $0.kind == .go })

        // Before the freeze, the freeze is the step to wait for.
        let thursday = ReleaseCycle.moment(at: date(3, 10), calendar: calendar)
        path = ReleaseBoard.path(board, moment: thursday, requestOpen: false, calendar: calendar)
        XCTAssertEqual(path.now, .freeze)
        XCTAssertEqual(path.steps.first?.title, "Freeze")
    }

    func testTheWeekIsSaidByItsKeyDates() {
        let monday = ReleaseCycle.moment(at: date(7, 10), calendar: calendar)
        let dates = ReleaseCycle.milestones(monday, at: date(7, 10))
        XCTAssertEqual(dates.map(\.kind), [.freeze, .testing, .go, .production])
        XCTAssertEqual(dates.map(\.passed), [true, true, false, false])
        XCTAssertEqual(dates.map { ReleaseCycle.stamp($0.date, calendar: calendar) },
                       ["Fri 4 Dec · 12:00", "Mon 7 Dec", "Tue 8 Dec · 17:00", "Wed 9 Dec"])
        // A third for each stretch: Monday 10:00 is 10 of the 41 hours of testing into the second.
        XCTAssertEqual(ReleaseCycle.progress(monday, at: date(7, 10)), (1 + 10.0 / 41) / 3, accuracy: 0.001)
        XCTAssertEqual(ReleaseCycle.progress(monday, at: date(3, 10)), 0)
        XCTAssertEqual(ReleaseCycle.progress(monday, at: date(9, 8)), 1)

        XCTAssertEqual(ReleaseCycle.standing(monday, tested: 24, total: 34, calendar: calendar), "Testing, 71 % done")
        XCTAssertEqual(ReleaseCycle.standing(monday, tested: 0, total: 0, calendar: calendar), "Testing in progress")
        let friday = ReleaseCycle.moment(at: date(4, 13), calendar: calendar)
        XCTAssertEqual(ReleaseCycle.standing(friday, tested: 0, total: 0, calendar: calendar), "Frozen, testing starts Monday")
        // 100 is kept for when everything is tested.
        XCTAssertEqual(ReleaseCycle.percent(199, 200), 99)
        XCTAssertEqual(ReleaseCycle.percent(5, 5), 100)
    }

    func testThePathIsReadyOnceEveryStepIsDone() {
        var board = ReleaseBoard.Board()
        board.tag = .init(name: "qa-2026-12-07", sha: "s", date: date(7, 8))
        let tuesday = ReleaseCycle.moment(at: date(8, 18), calendar: calendar)
        var path = ReleaseBoard.path(board, moment: tuesday, requestOpen: false, calendar: calendar)
        XCTAssertTrue(path.ready)
        XCTAssertEqual(path.now, .request)
        XCTAssertEqual(path.verdict, "Ready for the release request")
        path = ReleaseBoard.path(board, moment: tuesday, requestOpen: true, calendar: calendar)
        XCTAssertEqual(path.steps.last?.state, .done)
        XCTAssertEqual(path.verdict, "Release request is open")
    }

    func testAKindIsOneLabelAmongThePullRequestsOwn() {
        XCTAssertEqual(ReleaseBoard.Kind.of(["bug", "Release-To-Check"]), .toCheck)
        XCTAssertNil(ReleaseBoard.Kind.of(["bug"]))
        XCTAssertEqual(ReleaseBoard.Kind.hotfix.applied(to: ["bug", "release-fix"]), ["bug", "release-hotfix"])
    }

    func testShippedReleasesAndTheirSearch() {
        let (feed, projects) = scene()
        let board = ReleaseBoard.board(feed: feed, projects: projects, step: .qa)
        XCTAssertEqual(board.shipped.map(\.pull.number), [51, 50, 40])
        XCTAssertEqual(board.shipped.map(\.version), ["2.4.1", "2.4.0", "2.3.0"])
        XCTAssertEqual(board.shipped.map(\.hotfix), [true, false, false])
        // The release carried what merged into staging since the one before; the hotfix, itself.
        XCTAssertEqual(board.shipped[1].tickets.map(\.identifier), ["WEB-9"])
        XCTAssertEqual(board.shipped[1].summary, "1 project · 1 ticket")
        XCTAssertEqual(board.shipped[0].summary, "1 project · 1 ticket")
        // The oldest held release has no release before it: its content is not claimed.
        XCTAssertNil(board.shipped[2].summary)

        XCTAssertEqual(board.search("").count, 3)
        XCTAssertEqual(board.search("web-9").map(\.release.pull.number), [51, 50])
        XCTAssertEqual(board.search("web-9").first?.match, "WEB-9 Old one")
        XCTAssertEqual(board.search("Web").first?.match, "WEB-9 Old one")
        XCTAssertEqual(board.search("2.3").map(\.release.pull.number), [40])
        XCTAssertTrue(board.search("nothing like it").isEmpty)
    }

    func testANewerReadIsLaidOverWhatIsHeld() {
        var (feed, _) = scene()
        let before = feed.staged.count
        feed.merge(staged: [pull(18, "chore: raise a limit", branch: "chore/limit", date(7, 9, 30), labels: ["release-hotfix"]),
                            pull(21, "feat: new", branch: "sam/new", date(7, 11))])
        XCTAssertEqual(feed.staged.count, before + 1)
        XCTAssertEqual(feed.staged.first?.number, 21)
        XCTAssertEqual(feed.staged.first { $0.number == 18 }?.kind, .hotfix)
        // The listed releases need the staging merges back to the release before the oldest one.
        XCTAssertNil(feed.historyBound)
        feed.shipped += (1...5).map { pull(30 + $0, "Release", branch: "staging", date(-12 - 7 * $0, 10)) }
        XCTAssertEqual(feed.historyBound, date(-33, 10))
    }

    func testTheAskForAGoIsADraft() {
        var (feed, projects) = scene()
        feed.heads.tags = [.init(name: "qa-2026-12-07", sha: "elsewhere", date: date(7, 8))]
        let ask = ReleaseBoard.board(feed: feed, projects: projects, step: .go).noGo[0]
        XCTAssertEqual(ReleaseBoard.goAsk(ask, release: "Release of Wed 9 Dec"), """
        Release of Wed 9 Dec: can we have the go for Web? 1 of 3 tickets are tested. Still to test:
        • WEB-2 Inbox
        • WEB-3 Export
        """)
    }
}
