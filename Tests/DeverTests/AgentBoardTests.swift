import XCTest
@testable import Dever

final class AgentBoardTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_794_571_200)

    private func session(_ id: String, _ state: AgentSession.State, branch: String?, heard: TimeInterval = 0, cwd: String? = nil) -> AgentSession {
        AgentSession(id: id, tool: .codex, cwd: cwd, branch: branch, state: state, sentence: nil, since: now, heard: now.addingTimeInterval(heard))
    }

    private func issue(_ n: Int, branch: String) -> LinearIssue {
        LinearIssue(id: "i\(n)", identifier: "ENG-\(n)", title: "T\(n)", url: "", updatedAt: "",
                    state: .init(id: nil, name: "In Progress", type: "started", color: nil), assignee: nil, branchName: branch,
                    attachments: nil, priority: nil, dueDate: nil, labels: nil, archivedAt: nil)
    }

    func testTheBoardSortsSessionsByWhatIsAskedOfTheDeveloper() {
        let web = Project(name: "Web"), api = Project(name: "API")
        var old = Project(name: "Old")
        old.doneAt = now
        let issues: [UUID: [LinearIssue]] = [web.id: [issue(1, branch: "sam/eng-1"), issue(2, branch: "sam/eng-2")],
                                             api.id: [issue(3, branch: "sam/eng-3"), issue(4, branch: "sam/eng-4")],
                                             old.id: [issue(9, branch: "sam/eng-9")]]
        let sessions = [session("working", .working, branch: "sam/eng-1", heard: 50), session("waits", .waiting, branch: "Sam/ENG-2"),
                        session("finished", .finished, branch: "sam/eng-3"), session("opened", .finished, branch: "sam/eng-4"),
                        // On no followed issue: not Dever's to show.
                        session("spike", .waiting, branch: "spike"), session("none", .ready, branch: nil),
                        session("closed", .ended, branch: "sam/eng-1"), session("ready", .ready, branch: "sam/eng-1", heard: 10),
                        // Left on a project marked as done: it asks nothing any more.
                        session("left", .waiting, branch: "sam/eng-9")]
        let triage = AgentBoard.triage(sessions: sessions, projects: [web, api, old], seen: ["opened"]) { issues[$0.id] ?? [] }
        XCTAssertEqual(triage.needsYou.map(\.id), ["waits"])
        XCTAssertEqual(triage.needsYou.first?.issue.identifier, "ENG-2")
        XCTAssertEqual(triage.needsYou.first?.project.name, "Web")
        XCTAssertEqual(triage.toReview.map(\.id), ["finished"])
        XCTAssertEqual(triage.working.map(\.id), ["working", "ready"])
        XCTAssertEqual(Set(triage.recent.map(\.id)), ["opened", "closed", "left"])
        XCTAssertEqual(triage.summary, "1 needs you · 1 to review · 2 working")
        XCTAssertFalse(triage.isQuiet)
        // One list, by what each line asks; what was already looked at is not in it.
        XCTAssertEqual(triage.inbox.map(\.id), ["waits", "finished", "working", "ready"])
        XCTAssertEqual(triage.inbox.map(\.standing), [.needsYou, .toReview, .working, .working])
        // The rail's dot counts what the board lists, not a session elsewhere.
        XCTAssertEqual(AgentBoard.waiting(sessions: sessions, projects: [web, api]) { issues[$0.id] ?? [] }, 1)

        let quiet = AgentBoard.triage(sessions: [session("opened", .finished, branch: "sam/eng-4"), session("spike", .working, branch: "spike")],
                                      projects: [web, api], seen: ["opened"]) { issues[$0.id] ?? [] }
        XCTAssertTrue(quiet.isQuiet)
        XCTAssertEqual(quiet.summary, "All quiet")
        XCTAssertTrue(quiet.inbox.isEmpty)
        XCTAssertEqual(quiet.recent.map(\.id), ["opened"])
    }

    func testALineSaysItsStateOnceWithItsAge() {
        var waits = session("w", .waiting, branch: "a")
        waits.since = now.addingTimeInterval(-180)
        XCTAssertEqual(AgentBoard.words(waits, at: now), "Waiting 3 min")
        var done = session("f", .finished, branch: "a")
        done.since = now.addingTimeInterval(-360)
        XCTAssertEqual(AgentBoard.words(done, at: now), "Finished 6 min ago")
        var works = session("k", .working, branch: "a")
        works.since = now.addingTimeInterval(-720)
        XCTAssertEqual(AgentBoard.words(works, at: now), "Working 12 min")
        // A working session that went quiet is not drawn as current.
        works.heard = now.addingTimeInterval(-840)
        XCTAssertEqual(AgentBoard.words(works, at: now), "Last heard 14 min ago")
        XCTAssertEqual(AgentBoard.words(session("r", .ready, branch: "a"), at: now), "Not started")
        XCTAssertEqual(AgentBoard.words(session("e", .ended, branch: "a"), at: now), "Closed")
    }

    func testTheOneWaitingTheLongestLeads() {
        let web = Project(name: "Web")
        let issues = [issue(1, branch: "a"), issue(2, branch: "b")]
        var early = session("early", .waiting, branch: "a"), late = session("late", .waiting, branch: "b")
        early.since = now.addingTimeInterval(-600)
        late.since = now.addingTimeInterval(-60)
        let triage = AgentBoard.triage(sessions: [late, early], projects: [web], seen: []) { _ in issues }
        XCTAssertEqual(triage.needsYou.map(\.id), ["early", "late"])
        XCTAssertEqual(triage.summary, "2 need you")
    }

    func testAQuietBoardOffersTheIssuesNotBegunByDeliverysRules() {
        func todo(_ n: Int, branch: String?, mine: Bool) -> LinearIssue {
            LinearIssue(id: "i\(n)", identifier: "ENG-\(n)", title: "T\(n)", url: "", updatedAt: "",
                        state: .init(id: nil, name: "Todo", type: "unstarted", color: nil),
                        assignee: mine ? .init(id: "me", name: "Sam", avatarUrl: nil) : nil, branchName: branch,
                        attachments: nil, priority: nil, dueDate: nil, labels: nil, archivedAt: nil)
        }
        let viewer = DeliveryPlan.Viewer(linearID: "me", linearName: "Sam", githubLogin: nil)
        let web = Project(name: "Web"), api = Project(name: "API")
        // Web: two of the viewer's to start, one without a branch name, one already begun.
        let first = DeliveryPlan(issues: [todo(1, branch: "sam/eng-1", mine: true), todo(2, branch: "sam/eng-2", mine: true),
                                          todo(3, branch: nil, mine: true), issue(4, branch: "sam/eng-4")],
                                 open: [:], merged: [:], blockers: [:], viewer: viewer)
        let second = DeliveryPlan(issues: [todo(5, branch: "sam/eng-5", mine: true), todo(6, branch: "sam/eng-6", mine: true)],
                                  open: [:], merged: [:], blockers: [:], viewer: viewer)
        let list = AgentBoard.startable([(web, first), (api, second)])
        XCTAssertEqual(list.count, 3)
        // Each project's start pick first, then what comes next.
        XCTAssertEqual(Set(list.prefix(2).map(\.project.name)), ["Web", "API"])
        XCTAssertFalse(list.contains { $0.issue.identifier == "ENG-3" || $0.issue.identifier == "ENG-4" })
        XCTAssertTrue(AgentBoard.startable([(web, DeliveryPlan(issues: [issue(4, branch: "x")], open: [:], merged: [:], blockers: [:], viewer: viewer))]).isEmpty)
    }

    func testAWorktreeGoesOnlyWhenMergedCleanAndFree() {
        let entry = AgentWorktreeEntry(path: URL(fileURLWithPath: "/code/.dever/worktrees/app/sam-eng-1"), clone: URL(fileURLWithPath: "/code/app"),
                                       repository: "acme/app", branch: "sam/eng-1", dirty: false)
        XCTAssertEqual(entry.standing(sessions: [], mergedBranches: ["sam/eng-1"]), .removable)
        XCTAssertEqual(entry.standing(sessions: [], mergedBranches: []), .notMerged)
        var dirty = entry
        dirty.dirty = true
        XCTAssertEqual(dirty.standing(sessions: [], mergedBranches: ["sam/eng-1"]), .uncommitted)
        // A session open in it keeps it, whatever else is true; a closed one does not.
        let inside = session("s", .working, branch: "sam/eng-1", cwd: "/code/.dever/worktrees/app/sam-eng-1")
        XCTAssertEqual(entry.standing(sessions: [inside], mergedBranches: ["sam/eng-1"]), .inUse(.codex))
        XCTAssertEqual(entry.standing(sessions: [session("s", .ended, branch: nil, cwd: "/code/.dever/worktrees/app/sam-eng-1")],
                                      mergedBranches: ["sam/eng-1"]), .removable)
        var detached = entry
        detached.branch = nil
        XCTAssertEqual(detached.standing(sessions: [], mergedBranches: ["sam/eng-1"]), .notMerged)
    }

    /// Against a repository made for the test: Dever's worktrees are found beside the clone, a clean
    /// one is removed, and git itself refuses one that holds uncommitted work.
    func testAProjectsWorktreesAreProposedOnceMergedOrWhenItIsMarkedDone() {
        func entry(_ branch: String, dirty: Bool = false) -> AgentWorktreeEntry {
            AgentWorktreeEntry(path: URL(fileURLWithPath: "/code/.dever/worktrees/app/\(branch.replacingOccurrences(of: "/", with: "-"))"),
                               clone: URL(fileURLWithPath: "/code/app"), repository: "acme/app", branch: branch, dirty: dirty)
        }
        let entries = [entry("sam/eng-1"), entry("sam/eng-2"), entry("sam/eng-3", dirty: true), entry("sam/eng-4"), entry("other/eng-9")]
        let branches: Set<String> = ["sam/eng-1", "sam/eng-2", "sam/eng-3", "sam/eng-4"]
        let busy = [session("s", .working, branch: "sam/eng-4", cwd: "/code/.dever/worktrees/app/sam-eng-4")]
        let merged: (String) -> Set<String> = { $0 == "acme/app" ? ["sam/eng-1", "sam/eng-3", "sam/eng-4", "other/eng-9"] : [] }
        // At the merge: only the merged, clean and free one of this project's issues.
        XCTAssertEqual(AgentWorktrees.removable(entries, branches: branches, sessions: busy, merged: merged).map(\.branch), ["sam/eng-1"])
        // When the project is marked as done: the unmerged clean one goes too; work and sessions are still kept.
        XCTAssertEqual(AgentWorktrees.removable(entries, branches: branches, sessions: busy, done: true, merged: merged).map(\.branch),
                       ["sam/eng-1", "sam/eng-2"])
        XCTAssertTrue(AgentWorktrees.removable(entries, branches: [], sessions: [], done: true, merged: merged).isEmpty)
    }

    func testWorktreesAreFoundAndOnlyACleanOneIsRemoved() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent("dever-board-\(UUID().uuidString)").resolvingSymlinksInPath()
        defer { try? files.removeItem(at: root) }
        let clone = root.appendingPathComponent("app")
        try files.createDirectory(at: clone, withIntermediateDirectories: true)
        func git(_ arguments: String...) throws {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            process.arguments = ["-c", "user.name=Test", "-c", "user.email=test@example.com", "-c", "commit.gpgsign=false"] + arguments
            process.currentDirectoryURL = clone
            process.standardOutput = Pipe()
            process.standardError = Pipe()
            try process.run()
            process.waitUntilExit()
            XCTAssertEqual(process.terminationStatus, 0, arguments.joined(separator: " "))
        }
        try git("init", "--quiet", "-b", "main")
        try "hello".write(to: clone.appendingPathComponent("README"), atomically: true, encoding: .utf8)
        try git("add", "README")
        try git("commit", "--quiet", "-m", "first")
        let clean = try AgentLauncher.worktree(clone: clone, branch: "sam/eng-1")
        let busy = try AgentLauncher.worktree(clone: clone, branch: "sam/eng-2")
        try "work".write(to: busy.appendingPathComponent("NOTES"), atomically: true, encoding: .utf8)

        XCTAssertEqual(AgentWorktrees.folders(clone: clone).map(\.lastPathComponent), ["sam-eng-1", "sam-eng-2"])
        let found = AgentWorktrees.scan(clones: ["acme/app": clone.path])
        XCTAssertEqual(found.map(\.branch), ["sam/eng-1", "sam/eng-2"])
        XCTAssertEqual(found.map(\.dirty), [false, true])
        XCTAssertEqual(found.map(\.repository), ["acme/app", "acme/app"])

        XCTAssertThrowsError(try AgentWorktrees.remove(found[1]))
        XCTAssertTrue(files.fileExists(atPath: busy.appendingPathComponent("NOTES").path))
        try AgentWorktrees.remove(found[0])
        XCTAssertFalse(files.fileExists(atPath: clean.path))
        XCTAssertEqual(AgentWorktrees.scan(clones: ["acme/app": clone.path]).map(\.branch), ["sam/eng-2"])
        // A clone with no worktree of Dever's, or one that is gone, lists nothing.
        XCTAssertTrue(AgentWorktrees.scan(clones: ["acme/none": root.appendingPathComponent("none").path]).isEmpty)
    }
}
