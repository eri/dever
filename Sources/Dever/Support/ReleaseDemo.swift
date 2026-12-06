import Foundation

/// Development aid: the Releases screen on made-up data, in Dever Canary and in capture runs
/// with `DEVER_SNAPSHOT_RELEASES=qa|open|go|loading`. A week of a made-up team: five projects,
/// 57 pull requests on staging, a QA tag with three merges after it, a hotfix not merged back,
/// five production releases. The clock is set inside the current week so each step can be seen:
/// `qa` Monday 10:00 (Canary's), `open` Thursday 10:00, `go` Tuesday 18:00; `loading` holds nothing.
/// Nothing is read from GitHub or Linear and nothing is written.
@MainActor
enum ReleaseDemo {
    static var scene: String? {
        // `live` captures the screen on what the app really reads: no made-up data.
        if Snapshotter.directory != nil, let raw = ProcessInfo.processInfo.environment["DEVER_SNAPSHOT_RELEASES"] { return raw == "live" ? nil : raw }
        return Canary.isOn ? "qa" : nil
    }

    static var isOn: Bool { scene != nil }

    /// The demo's clock: a moment of the current week, by scene.
    static var now: Date? {
        guard let scene else { return nil }
        let production = ReleaseCycle.moment(at: Date()).production
        let hours: Double = switch scene {
        case "open": -6 * 24 + 10
        case "go": -24 + 18
        default: -2 * 24 + 10
        }
        return production.addingTimeInterval(hours * 3600)
    }

    private static let cached: (feed: ReleaseBoard.Feed, projects: [(project: Project, issues: [LinearIssue])])? = make()

    static var feed: ReleaseBoard.Feed? { scene == "loading" ? nil : cached?.feed }
    static var projects: [(project: Project, issues: [LinearIssue])]? { cached?.projects }

    private static func id(_ n: Int) -> UUID { UUID(uuidString: String(format: "5C0FFEE0-CA4A-4E00-8000-%012d", n))! }

    private static func make() -> (feed: ReleaseBoard.Feed, projects: [(project: Project, issues: [LinearIssue])])? {
        guard let scene, let now else { return nil }
        let production = ReleaseCycle.moment(at: now).production
        func at(_ days: Double, _ hours: Double) -> Date { production.addingTimeInterval((days * 24 + hours) * 3600) }
        let authors = ["sam", "ana", "leo", "mia"]

        // Projects: name, team key, channel, tickets on board, how many of them QA validated.
        let plans: [(name: String, key: String, channel: String?, titles: [String], tested: Int)] = [
            ("Checkout revamp", "APP", nil,
             ["Sign-in with a magic link", "Empty state for the inbox", "Export a report as CSV", "Keyboard shortcuts sheet",
              "Rate limit on the public API", "Dark theme for charts", "Invite a teammate by email", "Audit log retention"], 5),
            ("Billing", "PAY", "proj-billing",
             ["Next invoice on the billing page", "Refund a partial capture", "Tax number on receipts", "Retry a failed card",
              "Proration when a seat is removed", "Download invoices as a zip", "Currency of the workspace", "Dunning emails, three steps",
              "Usage alerts at 80 %"], 6),
            ("Onboarding", "GRO",
             "proj-onboarding",
             ["Checklist with progress", "Sample workspace on sign-up", "Skip the tour", "Invite step before the first project",
              "Welcome email, plain text", "Role picker", "Import from a spreadsheet"], 7),
            ("Search", "SRC", nil,
             ["Index drafts, filtered by permission", "Keep the scroll position", "Recent searches", "Typo tolerance",
              "Filters in the address bar", "Highlight the match"], 5),
            ("Notifications", "NTF", nil,
             ["Daily digest", "Mute a thread", "Quiet hours", "Mentions with autocomplete"], 2),
        ]

        func issue(_ key: String, _ n: Int, _ title: String, tested: Bool) -> LinearIssue {
            LinearIssue(id: "release-\(key)-\(n)", identifier: "\(key)-\(n)", title: title, url: "https://linear.app/demo/issue/\(key)-\(n)",
                        updatedAt: "", state: .init(id: nil, name: tested ? "Waiting to be published" : "In Staging",
                                                    type: tested ? "completed" : "started", color: nil),
                        assignee: nil, branchName: nil, attachments: nil, priority: nil, dueDate: nil, labels: nil, archivedAt: nil,
                        team: .init(id: "demo-\(key)"))
        }

        var projects: [(project: Project, issues: [LinearIssue])] = []
        var staged: [ReleaseBoard.Pull] = []
        var number = 902
        func pull(_ title: String, branch: String, _ date: Date, labels: [String] = [], sha: String? = nil) -> ReleaseBoard.Pull {
            number += 1
            return .init(number: number, title: title, url: URL(string: "https://github.com/demo/app/pull/\(number)")!, branch: branch,
                         author: authors[number % authors.count], mergedAt: date, mergeCommit: sha ?? "c\(number)", labels: labels)
        }
        // This week's merges: from the last release to the freeze, a few a day.
        var slot = 0.0
        func early() -> Date { slot += 1; return at(-7, 13 + slot * 0.85) }

        for (index, plan) in plans.enumerated() {
            var project = Project(name: plan.name)
            project.id = index == 0 ? Canary.projectID : id(100 + index)
            project.linear = .init(id: "release-\(plan.key)", name: plan.name, url: "https://linear.app")
            project.slack = plan.channel.map { .init(id: "C-\(plan.key)", name: $0) }
            project.githubRepos = ["demo/app"]
            // Canary's own project keeps the issues its pages open; the others are made up here.
            let canary = index == 0 ? DeliveryPlan.canaryIssues.filter { $0.identifier.hasPrefix("APP-20") } : []
            var issues = canary.isEmpty
                ? plan.titles.enumerated().map { issue(plan.key, 200 + $0.offset, $0.element, tested: scene != "open" && $0.offset < plan.tested) }
                : canary
            if scene != "open" {
                for (i, held) in issues.enumerated() {
                    staged.append(pull("feat: \(held.title.lowercased())", branch: "sam/\(held.identifier.lowercased())", early()))
                    // Billing's second ticket took two pull requests.
                    if plan.key == "PAY", i == 1 { staged.append(pull("fix: rounding on a partial capture [\(held.identifier)]", branch: "ana/rounding", early())) }
                }
            } else {
                for held in issues.prefix(2) { staged.append(pull("feat: \(held.title.lowercased())", branch: "sam/\(held.identifier.lowercased())", at(-6.6, Double(staged.count)))) }
            }
            // Earlier releases' tickets, so the history knows what each one carried.
            for release in 1...3 {
                for i in 0..<(6 + (index + release) % 4) {
                    issues.append(issue(plan.key, release * 1000 + i, plan.titles[i % plan.titles.count], tested: true))
                }
            }
            projects.append((project, issues))
        }

        var tags: [ReleaseBoard.Tag] = []
        var ahead: [String] = []
        if scene != "open" {
            // Work of teams Dever follows no project of, and merges that name no ticket.
            for (i, title) in ["Rotate the signing keys", "Nightly backup check", "Upgrade the queue workers", "Status page webhook"].enumerated() {
                staged.append(pull("chore: \(title.lowercased()) [OPS-\(41 + i)]", branch: "leo/ops-\(41 + i)", early()))
            }
            let loose = ["bump the lockfile", "typo in the footer", "faster image build", "flaky test on the editor", "bump the linter",
                         "remove a dead flag", "tune the cache headers", "log the worker's queue depth", "update the changelog",
                         "tidy the seed data", "fix a broken story", "pin the base image", "raise a timeout", "drop an unused index",
                         "rename a job", "clean the fixtures", "refresh the snapshots"]
            for title in loose { staged.append(pull("chore: \(title)", branch: "chore/\(title.replacingOccurrences(of: " ", with: "-"))", early())) }

            // QA tagged staging on Monday morning; three merges landed after it.
            let tagged = at(-2, 8)
            let day = { let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; return f.string(from: tagged) }()
            tags = [.init(name: "\(ReleaseBoard.qaTagPrefix)\(day)", sha: "qa-head", date: tagged)]
            staged.append(pull("fix: proration rounds to the cent [PAY-204]", branch: "ana/pay-204-rounding", at(-2, 8.6)))
            staged.append(pull("fix: highlight breaks on accents [SRC-205]", branch: "leo/src-205-accents", at(-2, 9.1),
                               labels: [ReleaseBoard.Kind.fix.label]))
            staged.append(pull("chore: raise the upload limit", branch: "chore/upload-limit", at(-2, 9.5)))
            ahead = ["p880", "p902"]
        }

        // Production: a release each Wednesday, two hotfixes; the older hotfix was merged back.
        func shipped(_ n: Int, _ title: String, _ branch: String, _ date: Date) -> ReleaseBoard.Pull {
            .init(number: n, title: title, url: URL(string: "https://github.com/demo/app/pull/\(n)")!, branch: branch, author: "sam",
                  mergedAt: date, mergeCommit: "p\(n)")
        }
        var merges = [shipped(880, "Release", "staging", at(-7, 10.7)), shipped(801, "Release", "staging", at(-14, 10.5)),
                          shipped(733, "Release", "staging", at(-21, 11)), shipped(655, "Release", "staging", at(-28, 10.2)),
                          shipped(815, "fix: retry a failed card twice [PAY-1002]", "hotfix/pay-1002-retry", at(-12, 15))]
        var versions: [ReleaseBoard.Version] = [.init(name: "4.12.0", date: at(-7, 10.8)), .init(name: "4.11.1", date: at(-12, 15.1)),
                                                .init(name: "4.11.0", date: at(-14, 10.6)), .init(name: "4.10.0", date: at(-21, 11.1)),
                                                .init(name: "4.9.0", date: at(-28, 10.3))]
        if scene != "open" {
            merges.append(shipped(902, "fix: sign-in loop on an expired link [APP-1003]", "hotfix/app-1003-sign-in", at(-5, 16)))
            versions.append(.init(name: "4.12.1", date: at(-5, 16.1)))
        }
        staged.append(.init(number: 820, title: "Merge main into staging", url: URL(string: "https://github.com/demo/app/pull/820")!,
                            branch: "main", author: "sam", mergedAt: at(-11, 10), mergeCommit: "b820"))
        // What the three releases before this week carried.
        var old = 400
        for (release, window) in [(1, -8.0), (2, -15.0), (3, -22.0)] {
            for (project, issues) in projects {
                for held in issues where (held.identifier.split(separator: "-").last.flatMap { Int($0) } ?? 0) / 1000 == release {
                    old += 1
                    staged.append(.init(number: old, title: "feat: \(held.title.lowercased())", url: URL(string: "https://github.com/demo/app/pull/\(old)")!,
                                        branch: "sam/\(held.identifier.lowercased())", author: "ana",
                                        mergedAt: at(window, Double(old % 40) - 60), mergeCommit: "o\(old)"))
                    _ = project
                }
            }
        }

        var feed = ReleaseBoard.Feed(repository: "demo/app", stagingBranch: "staging", productionBranch: "main")
        feed.heads = .init(staging: "s", production: "p", tags: tags,
                           openRelease: scene == "go" ? .init(number: 960, url: URL(string: "https://github.com/demo/app/pull/960")!) : nil,
                           productionOnly: ahead)
        feed.merge(staged: staged, shipped: merges, versions: versions)
        return (feed, projects)
    }
}
