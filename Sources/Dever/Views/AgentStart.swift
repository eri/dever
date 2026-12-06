import AppKit
import SwiftUI

/// Where a tool's desktop app is on this Mac, found by the scheme it answers, and its icon:
/// the tools' own marks come from the apps the user installed, so Dever ships none of them.
@MainActor enum AgentApps {
    private static var icons: [AgentTool: NSImage] = [:]

    static func app(_ tool: AgentTool) -> URL? {
        URL(string: "\(tool.appScheme)://").flatMap { NSWorkspace.shared.urlForApplication(toOpen: $0) }
    }

    static func icon(_ tool: AgentTool) -> NSImage? {
        if let cached = icons[tool] { return cached }
        guard let app = app(tool) else { return nil }
        let icon = NSWorkspace.shared.icon(forFile: app.path)
        icons[tool] = icon
        return icon
    }
}

/// A coding agent's mark: its app's icon, or a terminal glyph on a tile when the app is not on this Mac.
struct AgentMark: View {
    let tool: AgentTool
    var size: CGFloat = 20

    var body: some View {
        Group {
            if let icon = AgentApps.icon(tool) {
                Image(nsImage: icon).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
            } else {
                Image(systemName: "terminal").font(.system(size: size * 0.5, weight: .semibold)).foregroundStyle(Soot.muted)
                    .frame(width: size, height: size)
                    .background(Soot.ground, in: RoundedRectangle(cornerRadius: size * 0.24))
                    .overlay(RoundedRectangle(cornerRadius: size * 0.24).strokeBorder(Soot.edge))
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// Starting a coding agent on an issue, in the user's own tool, on a worktree of the issue's branch,
/// the brief filled in and not sent (docs/agents-integration.md, phase 1). Always one control: with
/// a preferred agent, a split button ("Start with <agent> | ⌄"), the chevron listing the other
/// agents and, when the caller gives one, the start without an agent; with no preferred agent and
/// a start without one, that start is the face and the chevron lists the agents; otherwise a menu.
/// The caller says what else a start does (move the issue).
struct AgentStartMenu: View {
    @EnvironmentObject var app: AppState
    @Environment(\.openSettings) private var openSettings
    @ObservedObject private var store = IssueStore.shared
    @ObservedObject private var usage = AgentUsageStore.shared
    let project: Project
    let issue: LinearIssue
    var title = "Start with"
    /// The trigger's fill: the tone of what it sits on.
    var fill: Color = Soot.surface
    /// The corner of the trigger the menu hangs from: trailing on a tile's right edge, leading in a narrow column.
    var edge: Alignment = .topTrailing
    /// On a row of a list: the split button in its quiet tone (`SecondarySegment`), a short "Start"
    /// with the agent's mark and its chevron in one tile without an edge. Its accessible name
    /// stays the full one.
    var quiet = false
    /// The view's one action: the split button in lime (`PrimarySegment`), like Add project | ⌄.
    var prominent = false
    /// Open, for the caller to raise the tile above the rows the menu hangs over.
    @Binding var open: Bool
    /// The start without an agent (move the issue, copy its branch), if the caller has one.
    var manual: ManualStart?
    /// The tool opened on `folder`.
    var started: (AgentTool, URL) -> Void = { _, _ in }
    var failed: (String) -> Void = { _ in }

    @State private var busy: AgentTool?
    @AppStorage(AgentPreferences.lastToolKey) private var lastTool = AgentTool.claudeCode.rawValue
    @AppStorage(AgentPreferences.preferredKey) private var preferred = ""
    @State private var chosenRepository: String?

    private var choice: AgentChoice { AgentChoice(stored: preferred) }
    private var repositories: [String] { app.repositories(for: project) }
    private var repositoryKey: String { "agentRepository.\(project.id.uuidString)" }
    private var repository: String? {
        let saved = chosenRepository ?? UserDefaults.standard.string(forKey: repositoryKey)
        return saved.flatMap { repositories.contains($0) ? $0 : nil } ?? repositories.first
    }
    private var branch: String? { issue.branchName.flatMap { $0.isEmpty ? nil : $0 } }
    private var ready: Bool { branch != nil && repository != nil }
    /// The agent the button starts: the chosen one, or the one with the most usage left right now.
    private var picked: AgentRecommendation.Pick? {
        switch choice {
        case .tool(let tool): return .init(tool: tool, reason: "")
        case .mostLeft:
            return AgentRecommendation.pick(usage.entries, at: Date(), fallback: AgentTool(rawValue: lastTool) ?? .claudeCode)
        case .ask, .unset: return nil
        }
    }
    /// The tools the menu lists: all of them, the one started last first; with a button, the others.
    private var listed: [AgentTool] {
        let all = AgentTool.allCases.sorted { a, _ in a.rawValue == lastTool }
        if let mine = picked?.tool { return all.filter { $0 != mine } }
        return all
    }

    private var height: CGFloat { quiet ? 28 : ButtonSize.panel.height }
    private var font: Font { .system(size: quiet ? 13 : 14, weight: prominent ? .semibold : .medium) }
    /// The face is the start without an agent: no agent is preferred, and the caller has one.
    private var manualFace: ManualStart? { picked == nil ? manual : nil }
    /// "Start with": on a quiet trigger the mark says the rest.
    private var verb: String { quiet ? (title.split(separator: " ").first.map(String.init) ?? title) : title }

    var body: some View {
        HStack(spacing: 0) {
            if let picked {
                let tool = picked.tool
                Button { start(tool) } label: {
                    HStack(spacing: quiet ? 6 : 8) {
                        AgentMark(tool: tool, size: quiet ? 16 : 18)
                        Text(busy.map { "Opening \($0.label)…" } ?? (quiet ? verb : "\(title) \(tool.label)")).lineLimit(1)
                        // Out of room, or nearly: said on the button, in words in its tooltip.
                        if usage.entries[tool]?.usage?.tight(at: Date()) == true {
                            StatusMark(.warning).accessibilityHidden(false).accessibilityLabel("Little usage left")
                        }
                    }
                    .font(font)
                    .padding(.leading, quiet ? 8 : 10).padding(.trailing, quiet ? 10 : 14)
                }
                .buttonStyle(Segment(prominent: prominent, open: false))
                .disabled(busy != nil || !ready)
                .accessibilityLabel("\(title) \(tool.label)")
                .help([choice == .mostLeft ? "\(tool.label) has the most usage left: \(picked.reason)" : nil,
                       branch.map { "Opens \(tool.label) on a worktree of \($0), the brief filled in and not sent" } ?? "Linear gives no branch for this issue",
                       usage.entries[tool]?.usage.map { "\(tool.label): \($0.line(at: Date()))" }].compactMap { $0 }.joined(separator: "\n"))
                hairline
                chevron(label: "\(title) another agent", help: manual == nil ? "Another agent, this time" : "Another agent, or without one")
            } else if let manualFace {
                Button(action: manualFace.action) {
                    Text(manualFace.title).lineLimit(1)
                        .font(font)
                        .padding(.horizontal, quiet ? 10 : 14)
                }
                .buttonStyle(Segment(prominent: prominent, open: false))
                .help(manualFace.help)
                hairline
                chevron(label: "\(title) a coding agent", help: "Start with a coding agent")
            } else {
                HStack(spacing: 6) {
                    Text(busy.map { "Opening \($0.label)…" } ?? (quiet ? verb : "\(title) an agent")).lineLimit(1)
                    chevronGlyph
                }
                .font(font)
                .padding(.horizontal, quiet ? 10 : 14)
                .modifier(Trigger(open: open, label: "\(title) a coding agent", hint: "Shows the agents", style: Segment(prominent: prominent, open: open)) { set(!open) })
                .disabled(busy != nil)
            }
        }
        .modifier(Track(quiet: quiet, prominent: prominent, open: open, fill: fill, height: height))
        .overlay(alignment: edge) {
            if open {
                menu
                    .offset(y: height + 6)
                    .transition(Motion.pop.combined(with: .offset(y: Motion.reduced ? 0 : -4)))
            }
        }
        // Above the siblings drawn after it, which the menu hangs over.
        .zIndex(open ? 1 : 0)
        .closesOnOutsideClick(open) { set(false) }
        // What is left of each plan, read when the control shows and when its menu opens, within the budget.
        .task(id: open) { await usage.refresh() }
        .onAppear {
            if ProcessInfo.processInfo.environment["DEVER_SNAPSHOT_AGENT_MENU"] == "1" {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { set(true) }
            }
        }
    }

    private var chevronGlyph: some View {
        Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold))
            .foregroundStyle(prominent ? Soot.limeInk : Soot.muted)
            .rotationEffect(.degrees(open ? 180 : 0))
            .motion(Motion.ui, value: open)
            .accessibilityHidden(true)
    }

    /// The hairline between the two parts of the split button.
    private var hairline: some View {
        Rectangle().fill(prominent ? Soot.limeInk.opacity(0.28) : Soot.ink.opacity(0.14))
            .frame(width: 1, height: quiet ? 14 : 18)
            .accessibilityHidden(true)
    }

    /// The split button's second part: the other ways to start.
    private func chevron(label: String, help: String) -> some View {
        chevronGlyph
            .frame(width: quiet ? 26 : 32)
            .modifier(Trigger(open: open, label: label, hint: "Shows the other ways to start", style: Segment(prominent: prominent, open: open)) { set(!open) })
            .disabled(busy != nil)
            .help(help)
    }

    /// The button that opens the menu.
    private struct Trigger: ViewModifier {
        let open: Bool
        let label: String
        let hint: String
        let style: Segment
        let action: () -> Void
        func body(content: Content) -> some View {
            Button(action: action) { content }
                .buttonStyle(style)
                .keepsMenuOpen()
                .accessibilityLabel(label)
                .accessibilityHint(hint)
                .accessibilityAddTraits(open ? .isSelected : [])
        }
    }

    /// A part of the split button: lime when it is the view's one action, quiet otherwise.
    private struct Segment: ButtonStyle {
        let prominent: Bool
        let open: Bool
        func makeBody(configuration: Configuration) -> some View {
            if prominent { PrimarySegment(open: open).makeBody(configuration: configuration) }
            else { SecondarySegment(open: open).makeBody(configuration: configuration) }
        }
    }

    /// The tile the parts share: lime for the view's one action; a ground or surface tile with no
    /// edge on a row of a list; the same tile with an edge (lime while the menu is open) where it
    /// stands alone.
    private struct Track: ViewModifier {
        let quiet: Bool
        let prominent: Bool
        let open: Bool
        let fill: Color
        let height: CGFloat
        func body(content: Content) -> some View {
            content
                .foregroundStyle(prominent ? Soot.limeInk : Soot.ink)
                .frame(height: height)
                .background(prominent ? Soot.lime : fill, in: RoundedRectangle(cornerRadius: Soot.radius))
                .clipShape(RoundedRectangle(cornerRadius: Soot.radius))
                .overlay {
                    if !quiet && !prominent {
                        RoundedRectangle(cornerRadius: Soot.radius)
                            .strokeBorder(open ? Soot.lime : Soot.edge, lineWidth: open ? 2 : 1)
                            .allowsHitTesting(false)
                    }
                }
        }
    }

    private func set(_ value: Bool) { Motion.run(Motion.ui, fade: true) { open = value } }

    private var menu: some View {
        // Few words: the agents by name, and a second line only for what changes the choice.
        MenuPanel(width: 220, label: "\(title) a coding agent") {
            if branch == nil {
                MenuPanelHead(title: "No branch in Linear for this issue")
            } else if choice == .unset {
                MenuPanelHead(title: "Which agent do you use?")
            }
            ForEach(listed) { tool in
                MenuPanelRow(agent: tool, title: tool.label, detail: shortage(tool)) {
                    if choice == .unset { preferred = AgentChoice.tool(tool).stored }
                    start(tool)
                }
                .disabled(!ready)
            }
            if choice == .unset {
                MenuPanelRow(symbol: "questionmark", title: "Ask me each time") {
                    preferred = AgentChoice.ask.stored
                }
            }
            if let manual, picked != nil {
                MenuPanelDivider()
                MenuPanelRow(symbol: Glyph.goTo.symbol, title: manual.menuTitle) {
                    set(false)
                    manual.action()
                }
            }
            if repositories.count > 1 {
                MenuPanelDivider()
                ForEach(repositories, id: \.self) { name in
                    MenuPanelRow(symbol: name == repository ? "checkmark" : "shippingbox", title: name) {
                        chosenRepository = name
                        UserDefaults.standard.set(name, forKey: repositoryKey)
                    }
                }
            }
            MenuPanelDivider()
            MenuPanelRow(symbol: "gearshape", title: "Agent settings") {
                set(false)
                openSettings()
                // Settings listens once it is on screen.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                    NotificationCenter.default.post(name: .showSettingsSection, object: SettingsView.Section.agents.rawValue)
                }
            }
        }
    }

    /// Under an agent's name, only when its plan is nearly spent or spent: "12% left", "Limit reached".
    private func shortage(_ tool: AgentTool) -> String? {
        let now = Date()
        guard let reading = usage.entries[tool]?.usage, reading.tight(at: now) else { return nil }
        if reading.limitReached { return "Limit reached" }
        return reading.live(at: now).first.map { "\($0.leftPercent)% left" }
    }

    private func start(_ tool: AgentTool) {
        set(false)
        // The first start on a repository asks where its clone is; Dever remembers it.
        if let repository, AgentPreferences.clone(of: repository) == nil {
            guard let folder = AgentFolderPanel.choose(clone: repository) else { return }
            do { try AgentLauncher.register(folder, as: repository) } catch { return failed(error.localizedDescription) }
        }
        busy = tool
        Task {
            defer { busy = nil }
            // The description makes the brief; without it (Linear unreachable) the title and the link still do.
            let detail = try? await store.detail(issue.id, updatedAt: issue.updatedAt, app: app)
            do {
                let folder = try await AgentLauncher.start(tool: tool, issue: issue, detail: detail ?? store.cachedDetail(issue.id),
                                                           repository: repository)
                usage.markDirty(tool)
                started(tool, folder)
            } catch {
                failed(error.localizedDescription)
            }
        }
    }
}

/// A start without an agent, offered beside the agents: its words on the button and in the menu,
/// its tooltip, and what it does.
struct ManualStart {
    var title: String
    var menuTitle: String
    var help: String
    var action: () -> Void
}

/// The folder pickers of the agents: a repository's clone, or a folder to look for clones in.
enum AgentFolderPanel {
    @MainActor private static func choose(message: String, prompt: String) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = prompt
        panel.message = message
        return panel.runModal() == .OK ? panel.url : nil
    }

    /// Where `repository` is cloned on this Mac.
    @MainActor static func choose(clone repository: String) -> URL? {
        choose(message: "Where is \(repository) cloned on this Mac? Dever asks once per repository.", prompt: "Use this clone")
    }

    /// A folder to search for the projects' clones.
    @MainActor static func chooseSearchFolder() -> URL? {
        choose(message: "Dever looks for your projects' clones in this folder, three levels deep.", prompt: "Look here")
    }
}
