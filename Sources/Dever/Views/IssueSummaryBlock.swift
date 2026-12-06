import SwiftUI

/// Where a long issue stands and what is left to settle, written by Local Intelligence, at the
/// head of the Description card (docs/on-device-ai.md, 5.5). The description stays where it is,
/// readable at once (rule 6); nothing shows for a short issue, without Local Intelligence, or
/// when the model had nothing to say.
struct IssueSummaryBlock: View {
    let detail: LinearIssueDetail
    @ObservedObject private var status = IntelligenceStatus.shared
    @ObservedObject private var store = IntelligenceStore.shared

    private var subject: IntelligenceStore.Subject { IssueSummary.subject(detail.id) }

    var body: some View {
        let offered = status.offers(.issueSummary)
        Group {
            if offered, store.text(subject) != nil || store.isWriting(subject) {
                GeneratedBlock(text: store.text(subject), writing: store.isWriting(subject))
                    .padding(.bottom, 14)
            }
        }
        .task(id: "\(IssueSummary.version(detail))|\(offered)") {
            guard offered else { return store.drop(subject) }
            guard let input = IssueSummary.input(detail, languageCode: { IntelligencePreferences.language(forSummaryOf: $0) }) else {
                return store.drop(subject)
            }
            store.want(subject, version: IssueSummary.version(detail)) { try await IssueSummary.write(input) }
        }
    }
}
