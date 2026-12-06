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

/// Local Intelligence in Settings: what it is, two small pictures of what it does, the download
/// row in each of its states (the one control), and its terms.
struct LocalIntelligenceBlock: View {
    @ObservedObject private var store = LocalModelStore.shared
    /// This Mac shortens messages with Apple's model today (or would, once it is on).
    var today = true

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(LocalModelOutlook.title).font(.system(size: 16, weight: .semibold)).tracking(-0.2)
                .foregroundStyle(Soot.ink)
                .accessibilityAddTraits(.isHeader)
                .padding(.bottom, 6)
            Text(LocalModelOutlook.lead(today: today)).font(.system(size: 13)).foregroundStyle(Soot.muted)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 16)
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
            .padding(.bottom, 16)
            SettingRows {
                let words = LocalModelOutlook.describe(store.state, inUse: store.inUse)
                VStack(spacing: 0) {
                    SettingRow(title: words.title, detail: words.detail, divided: false) { actions }
                    if let fraction { DownloadBar(fraction: fraction).padding(.bottom, 14) }
                }
                .motion(Motion.ui, fade: true, value: store.state)
            }
            .padding(.bottom, 12)
            HStack(spacing: 16) {
                ForEach(LocalModelOutlook.terms.indices, id: \.self) { index in
                    Label(LocalModelOutlook.terms[index], systemImage: Self.termSymbols[index]).labelStyle(TermLabel())
                }
                Spacer(minLength: 0)
                ExternalLink("Apache 2.0 licence", destination: LocalModelOutlook.licenceURL, tint: .muted,
                             font: .system(size: 12, weight: .semibold))
                    .accessibilityHint(LocalModelOutlook.acknowledgement)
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
    private var actions: some View {
        switch store.state {
        case .notOffered:
            EmptyView()
        case .absent:
            Button("Download") { store.download() }.buttonStyle(PrimaryButton(size: .panel))
        case .downloading, .checking:
            Button("Cancel") { store.cancel() }.buttonStyle(SecondaryButton())
        case .interrupted:
            HStack(spacing: 8) {
                Button("Cancel") { store.cancel() }.buttonStyle(SecondaryButton())
                Button("Resume") { store.download() }.buttonStyle(PrimaryButton(size: .panel))
            }
        case .noRoom, .damaged:
            Button("Try again") { store.download() }.buttonStyle(SecondaryButton())
        case .installed where !store.inUse:
            HStack(spacing: 8) {
                Button("Remove") { Task { await store.remove() } }.buttonStyle(DestructiveButton())
                Button("Use it") { Task { await store.use(true) } }.buttonStyle(PrimaryButton(size: .panel))
            }
        case .installed:
            Button("Remove") { Task { await store.remove() } }.buttonStyle(DestructiveButton())
        }
    }

    private static let termSymbols = ["laptopcomputer", "lock"]
}

/// How much of the model is on disk: a hairline track, the received part in lime.
private struct DownloadBar: View {
    let fraction: Double

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Soot.line)
                Capsule().fill(Soot.lime).frame(width: max(4, geo.size.width * min(1, fraction)))
            }
        }
        .frame(height: 4)
        .motion(Motion.ui, value: fraction)
        .accessibilityElement()
        .accessibilityLabel("Downloaded")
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
