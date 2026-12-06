import Foundation

/// The coding agents' sessions on this Mac, for the whole app: fed by the tools' hooks through the
/// local bridge, kept in memory only. Nothing is fetched and nothing is polled: a session is what
/// its last hook said, with its age. Empty after a relaunch until each session speaks again.
@MainActor
final class AgentStore: ObservableObject {
    static let shared = AgentStore()

    @Published private(set) var sessions: [String: AgentSession] = [:]
    /// Sessions already reminded to leave their account, and when each session was first heard.
    private var reminded: Set<String> = []
    private var started: [String: Date] = [:]

    init() {
        // Captures: DEVER_SNAPSHOT_AGENT_SESSION=working|waiting|finished|stale|quiet puts a made-up session
        // on the demo issue's branch.
        guard let scene = ProcessInfo.processInfo.environment["DEVER_SNAPSHOT_AGENT_SESSION"] else { return }
        // "quiet": no session at all, for the board when nothing waits and nothing runs.
        if scene == "quiet" { return }
        let now = Date()
        if scene == "canary" {
            // Dever Canary: Claude Code waits on one issue, Codex finished another, Claude Code works on a third.
            let made: [AgentSession] = [
                .init(id: "canary-waiting", tool: .claudeCode, cwd: "/Users/sam/code/app", branch: "sam/app-306", state: .waiting,
                      sentence: "The retry needs a decision: back off for thirty seconds, or until the network returns?",
                      since: now.addingTimeInterval(-3 * 60), heard: now.addingTimeInterval(-3 * 60)),
                .init(id: "canary-finished", tool: .codex, cwd: "/Users/sam/code/.dever/worktrees/app/sam-app-311", branch: "sam/app-311",
                      state: .finished, sentence: "The export is in place; the pull request is open.",
                      since: now.addingTimeInterval(-6 * 60), heard: now.addingTimeInterval(-6 * 60)),
                .init(id: "canary-working", tool: .claudeCode, cwd: "/Users/sam/code/.dever/worktrees/app/sam-app-301", branch: "sam/app-301",
                      state: .working, sentence: nil, since: now.addingTimeInterval(-12 * 60), heard: now.addingTimeInterval(-20)),
            ]
            for session in made { sessions[session.id] = session }
            return
        }
        var session = AgentSession(id: "demo", tool: .claudeCode, cwd: "/Users/sam/code/app", branch: "sam/app-306", state: .working, sentence: nil,
                                   since: now.addingTimeInterval(-12 * 60), heard: now.addingTimeInterval(-20))
        switch scene {
        case "waiting":
            session.state = .waiting
            session.since = now.addingTimeInterval(-3 * 60)
            session.sentence = "The retry needs a decision: back off for thirty seconds, or until the network returns?"
        case "finished":
            session.state = .finished
            session.since = now.addingTimeInterval(-4 * 60)
            session.sentence = "The banner shows offline and retries on reconnect. Not verified: a flaky connection."
        case "stale":
            session.heard = now.addingTimeInterval(-14 * 60)
        default: break
        }
        sessions[session.id] = session
    }

    /// The session to show for an issue: the one on its branch.
    func session(branch: String?) -> AgentSession? {
        AgentSession.current(for: branch, in: Array(sessions.values))
    }

    /// What a Stop hook should hand back to the agent, if anything: the reminder to call
    /// propose_update, once per session. `branch` is read in the hook's folder before the call.
    func reminder(for event: AgentEvent, tool: AgentTool, branch: String?) -> Data? {
        let issue = branch.flatMap { branch in
            IssueStore.shared.projects.values.lazy.flatMap(\.issues)
                .first { $0.branchName?.lowercased() == branch.lowercased() }?.identifier
        }
        guard AgentReminder.needed(event: event, contextOn: AgentPreferences.context(tool) && AgentPreferences.followed(tool),
                                   issue: issue, reminded: reminded.contains(event.sessionID),
                                   proposalAt: issue.flatMap { ProposalStore.shared.proposal(for: $0)?.at },
                                   sessionStart: started[event.sessionID]),
              let issue else { return nil }
        reminded.insert(event.sessionID)
        return AgentReminder.output(identifier: issue)
    }

    /// One hook call from a tool.
    func receive(_ event: AgentEvent, tool: AgentTool, at now: Date = Date()) {
        if started[event.sessionID] == nil { started[event.sessionID] = now }
        prune(at: now)
        let before = sessions[event.sessionID]
        var session = before?.applying(event, at: now) ?? AgentSession.starting(event, tool: tool, at: now)
        session.tool = tool
        sessions[event.sessionID] = session
        // The branch can change under a session: read again when it starts, is asked something, or finishes.
        let asks = ["SessionStart", "UserPromptSubmit", "Stop"].contains(event.hookEventName)
        if session.branch == nil || asks, let cwd = session.cwd { resolveBranch(of: event.sessionID, in: cwd) }
    }

    private func resolveBranch(of id: String, in cwd: String) {
        Task {
            let branch = await Task.detached(priority: .utility) { () -> String? in
                let folder = URL(fileURLWithPath: cwd, isDirectory: true)
                guard FileManager.default.fileExists(atPath: cwd) else { return nil }
                let answer = AgentLauncher.git(["rev-parse", "--abbrev-ref", "HEAD"], in: folder, timeout: 5)
                return answer.status == 0 && !answer.output.isEmpty && answer.output != "HEAD" ? answer.output : nil
            }.value
            if var session = sessions[id], session.branch != branch, branch != nil || session.branch == nil {
                session.branch = branch
                sessions[id] = session
            }
        }
    }

    /// Closed sessions leave after ten minutes; anything silent for a day is forgotten.
    private func prune(at now: Date) {
        sessions = sessions.filter { _, session in
            let silent = now.timeIntervalSince(session.heard)
            return session.state == .ended ? silent < 600 : silent < 86_400
        }
    }
}
