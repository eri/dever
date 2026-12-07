import AppKit
import SwiftUI

// How Intelligence is presented as a product (docs/on-device-ai.md, section 6): what exists is
// marked Beta; Local Intelligence is offered with what it costs. Nothing here calls a model.

/// A small word beside a title: "Beta" in lime where a feature exists and is still being proven,
/// "Coming soon" in muted ink where it does not exist yet. Text, not a control.
struct StageTag: View {
    enum Kind { case beta, comingSoon }
    let kind: Kind

    private var word: String { kind == .beta ? "Beta" : "Coming soon" }
    private var tint: Color { kind == .beta ? Soot.lime : Soot.muted }

    var body: some View {
        Text(word)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 7).frame(height: 20)
            .overlay(Capsule().strokeBorder(tint.opacity(0.55)))
            .help(kind == .beta ? IntelligenceFeature.betaMeaning : "Not in Dever yet")
            .accessibilityLabel(kind == .beta ? "Beta. \(IntelligenceFeature.betaMeaning)" : word)
    }
}

/// Settings › Intelligence, first: one switch for the whole of it, then which model writes
/// (a menu: Gemma 4, recommended, or Apple's model), then that model's own rows: Gemma 4's
/// download, or once installed what it is doing now, the memory that costs, its use since launch
/// and its files; Apple's model, the way to System Settings while it is off. Off is every use
/// off: the same answers and keys as onboarding's (`OnboardingIntelligence`).
struct ModelBlock: View {
    typealias Choice = OnboardingIntelligence.Answer
    private enum Row: Hashable { case model, download, memory, disk, systemSettings }

    @ObservedObject private var store = LocalModelStore.shared
    @ObservedObject private var status = IntelligenceStatus.shared
    @ObservedObject private var activity = LocalModelActivity.shared
    @AppStorage(IntelligenceFeature.messageSummary.settingKey) private var messages = true
    @AppStorage(IntelligenceFeature.issueSummary.settingKey) private var issues = true
    @AppStorage(IntelligenceFeature.explainFailure.settingKey) private var failures = true
    /// Gemma 4 picked while it is not on this Mac: its download row, until the user says yes.
    @State private var pending: Choice?
    /// A choice away from Gemma 4, waiting on its question.
    @State private var leaving: Choice?
    @State private var confirmingRemoval = false
    /// The in-window menu open now: the model's, or the ⋮ of memory or disk.
    @State private var openMenu: Row?
    private var menuOpen: Bool { openMenu != nil }

    private var localOffered: Bool { store.state != .notOffered }
    private var on: Bool { messages || issues || failures }
    private var choices: [Choice] { LocalModelOutlook.choices(status.availability, localOffered: localOffered) }

    /// Gemma 4 when it is installed and in use (or on its way), else Apple's model where the Mac
    /// has it, else Gemma 4 to download.
    private var current: Choice {
        if !on { return .none }
        if store.chosen { return .local }
        return status.availability != .unsupported ? .apple : .local
    }
    private var shown: Choice { on ? pending ?? current : .none }
    private var gemmaHere: Bool { store.state == .installed || store.state.isBusy || store.wanted }

    private func choose(_ choice: Choice) {
        openMenu = nil
        guard choice != shown else { return }
        if current == .local, choice != .local, gemmaHere { leaving = choice; return }
        settle(choice)
    }

    private func setOn(_ value: Bool) {
        // Back on: Gemma 4 when it is on this Mac (or is the only model), else Apple's.
        if value { settle(store.state == .installed || status.availability == .unsupported ? .local : .apple) }
        else if current == .local, gemmaHere { leaving = Choice.none }
        else { settle(.none) }
    }

    private func allOn() {
        guard !on else { return }
        for feature in IntelligenceFeature.built { IntelligencePreferences.set(feature, on: true) }
    }

    private func settle(_ choice: Choice) {
        pending = nil
        switch choice {
        case .local:
            allOn()
            if store.state == .installed { Task { await store.use(true) } }
            else if !store.wanted { pending = .local }
        case .apple:
            allOn()
            leaveGemma()
        case .none:
            for feature in IntelligenceFeature.built { IntelligencePreferences.set(feature, on: false) }
            leaveGemma()
        }
    }

    /// Gemma 4 set aside: kept on disk (its memory let go), or a download under way stopped.
    private func leaveGemma() {
        if store.state == .installed { Task { await store.use(false) } } else if store.wanted || store.state.isBusy { store.cancel() }
    }

    private func download() {
        allOn()
        pending = nil
        store.download()
    }

    private var rows: [Row] {
        switch shown {
        case .local:
            return [.model] + (store.state == .installed ? [.memory, .disk] : [.download])
        case .apple:
            return [.model] + (status.availability.fixable ? [.systemSettings] : []) + (store.state == .installed ? [.disk] : [])
        case .none:
            return store.state == .installed ? [.disk] : []
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // The one main switch, on its own: everything below follows it.
            HStack(spacing: 16) {
                Text("Enable Local Intelligence").font(.system(size: 16, weight: .semibold)).tracking(-0.2)
                    .foregroundStyle(Soot.ink)
                Spacer(minLength: 16)
                Toggle("Enable Local Intelligence", isOn: Binding(get: { on }, set: setOn))
                    .labelsHidden().toggleStyle(SwitchToggle(large: true))
            }
            .padding(.horizontal, 20)
            .frame(minHeight: 68)
            .background(Soot.surface, in: RoundedRectangle(cornerRadius: 12))
            .contentShape(Rectangle())
            .onTapGesture { setOn(!on) }
            .padding(.bottom, rows.isEmpty ? 0 : 12)
            if !rows.isEmpty {
            TimelineView(.periodic(from: .now, by: 10)) { context in
                SettingRows {
                    let rows = rows
                    ForEach(rows, id: \.self) { row in
                        self.row(row, divided: row != rows.last, now: context.date)
                    }
                }
                .motion(Motion.ui, fade: true, value: rows)
                // Drawn over the whole card, hung from the trigger: the rows after it stay under.
                .overlayPreferenceValue(MenuTriggerKey.self) { anchors in
                    GeometryReader { geo in
                        if let open = openMenu, let anchor = anchors[AnyHashable(open)] {
                            let trigger = geo[anchor]
                            let width = open == .model ? Self.menuWidth : Self.moreWidth
                            menu(open)
                                .offset(x: trigger.maxX - width, y: trigger.maxY + 6)
                                .transition(Motion.pop.combined(with: .offset(y: Motion.reduced ? 0 : -4)))
                        }
                    }
                }
            }
            // The menu hangs over what follows.
            .zIndex(menuOpen ? 1 : 0)
            .padding(.bottom, 12)
            }
            if shown == .local, store.state != .installed {
                HStack(alignment: .top, spacing: 20) {
                    ForEach(LocalModelOutlook.Promise.allCases) { promise in
                        VStack(alignment: .leading, spacing: 10) {
                            PromisePicture(promise: promise)
                            Text(promise.rawValue).font(.system(size: 13, weight: .medium)).foregroundStyle(Soot.ink)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(.bottom, 12)
            }
            if shown == .local || store.state == .installed { LocalModelTerms() }
        }
        .padding(.bottom, 24)
        .zIndex(menuOpen ? 1 : 0)
        .onAppear {
            // Captures: DEVER_SNAPSHOT_MODEL_MENU=1 (the model), memory or disk opens that menu.
            let menus: [String: Row] = ["1": .model, "memory": .memory, "disk": .disk]
            if let row = ProcessInfo.processInfo.environment["DEVER_SNAPSHOT_MODEL_MENU"].flatMap({ menus[$0] }) {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { openMenu = row }
            }
        }
        .confirmationDialog(OnboardingIntelligence.downgrade(to: leaving ?? .apple).title,
                            isPresented: Binding(get: { leaving != nil }, set: { if !$0 { leaving = nil } }),
                            presenting: leaving) { choice in
            let words = OnboardingIntelligence.downgrade(to: choice)
            Button(words.keep, role: .cancel) {}
            Button(words.confirm) { settle(choice) }
        } message: { choice in
            Text(OnboardingIntelligence.downgrade(to: choice).message)
        }
        .confirmationDialog(LocalModelOutlook.removal.title, isPresented: $confirmingRemoval) {
            Button(LocalModelOutlook.removal.confirm, role: .destructive) { Task { await store.remove() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(LocalModelOutlook.removal.message)
        }
    }

    /// "Model", what the chosen one is, and the menu that changes it.
    private var modelRow: some View {
        SettingRow(title: "Model", detail: LocalModelOutlook.choiceDetail(shown, localOffered: localOffered)) {
            Button { openMenu = openMenu == .model ? nil : .model } label: {
                HStack(spacing: 8) {
                    ModelMark(choice: shown, size: 18)
                    Text(LocalModelOutlook.label(shown)).font(.system(size: 13, weight: .medium)).lineLimit(1)
                    Spacer(minLength: 4)
                    Image(systemName: Glyph.pick.symbol).font(.system(size: 10, weight: .semibold)).foregroundStyle(Soot.muted)
                }
                .padding(.horizontal, 10)
                .frame(width: 220, height: 32)
            }
            .buttonStyle(MenuTriggerButton(open: openMenu == .model, fill: Soot.ground))
            .disabled(choices.count < 2)
            .accessibilityLabel("Model, \(LocalModelOutlook.label(shown))")
            .accessibilityHint("Shows the models")
            .keepsMenuOpen()
            .anchorPreference(key: MenuTriggerKey.self, value: .bounds) { [AnyHashable(Row.model): $0] }
            .closesOnOutsideClick(openMenu == .model) { openMenu = nil }
        }
    }

    static let menuWidth: CGFloat = 340
    static let moreWidth: CGFloat = 260

    @ViewBuilder
    private func menu(_ row: Row) -> some View {
        switch row {
        case .memory:
            MenuPanel(width: Self.moreWidth, label: "Memory") {
                MenuPanelRow(symbol: "memorychip", title: "Release memory",
                             detail: activity.phase == .asleep ? "Nothing is loaded now" : "It loads again when needed") {
                    openMenu = nil
                    Task { await Intelligence.shared.unloadLocal() }
                }
                .disabled(activity.phase == .asleep)
            }
        case .disk:
            MenuPanel(width: Self.moreWidth, label: "Disk") {
                MenuPanelRow(symbol: "folder", title: "Show in Finder") {
                    openMenu = nil
                    NSWorkspace.shared.activateFileViewerSelecting([LocalModel.root])
                }
                MenuPanelDivider()
                MenuPanelRow(symbol: Glyph.remove.symbol, title: "Remove \(LocalModel.name)…",
                             detail: "Frees \(LocalModelOutlook.size(LocalModel.size))", destructive: true) {
                    openMenu = nil
                    confirmingRemoval = true
                }
            }
        default:
            modelMenu
        }
    }

    /// The ⋮ beside memory and disk: what gives the resource back, in a menu.
    private func moreButton(_ row: Row) -> some View {
        Button { openMenu = openMenu == row ? nil : row } label: {
            Image(systemName: Glyph.more.symbol).font(.system(size: 13, weight: .semibold))
                .rotationEffect(.degrees(90))
                .frame(width: 28, height: 28)
        }
        .buttonStyle(MenuTriggerButton(open: openMenu == row, fill: Soot.ground, edge: false))
        .accessibilityLabel(row == .memory ? "Memory options" : "Disk options")
        .sootTip(row == .memory ? "Memory options" : "Disk options")
        .keepsMenuOpen()
        .anchorPreference(key: MenuTriggerKey.self, value: .bounds) { [AnyHashable(row): $0] }
        .closesOnOutsideClick(openMenu == row) { openMenu = nil }
    }

    private var modelMenu: some View {
        MenuPanel(width: Self.menuWidth, label: "Models") {
            ForEach(choices, id: \.self) { choice in
                ModelMenuRow(choice: choice, selected: choice == shown,
                             recommended: choice == .local && choices.count > 1,
                             detail: LocalModelOutlook.choiceDetail(choice, localOffered: localOffered)) { choose(choice) }
            }
        }
    }

    @ViewBuilder
    private func row(_ row: Row, divided: Bool, now: Date) -> some View {
        switch row {
        case .model:
            modelRow
        case .download:
            let words = LocalModelOutlook.describe(store.state, inUse: store.inUse)
            VStack(spacing: 0) {
                SettingRow(title: words.title, detail: words.detail, divided: false) { downloadActions }
                if let fraction { DownloadBar(fraction: fraction).padding(.bottom, 14) }
                if divided { Rectangle().fill(Soot.line).frame(height: 1) }
            }
            .motion(Motion.ui, fade: true, value: store.state)
        case .memory:
            let memory = LocalModelOutlook.memory(activity.phase, freesIn: activity.freesAt.map { $0.timeIntervalSince(now) })
            ResourceRow(title: "Memory", detail: LocalModelOutlook.memoryDetail, value: memory.value, state: memory.state,
                        divided: divided) { moreButton(.memory) }
                .motion(Motion.ui, fade: true, value: activity.phase)
        case .disk:
            ResourceRow(title: "Disk", detail: LocalModelOutlook.diskDetail, value: LocalModelOutlook.size(LocalModel.size),
                        state: store.inUse ? nil : "Not in use", divided: divided) { moreButton(.disk) }
        case .systemSettings:
            let words = OnboardingIntelligence.waiting(status.availability)
            SettingRow(title: words.title, detail: words.detail, divided: divided) {
                ExternalLink("Open System Settings", destination: IntelligenceInvitation.settingsURL, lift: Soot.ground)
            }
        }
    }

    private var fraction: Double? {
        switch store.state {
        case .downloading(let received, let total), .interrupted(let received, let total):
            total > 0 ? Double(received) / Double(total) : 0
        case .checking: 1
        default: nil
        }
    }

    @ViewBuilder
    private var downloadActions: some View {
        switch store.state {
        case .notOffered, .installed:
            EmptyView()
        case .absent:
            Button("Download") { download() }.buttonStyle(PrimaryButton(size: .panel))
        case .downloading, .checking:
            Button("Cancel") { store.cancel() }.buttonStyle(SecondaryButton())
        case .interrupted:
            HStack(spacing: 8) {
                Button("Cancel") { store.cancel() }.buttonStyle(SecondaryButton())
                Button("Resume") { download() }.buttonStyle(PrimaryButton(size: .panel))
            }
        case .noRoom, .damaged:
            Button("Try again") { download() }.buttonStyle(SecondaryButton())
        }
    }
}

/// What Gemma 4 takes of one of the Mac's resources: what it is on the left, the figure and
/// its state on the right, then the ⋮ that holds what gives it back.
private struct ResourceRow<Action: View>: View {
    let title: String
    let detail: String
    let value: String
    var state: String?
    let divided: Bool
    @ViewBuilder var action: () -> Action

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 14, weight: .medium)).foregroundStyle(Soot.ink)
                    Text(detail).font(.system(size: 12)).foregroundStyle(Soot.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 16)
                VStack(alignment: .trailing, spacing: 2) {
                    Text(value).font(.system(size: 14, weight: .medium)).foregroundStyle(Soot.ink).monospacedDigit()
                    if let state { Text(state).font(.system(size: 12)).foregroundStyle(Soot.muted) }
                }
                action()
            }
            .frame(minHeight: 60)
            .accessibilityElement(children: .contain)
            if divided { Rectangle().fill(Soot.line).frame(height: 1) }
        }
    }
}

/// At the foot of Settings › Intelligence: what Gemma 4 has written since Dever opened.
struct LocalModelUsageNote: View {
    @ObservedObject private var store = LocalModelStore.shared
    @ObservedObject private var activity = LocalModelActivity.shared

    var body: some View {
        if store.state == .installed, store.inUse {
            TimelineView(.periodic(from: .now, by: 30)) { context in
                Text(LocalModelOutlook.usage(answers: activity.answers, lastUse: activity.lastUse, now: context.date))
                    .font(.system(size: 12)).foregroundStyle(Soot.muted)
                    .padding(.leading, 16)
            }
        }
    }
}

/// Where each menu's trigger is, so that the open menu is drawn over the whole card.
private struct MenuTriggerKey: PreferenceKey {
    static var defaultValue: [AnyHashable: Anchor<CGRect>] = [:]
    static func reduce(value: inout [AnyHashable: Anchor<CGRect>], nextValue: () -> [AnyHashable: Anchor<CGRect>]) {
        value.merge(nextValue()) { $1 }
    }
}

/// A model's mark, in a small tile: Gemma 4's four-point star in its blues, the Apple logo in
/// the ink, a power glyph while none is used.
struct ModelMark: View {
    let choice: OnboardingIntelligence.Answer
    var size: CGFloat = 20

    var body: some View {
        Group {
            switch choice {
            case .local:
                Image(systemName: "sparkle").font(.system(size: size * 0.62, weight: .semibold))
                    .foregroundStyle(LinearGradient(colors: [Color(red: 0.26, green: 0.52, blue: 0.96), Color(red: 0.55, green: 0.71, blue: 0.97)],
                                                    startPoint: .bottomLeading, endPoint: .topTrailing))
            case .apple:
                Image(systemName: "apple.logo").font(.system(size: size * 0.58, weight: .medium)).foregroundStyle(Soot.ink)
            case .none:
                Image(systemName: "power").font(.system(size: size * 0.5, weight: .semibold)).foregroundStyle(Soot.muted)
            }
        }
        .frame(width: size, height: size)
        .background(Soot.surface, in: RoundedRectangle(cornerRadius: size * 0.26))
        .overlay(RoundedRectangle(cornerRadius: size * 0.26).strokeBorder(Soot.line))
        .accessibilityHidden(true)
    }
}

/// One model in the menu: its mark, its name, "Recommended" on Gemma 4, its line,
/// and a check on the one in use.
private struct ModelMenuRow: View {
    let choice: OnboardingIntelligence.Answer
    let selected: Bool
    let recommended: Bool
    let detail: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                ModelMark(choice: choice, size: 26)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(LocalModelOutlook.label(choice)).font(.system(size: 13, weight: .medium)).foregroundStyle(Soot.ink)
                        if recommended {
                            Text(LocalModelOutlook.recommended).font(.system(size: 11, weight: .semibold)).foregroundStyle(Soot.lime)
                        }
                    }
                    Text(detail).font(.system(size: 11)).foregroundStyle(Soot.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                if selected {
                    Image(systemName: "checkmark").font(.system(size: 11, weight: .semibold)).foregroundStyle(Soot.lime)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 8).padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(RowButton(lift: .surface, radius: Soot.radius))
        .accessibilityLabel(LocalModelOutlook.label(choice) + (recommended ? ", recommended" : ""))
        .accessibilityValue(selected ? "Selected" : "")
        .accessibilityHint(detail)
    }
}

/// Where it runs, that nothing leaves, and the weights' licence: under Gemma 4 in every state.
private struct LocalModelTerms: View {
    private static let symbols = ["laptopcomputer", "lock"]

    var body: some View {
        HStack(spacing: 16) {
            ForEach(LocalModelOutlook.terms.indices, id: \.self) { index in
                Label(LocalModelOutlook.terms[index], systemImage: Self.symbols[index]).labelStyle(TermLabel())
            }
            Spacer(minLength: 0)
            ExternalLink("Apache 2.0 licence", destination: LocalModelOutlook.licenceURL, tint: .muted,
                         font: .system(size: 12, weight: .semibold))
                .accessibilityHint(LocalModelOutlook.acknowledgement)
        }
    }
}

/// How much of the model is on disk: a hairline track, the received part in lime.
private struct DownloadBar: View {
    let fraction: Double

    var body: some View {
        MeterBar(fraction: fraction, tint: Soot.lime).accessibilityLabel("Downloaded")
    }
}

/// A share of something as a hairline track and its filled part; empty shows the track alone.
private struct MeterBar: View {
    let fraction: Double
    let tint: Color

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Soot.line)
                if fraction > 0 {
                    Capsule().fill(tint).frame(width: max(4, geo.size.width * min(1, fraction)))
                }
            }
        }
        .frame(height: 4)
        .motion(Motion.ui, value: fraction)
        .accessibilityElement()
        .accessibilityValue("\(Int((fraction * 100).rounded())) percent")
    }
}

private struct TermLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 5) {
            configuration.icon.font(.system(size: 11, weight: .medium))
            configuration.title.font(.system(size: 12))
        }
        .foregroundStyle(Soot.muted)
        .lineLimit(1)
    }
}

/// One promise drawn in the app's own shapes: the raw thing above (messages, an issue's text, a
/// pipeline's jobs) in hairline tones, and under it what the model will write, behind the sparkle.
private struct PromisePicture: View {
    let promise: LocalModelOutlook.Promise

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            raw.frame(height: 46, alignment: .top)
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "sparkles").font(.system(size: 10, weight: .semibold)).foregroundStyle(Soot.lime)
                VStack(alignment: .leading, spacing: 5) {
                    bar(width: 92, tone: Soot.ink.opacity(0.55))
                    bar(width: 58, tone: Soot.ink.opacity(0.55))
                }
                .padding(.top, 3)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Soot.surface, in: RoundedRectangle(cornerRadius: 10))
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private var raw: some View {
        switch promise {
        case .issue:
            // A ticket: its state and identifier, a title, then a paragraph that runs the full width.
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 5) {
                    Image(systemName: "circle.lefthalf.filled").font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Theme.chart3)
                    RoundedRectangle(cornerRadius: 2).strokeBorder(Soot.edge.opacity(0.7)).frame(width: 30, height: 9)
                }
                bar(width: 104, tone: Soot.edge.opacity(0.8), height: 7)
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(0..<3, id: \.self) { line in
                        Rectangle().fill(Soot.edge.opacity(0.3)).frame(height: 3)
                            .frame(maxWidth: line == 2 ? 70 : .infinity, alignment: .leading)
                    }
                }
            }
        case .pipeline:
            HStack(spacing: 0) {
                ForEach(0..<4, id: \.self) { step in
                    if step > 0 { Rectangle().fill(Soot.edge.opacity(0.4)).frame(width: 14, height: 1) }
                    StatusMark(step == 3 ? .failed : .done, size: .row, muted: step != 3)
                }
            }
            .frame(height: 46)
        }
    }

    private func bar(width: CGFloat, tone: Color, height: CGFloat = 5) -> some View {
        Capsule().fill(tone).frame(width: width, height: height)
    }
}
