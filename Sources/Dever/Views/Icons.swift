import SwiftUI

// The icon system: a state is one round mark, an object or an action is one outline glyph.
// Inventory and reasoning: docs/reviews/icons.md. Every state in both modes:
// DEVER_SNAPSHOT_GALLERY=1 writes icons-dark.png and icons-light.png.

/// What a state means to the viewer, as a colour: one colour, one meaning. Lime is not here: it
/// is the action colour (`Soot.lime`), never a state.
enum StatusTone: CaseIterable {
    /// Done and verified: checks pass, shipped, live, ready to merge, an agent finished.
    case success
    /// Broken or past due: checks fail, a preview is down, a due date passed.
    case failure
    /// The viewer's move: an agent asks, changes are requested, a review is asked of them, a
    /// ticket to move, a long wait.
    case attention
    /// Moving without the viewer: waiting for a review, running, deploying, an agent at work.
    case active
    /// Started, no verdict yet: in progress without a pull request.
    case started
    /// Nothing to say yet: to do, draft, blocked, absent, not linked; and any state that is old.
    case neutral

    var color: Color {
        switch self {
        case .success: Theme.positive
        case .failure: Theme.negative
        case .attention: Theme.chart3
        case .active: Theme.chart2
        case .started: Soot.ink
        case .neutral: Soot.muted
        }
    }
}

/// Every state the app draws, each with its one round symbol and its tone. A screen maps its own
/// states onto these; it never names a status symbol itself.
enum StatusGlyph: CaseIterable {
    case done, failed, alert, warning, question, changesRequested, move, quiet, review
    case waiting, working, started, draft, blocked, todo, absent, unlinked

    var symbol: String {
        switch self {
        case .done: "checkmark.circle.fill"
        case .failed: "xmark.circle.fill"
        case .alert, .warning: "exclamationmark.circle.fill"
        case .question: "questionmark.circle.fill"
        case .changesRequested: "arrow.uturn.backward.circle.fill"
        case .move: "arrow.right.circle.fill"
        case .quiet: "moon.circle.fill"
        case .review: "eye.circle.fill"
        case .waiting: "hourglass.circle.fill"
        case .working: "ellipsis.circle.fill"
        case .started: "circle.lefthalf.filled"
        case .draft: "pencil.circle.fill"
        case .blocked: "lock.circle.fill"
        case .todo: "circle"
        case .absent: "circle.dashed"
        case .unlinked: "link.circle"
        }
    }

    var tone: StatusTone {
        switch self {
        case .done: .success
        case .failed, .alert: .failure
        case .warning, .question, .changesRequested, .move, .quiet, .review: .attention
        case .waiting, .working: .active
        case .started: .started
        case .draft, .blocked, .todo, .absent, .unlinked: .neutral
        }
    }

    /// The gallery's word for it; screens say their own words beside the mark.
    var word: String {
        switch self {
        case .done: "Done"
        case .failed: "Failed"
        case .alert: "Needs attention"
        case .warning: "Waiting too long"
        case .question: "Asks you"
        case .changesRequested: "Changes requested"
        case .move: "To move"
        case .quiet: "Quiet"
        case .review: "Your review"
        case .blocked: "Blocked"
        case .waiting: "Waiting"
        case .working: "Working"
        case .started: "Started"
        case .draft: "Draft"
        case .todo: "To do"
        case .absent: "Absent"
        case .unlinked: "Not linked"
        }
    }
}

/// Three sizes, none under 15 pt: below 14 the symbol inside the circle (a clock, an arrow, a
/// lock) stops reading on a 1x display, and one point more keeps it easy everywhere.
enum StatusSize: CaseIterable {
    /// Inside a line of text, a chip or a badge.
    case inline
    /// At the head of a list row.
    case row
    /// The one state of a tile or a summary (the issue to start with, "All shipped"): it leads the card.
    case large

    var points: CGFloat {
        switch self {
        case .inline: 15
        case .row: 18
        case .large: 28
        }
    }
}

/// A state as its round mark, always beside its word (the mark is hidden from VoiceOver: the
/// word says it). `muted` draws it in the neutral tone: a state that is old (never drawn as
/// current once old), or history stepped back (a shipped issue, a project done long ago).
struct StatusMark: View {
    let glyph: StatusGlyph
    var size: StatusSize = .inline
    var muted = false

    init(_ glyph: StatusGlyph, size: StatusSize = .inline, muted: Bool = false) {
        self.glyph = glyph
        self.size = size
        self.muted = muted
    }

    var body: some View {
        Image(systemName: glyph.symbol)
            .font(.system(size: size.points, weight: .semibold))
            .foregroundStyle(muted ? StatusTone.neutral.color : glyph.tone.color)
            .frame(width: size.points + 2, height: size.points + 2)
            .accessibilityHidden(true)
    }
}

/// Objects and actions: outline, one colour (ink or muted), at the size and weight of the label
/// beside them. One object, one glyph; one glyph, one object.
enum Glyph: String, CaseIterable {
    // Actions
    case refresh = "arrow.clockwise"
    case edit = "pencil"
    case viewOptions = "slider.horizontal.3"
    case markDone = "checkmark.circle"
    case reopen = "arrow.uturn.backward"
    case remove = "trash"
    case pin = "pin"
    case copy = "doc.on.doc"
    case protect = "lock.shield"
    case add = "plus"
    case more = "ellipsis"
    case expand = "arrow.up.left.and.arrow.down.right"
    case close = "xmark"
    // Navigation
    case openElsewhere = "arrow.up.right"
    case goTo = "arrow.right"
    case back = "chevron.left"
    case disclose = "chevron.right"
    case menu = "chevron.down"
    case pick = "chevron.up.chevron.down"
    case search = "magnifyingglass"
    // Objects
    case overview = "square.grid.2x2"
    case agents = "terminal"
    case repository = "shippingbox"
    case pullRequest = "arrow.triangle.pull"
    case merged = "arrow.triangle.merge"
    case branch = "arrow.triangle.branch"
    case staging = "testtube.2"
    case preview = "globe"
    case channel = "number"
    case mention = "at"
    case intelligence = "sparkles"
    case dueDate = "calendar"
    case unassigned = "person.crop.circle.badge.questionmark"
    case thisMac = "laptopcomputer"
    case local = "lock"
    case appearance = "paintpalette"
    case offline = "wifi.slash"
    case usageLeft = "gauge.with.needle"
    case askEachTime = "questionmark.bubble"
    case why = "info.circle"
    // The release week
    case freeze = "snowflake"
    case approve = "hand.thumbsup"
    case ship = "paperplane"
    case release = "tag"

    var symbol: String { rawValue }

    /// The gallery's word for it.
    var word: String {
        switch self {
        case .refresh: "Refresh"
        case .edit: "Edit"
        case .viewOptions: "View options"
        case .markDone: "Mark as done"
        case .reopen: "Reopen"
        case .remove: "Remove"
        case .pin: "Pin"
        case .copy: "Copy"
        case .add: "Add"
        case .more: "More"
        case .expand: "Expand"
        case .protect: "Protect"
        case .close: "Close"
        case .openElsewhere: "Open in another app"
        case .goTo: "Go to"
        case .back: "Back"
        case .disclose: "Show more"
        case .menu: "Open a menu"
        case .pick: "Pick"
        case .search: "Search"
        case .overview: "Overview"
        case .agents: "Agents"
        case .repository: "Repository"
        case .pullRequest: "Pull request"
        case .merged: "Merged"
        case .branch: "Branch"
        case .staging: "Staging"
        case .preview: "Preview"
        case .channel: "Channel"
        case .mention: "Mention"
        case .intelligence: "Intelligence"
        case .dueDate: "Due date"
        case .unassigned: "Unassigned"
        case .thisMac: "On this Mac"
        case .local: "Stays local"
        case .appearance: "Appearance"
        case .offline: "Offline"
        case .usageLeft: "Usage left"
        case .askEachTime: "Ask each time"
        case .why: "Why"
        case .freeze: "Stop merging"
        case .approve: "Go"
        case .ship: "Production"
        case .release: "Release"
        }
    }
}

// MARK: - Gallery

/// Every state at every size and every object, dark and light: captured by
/// `DEVER_SNAPSHOT_GALLERY=1` to `icons-dark.png` and `icons-light.png`.
struct IconGallery: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            Text("Icons").font(.system(size: 24, weight: .semibold)).tracking(-0.6).foregroundStyle(Soot.ink)
            Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 10) {
                GridRow {
                    Text("State").frame(width: 150, alignment: .leading)
                    ForEach(StatusSize.allCases, id: \.self) { s in Text("\(Int(s.points)) pt") }
                    Text("Old")
                    Text("Tone")
                }
                .font(.system(size: 12, weight: .semibold)).foregroundStyle(Soot.muted)
                ForEach(StatusGlyph.allCases, id: \.self) { g in
                    GridRow {
                        Text(g.word).font(.system(size: 13)).foregroundStyle(Soot.ink)
                        ForEach(StatusSize.allCases, id: \.self) { s in StatusMark(g, size: s) }
                        StatusMark(g, muted: true)
                        Text(verbatim: "\(g.tone)").font(.system(size: 12, design: .monospaced)).foregroundStyle(Soot.muted)
                    }
                }
            }
            Text("Objects and actions").font(.system(size: 16, weight: .semibold)).foregroundStyle(Soot.ink)
            // A plain grid: a lazy one under-reports its height to the capture window.
            Grid(alignment: .leading, horizontalSpacing: 28, verticalSpacing: 12) {
                ForEach(Array(stride(from: 0, to: Glyph.allCases.count, by: 4)), id: \.self) { start in
                    GridRow {
                        ForEach(Glyph.allCases[start..<min(start + 4, Glyph.allCases.count)], id: \.self) { g in
                            HStack(spacing: 8) {
                                Image(systemName: g.symbol).font(.system(size: 13, weight: .medium)).foregroundStyle(Soot.ink).frame(width: 18)
                                Text(g.word).font(.system(size: 13)).foregroundStyle(Soot.ink)
                            }
                            .frame(width: 170, alignment: .leading)
                        }
                    }
                }
            }
            Text("Logos").font(.system(size: 16, weight: .semibold)).foregroundStyle(Soot.ink)
            HStack(spacing: 20) {
                ForEach(ServiceKind.allCases, id: \.self) { s in
                    HStack(spacing: 8) { BrandLogo(service: s, size: 18); Text(s.label).font(.system(size: 13)) }
                        .foregroundStyle(Soot.ink)
                }
            }
        }
        .padding(32)
        .background(Soot.ground)
    }
}
