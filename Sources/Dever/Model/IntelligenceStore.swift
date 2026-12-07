import AppKit
import Foundation

// What the Mac's model wrote, for the whole app's lifetime. In memory, with one exception: the
// summary of a long message is also kept on disk until its message is read or it grows old, so
// that it is not written again at every launch (`SummaryCache`; docs/on-device-ai.md, rule 3).
// Views read this store; they never call the model themselves.

/// One use of the model. Each has its own switch in Settings › Intelligence, on by default.
enum IntelligenceFeature: String, CaseIterable, Identifiable, Sendable {
    case messageSummary, detectedMentions, issueSummary, explainFailure
    var id: String { rawValue }

    var title: String {
        switch self {
        case .messageSummary: "Long messages"
        case .detectedMentions: "Detected mentions"
        case .issueSummary: "Issue summary"
        case .explainFailure: "Explain a failure"
        }
    }

    /// One line under the title, only where the title does not say it.
    var detail: String? {
        switch self {
        case .messageSummary: "A summary in their place, the original one click away"
        case .detectedMentions: "Someone speaks of you without an @"
        case .issueSummary: "Where a long issue stands"
        default: nil
        }
    }

    enum Group: String, CaseIterable, Identifiable {
        case summaries = "Summaries", pipelines = "Pipelines"
        var id: String { rawValue }
        var features: [IntelligenceFeature] { IntelligenceFeature.allCases.filter { $0.group == self } }
    }

    var group: Group {
        switch self {
        case .messageSummary, .detectedMentions, .issueSummary: .summaries
        case .explainFailure: .pipelines
        }
    }

    var settingKey: String { "intelligence.\(rawValue)" }

    /// How far a feature is trusted. Beta: it runs on this Mac, it can be wrong, and the original
    /// is one click away; Settings says so (`betaMark`). A feature leaves beta here, case by case.
    enum Maturity: Sendable { case beta, settled }

    var maturity: Maturity { .beta }

    /// Where Settings › Intelligence says "Beta" for the features it lists: once beside the
    /// page's title while all of them are, on each row once some have left beta.
    enum BetaMark: Equatable, Sendable { case none, page, rows }

    static func betaMark(among shown: some Collection<IntelligenceFeature>) -> BetaMark {
        let beta = shown.filter { $0.maturity == .beta }.count
        return beta == 0 ? .none : beta == shown.count ? .page : .rows
    }

    /// What "Beta" means here, in short sentences.
    static let betaMeaning = "Runs on this Mac. It can be wrong. The original is always one click away."

    /// Under the page's title: what Intelligence is for, then what Beta means.
    static let purpose = "Dever reads the long parts for you, on this Mac."
    static let betaHeadline = purpose + " It can be wrong. The original is always one click away."

    /// The features that exist in this build. A feature not listed has no switch, no interface
    /// and no invitation; each phase of docs/on-device-ai.md adds its own here.
    static let built: Set<IntelligenceFeature> = [.messageSummary, .explainFailure, .issueSummary]

    /// Built, or shown for a capture (`DEVER_SNAPSHOT_INTELLIGENCE`).
    static var shipped: Set<IntelligenceFeature> {
        IntelligenceStatus.snapshotOverride == nil ? built : Set(allCases)
    }
}

/// How Local Intelligence, the model Dever downloads (docs/local-model-benchmark.md, section 9),
/// is offered and described. Nothing here runs a model or touches its files (`LocalModelStore`).
enum LocalModelOutlook {
    /// Offered only on Apple silicon with 16 GB or more (`LocalModel.offered`).
    static func offered(memory: UInt64 = ProcessInfo.processInfo.physicalMemory,
                        appleSilicon: Bool = LocalModel.appleSilicon) -> Bool {
        LocalModel.offered(memory: memory, appleSilicon: appleSilicon)
    }

    /// What it brings, in the user's terms; the order of the pictures in Settings. The channel
    /// catch-up stays dropped whatever the model (on-device-ai.md, 5.1).
    enum Promise: String, CaseIterable, Identifiable, Sendable {
        case issue = "A long issue, summed up"
        case pipeline = "A failed pipeline, explained"
        var id: String { rawValue }
    }

    static let title = "Local Intelligence"
    /// What it is and why it is worth a download, never "larger": that reads as "heavier on my Mac".
    static func lead(today: Bool) -> String {
        "A second model, downloaded once, that runs on this Mac. It sums up long issues"
            + (today ? ", and takes over long messages and failed pipelines from Apple's model." : ", shortens long messages and explains failed pipelines.")
    }
    static let terms = ["Runs entirely on this Mac", "Nothing leaves it"]

    /// What the user is told before the download (local-model-benchmark.md, section 7): what it
    /// is and where it comes from, its size, its memory, its power, and that it goes at will.
    static var source: String {
        // Not "by Google": beside a download it reads as "your data goes to Google". The maker
        // is credited in `acknowledgement`, with the licence.
        "\(LocalModel.name) · open model · \(size(LocalModel.size))"
    }
    /// The licence the weights are published under (local-model-benchmark.md, section 2).
    static let acknowledgement = "Gemma 4 is made by Google and published under the Apache 2.0 licence."
    static let licenceURL = URL(string: "https://www.apache.org/licenses/LICENSE-2.0")!
    static let cost = "From Hugging Face, once. While it writes it uses about 4.5 GB of memory and some power; idle, nothing. Remove it at any time."

    /// "5.2 GB", "340 MB": in the app's English whatever the Mac's language, as Finder counts.
    static func size(_ bytes: Int64) -> String {
        let value = Double(bytes)
        return value >= 1e9 ? String(format: "%.1f GB", value / 1e9) : String(format: "%.0f MB", max(1, value / 1e6))
    }

    /// The row's words for each state of the download: a title, and a line under it.
    static func describe(_ state: LocalModelStore.State, inUse: Bool = true) -> (title: String, detail: String) {
        if state == .installed, !inUse {
            return ("\(LocalModel.name) · installed, not in use", "Kept on this Mac, \(size(LocalModel.size)) on disk. Apple's model does the work meanwhile, where it runs.")
        }
        switch state {
        case .notOffered, .absent:
            return (source, cost)
        case .downloading(let received, let total):
            return ("Downloading · \(size(received)) of \(size(total))", "It goes on in the background. Features move to it when it is ready.")
        case .checking:
            return ("Checking the download", "Making sure every file is the one published.")
        case .interrupted(let received, let total):
            return ("Paused at \(size(received)) of \(size(total))", "The connection dropped or Dever quit. What came is kept.")
        case .noRoom(let needed):
            return ("Not enough free space", "\(size(needed)) more must be free on this Mac's disk.")
        case .damaged:
            return ("The download was damaged", "A file did not match the published one and was deleted.")
        case .installed:
            return ("\(LocalModel.name) · installed", "Uses about 4.5 GB of memory while it writes; idle, nothing. \(size(LocalModel.size)) on disk.")
        }
    }

    // MARK: The model

    /// The models Settings offers, in order: Gemma 4 where it is offered, then Apple's model where
    /// the Mac has it (now or after System Settings). Whether any is used is the switch above them.
    static func choices(_ availability: IntelligenceAvailability, localOffered: Bool) -> [OnboardingIntelligence.Answer] {
        (localOffered ? [.local] : []) + (availability != .unsupported ? [.apple] : [])
    }

    static func label(_ choice: OnboardingIntelligence.Answer) -> String {
        switch choice {
        case .local: "Gemma 4"
        case .apple: "Apple Intelligence"
        case .none: "Off"
        }
    }

    /// A model's line, in the menu and under "Model".
    static func choiceDetail(_ choice: OnboardingIntelligence.Answer, localOffered: Bool) -> String {
        switch choice {
        case .local: "On this Mac, downloaded once. The most accurate."
        case .apple where localOffered: "Built into macOS. Less accurate, no long issues."
        case .apple: "Built into macOS, no download."
        case .none: "Nothing is summed up or explained."
        }
    }

    /// Gemma 4 is recommended where it is offered beside Apple's model.
    static let recommended = "Recommended"
    /// Why, from docs/local-model-benchmark.md, section 1, in the user's terms.
    static let recommendation = "On 31 real cases, Gemma 4 was fully useful in 22 and stated something false in 2; Apple's model in 4 and 9. It also reads long issues, which Apple's model cannot."

    /// Why a feature's switch is greyed under the chosen model; nil when that model runs it.
    static func blocked(_ feature: IntelligenceFeature, system: IntelligenceAvailability,
                        local: IntelligenceAvailability) -> String? {
        guard Intelligence.route(feature, system: system, local: local) == nil else { return nil }
        return feature == .issueSummary ? "Needs Gemma 4" : "Needs a model that runs on this Mac"
    }

    // MARK: Installed

    /// The model's state in words, with its mark: what it does now and what that costs.
    struct Activity: Equatable {
        var title: String
        var detail: String
        var glyph: StatusGlyph
        /// Drawn grey: nothing under way.
        var muted: Bool
    }

    static let memoryWhileLoaded: Int64 = 4_500_000_000

    static func activity(_ phase: LocalModelActivity.Phase, inUse: Bool, freesIn: TimeInterval? = nil) -> Activity {
        guard inUse else {
            return Activity(title: "Not in use", detail: "Apple's model does the work meanwhile, where it runs.", glyph: .absent, muted: true)
        }
        switch phase {
        case .asleep:
            return Activity(title: "Asleep", detail: "No memory used. It wakes in a few seconds when something needs it.", glyph: .quiet, muted: true)
        case .loading:
            return Activity(title: "Waking up", detail: "Loading into memory, a few seconds.", glyph: .waiting, muted: false)
        case .ready:
            let when = freesIn.map { $0 < 60 ? "in under a minute" : "in \(Int(($0 / 60).rounded(.up))) min" } ?? "soon"
            return Activity(title: "Ready", detail: "In memory, let go \(when) without use.", glyph: .done, muted: false)
        case .writing:
            return Activity(title: "Writing", detail: "Working on an answer now.", glyph: .working, muted: false)
        }
    }

    /// The memory it holds now, beside the Mac's: "4.5 GB of 32 GB", "None of 32 GB".
    static func memory(_ phase: LocalModelActivity.Phase, inUse: Bool, physical: UInt64) -> (used: Int64, words: String) {
        let used: Int64 = inUse && phase != .asleep ? memoryWhileLoaded : 0
        let total = "\(Int((Double(physical) / 1_073_741_824).rounded())) GB"
        return (used, used == 0 ? "None of \(total)" : "\(size(used)) of \(total)")
    }

    /// Use since launch: "12 answers · last 4 min ago", "Not used since Dever opened".
    static func usage(answers: Int, lastUse: Date?, now: Date = .now) -> String {
        guard answers > 0, let lastUse else { return "Not used since Dever opened" }
        let seconds = max(0, now.timeIntervalSince(lastUse))
        let ago = seconds < 60 ? "just now"
            : seconds < 3_600 ? "\(Int(seconds / 60)) min ago"
            : "\(Int(seconds / 3_600)) h ago"
        return "\(answers) \(answers == 1 ? "answer" : "answers") · last \(ago)"
    }

    static let removal = (title: "Remove \(LocalModel.name) from this Mac?",
                          message: "It frees \(size(LocalModel.size)). The features go back to Apple's model where it runs; using it again is a new download.",
                          confirm: "Remove")

    /// Settings › Intelligence exists when there is something to show on it: a built feature on a
    /// Mac that can run Apple's model (now or after a fix in System Settings), or Local Intelligence.
    static func settingsPage(availability: IntelligenceAvailability, anyFeature: Bool, offered: Bool) -> Bool {
        (availability != .unsupported && anyFeature) || (offered && anyFeature)
    }
}

/// The user's choices, in UserDefaults; each key is named here once.
enum IntelligencePreferences {
    static let summaryLanguageKey = "intelligence.summaryLanguage"
    static let invitationDismissedKey = "intelligence.invitationDismissed"

    /// The language summaries are written in.
    enum SummaryLanguage: String, CaseIterable, Identifiable {
        case source, english
        var id: String { rawValue }
        var label: String { self == .source ? "Source" : "English" }
    }

    static func isOn(_ feature: IntelligenceFeature, defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: feature.settingKey) as? Bool ?? true
    }

    /// Switches a use on or off, from Settings › Intelligence or from onboarding: the one place
    /// that writes the key. Off removes what the feature had written.
    @MainActor
    static func set(_ feature: IntelligenceFeature, on: Bool, defaults: UserDefaults = .standard,
                    store: IntelligenceStore? = nil, failures: FailureStore? = nil) {
        defaults.set(on, forKey: feature.settingKey)
        guard !on else { return }
        (store ?? .shared).drop(feature)
        if feature == .explainFailure { (failures ?? .shared).reset() }
    }

    static func summaryLanguage(defaults: UserDefaults = .standard) -> SummaryLanguage {
        SummaryLanguage(rawValue: defaults.string(forKey: summaryLanguageKey) ?? "") ?? .source
    }

    /// The language a summary of `text` is written in: the text's own, or English when Settings
    /// says so or the text's language cannot be told.
    static func language(forSummaryOf text: String, defaults: UserDefaults = .standard) -> String {
        guard summaryLanguage(defaults: defaults) == .source else { return "en" }
        return Intelligence.language(of: text) ?? "en"
    }
}

/// Whether the model can be used, kept current for views: read at launch, when the system says
/// it changed, and when the user comes back to Dever (from System Settings, say).
@MainActor
final class IntelligenceStatus: ObservableObject {
    static let shared = IntelligenceStatus()

    /// Apple's system model.
    @Published private(set) var availability: IntelligenceAvailability
    /// Local Intelligence: `.available` once its files are downloaded and checked.
    @Published private(set) var local: IntelligenceAvailability

    /// Captures: `DEVER_SNAPSHOT_INTELLIGENCE=available|notReady|off|unsupported` stands in for the
    /// system's answer and shows every feature's interface, built or not.
    nonisolated static var snapshotOverride: IntelligenceAvailability? {
        ProcessInfo.processInfo.environment["DEVER_SNAPSHOT_INTELLIGENCE"].flatMap(IntelligenceAvailability.init(rawValue:))
    }

    private let read: () -> IntelligenceAvailability
    private let readLocal: () -> IntelligenceAvailability

    /// Local Intelligence's files on disk, or a development copy (`DEVER_LOCAL_MODEL`).
    nonisolated static func localAvailability() -> IntelligenceAvailability {
        if let snapshot = LocalModelStore.snapshotOverride { return snapshot == .installed ? .available : .unsupported }
        return (LocalLanguageModel.developmentLocation ?? LocalModel.usableLocation()) == nil ? .unsupported : .available
    }

    init(read: @escaping () -> IntelligenceAvailability = { SystemLanguageModelClient().availability },
         readLocal: @escaping () -> IntelligenceAvailability = IntelligenceStatus.localAvailability) {
        self.read = read
        self.readLocal = readLocal
        availability = Self.snapshotOverride ?? read()
        local = Self.snapshotOverride == nil || LocalModelStore.snapshotOverride != nil ? readLocal() : .unsupported
        guard Self.snapshotOverride == nil else { return }
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        watch()
    }

    func refresh() {
        let now = Self.snapshotOverride ?? read()
        if now != availability { availability = now }
        let localNow = Self.snapshotOverride == nil || LocalModelStore.snapshotOverride != nil ? readLocal() : .unsupported
        if localNow != local { local = localNow }
    }

    private func watch() {
        SystemLanguageModelClient.onAvailabilityChange { [weak self] in
            Task { @MainActor in
                self?.refresh()
                self?.watch()
            }
        }
    }

    /// `feature` has an interface right now: built, switched on, and a model that runs it is ready.
    func offers(_ feature: IntelligenceFeature) -> Bool {
        Intelligence.route(feature, system: availability, local: local) != nil
            && IntelligenceFeature.shipped.contains(feature) && IntelligencePreferences.isOn(feature)
    }

    /// Some model can write here now, Apple's or Local Intelligence.
    var anyModel: Bool { availability == .available || local == .available }
}

/// A generated text: sentences, each tied to the message it speaks of when there is one.
struct GeneratedText: Equatable, Sendable {
    struct Sentence: Equatable, Sendable, Identifiable {
        var text: String
        /// What the sentence rests on (a Slack message's `ts`); nil when it is about the whole.
        var source: String?
        /// The line that asks something of the user.
        var forYou = false
        var id: String { text }
    }
    var sentences: [Sentence]
    /// What the text covers when it is not everything ("Covers the last 15 unread messages").
    /// A fact about the input, written by Dever, not by the model.
    var note: String? = nil
    /// What kind of message a summary stands for ("Request", "Question", "Problem", "Update").
    var kind: String? = nil
    var isEmpty: Bool { sentences.allSatisfy { $0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } }
}

@MainActor
final class IntelligenceStore: ObservableObject {
    /// Captures never read or write the user's summaries.
    static let shared = IntelligenceStore(cache: SummaryCache(url: IntelligenceStatus.snapshotOverride == nil ? SummaryCache.defaultURL : nil))

    /// Summaries of long messages, kept between launches. In memory only unless given a file.
    private(set) var cache: SummaryCache
    /// The clock; replaced in tests.
    var now: () -> Date = { Date() }

    /// After a failure that may pass (the model not ready, busy elsewhere, an error), the same
    /// input is asked again once this long has gone by, and at most `maxFailures` times.
    static let retryDelay: TimeInterval = 10 * 60
    static let maxFailures = 2

    init(cache: SummaryCache = SummaryCache(url: nil)) { self.cache = cache }

    /// What a text is about: a feature and its subject (a channel id, an issue id, a run id).
    struct Subject: Hashable, Sendable {
        let feature: IntelligenceFeature
        let id: String
    }

    struct Entry: Equatable {
        /// The input the entry was made from (first and last unread `ts`, an `updatedAt`): a
        /// different version means the text is out of date.
        var version: String
        /// The last text written, kept on screen while a newer one is being written.
        var text: GeneratedText?
        var writing = false
        /// The model had nothing to say for this version (refusal, overflow, error, empty).
        /// Shown as nothing, and not asked again until the input changes, or until `retryAfter`.
        var silent = false
        /// Set when the silence came from a failure that may pass: when the same version may be
        /// asked again. Such a silence is not kept on disk.
        var retryAfter: Date? = nil
        /// Failures that may pass, for this version.
        var failures = 0
    }

    @Published private(set) var entries: [Subject: Entry] = [:]
    private var tasks: [Subject: Task<Void, Never>] = [:]

    /// Whether features are switched on; replaced in tests.
    var isOn: (IntelligenceFeature) -> Bool = { IntelligencePreferences.isOn($0) }

    /// The text to show for a subject, whatever its version: an older one stays until the newer
    /// one lands, so the place never empties and refills.
    func text(_ subject: Subject) -> GeneratedText? { entries[subject]?.text }

    /// A text is being written and there is none to show yet: the place shows its skeleton.
    func isWriting(_ subject: Subject) -> Bool {
        guard let entry = entries[subject] else { return false }
        return entry.writing && entry.text == nil
    }

    /// A text is being written, whether or not an older one shows meanwhile.
    func isPending(_ subject: Subject) -> Bool { entries[subject]?.writing ?? false }

    /// The model was asked and had nothing to say: the place shows what it showed before.
    func isSilent(_ subject: Subject) -> Bool { entries[subject]?.silent ?? false }

    /// Makes sure the subject has a text for `version`, writing one with `write` when it has not.
    /// Does nothing when that version is already written, being written, or was met with silence.
    func want(_ subject: Subject, version: String,
              write: @escaping @Sendable () async throws -> GeneratedText) {
        guard isOn(subject.feature) else { return drop(subject) }
        if let entry = entries[subject], entry.version == version {
            // Written, being written, or silent for good: nothing to do. A failure that may
            // pass is tried again once its delay has gone by.
            guard let retry = entry.retryAfter, now() >= retry else { return }
        }
        // Written at an earlier launch from the same input: shown at once, the model is not asked.
        if subject.feature == .messageSummary, let kept = cache.record(subject.id, version: version) {
            tasks.removeValue(forKey: subject)?.cancel()
            entries[subject] = Entry(version: version, text: kept.text, silent: kept.text == nil)
            return
        }
        tasks[subject]?.cancel()
        let failures = entries[subject].flatMap { $0.version == version ? $0.failures : nil } ?? 0
        entries[subject] = Entry(version: version, text: entries[subject]?.text, writing: true, failures: failures)
        tasks[subject] = Task { [weak self] in
            let outcome: Result<GeneratedText, Error>
            do { outcome = .success(try await write()) } catch { outcome = .failure(error) }
            guard !Task.isCancelled, let self, self.entries[subject]?.version == version else { return }
            self.tasks[subject] = nil
            switch outcome {
            case .success(let text) where !text.isEmpty:
                self.entries[subject] = Entry(version: version, text: text)
                self.keep(subject, version: version, text: text)
            case .success, .failure(IntelligenceError.silent), .failure(IntelligenceError.tooLong):
                // The model's answer for this input: kept, and not asked again.
                self.entries[subject] = Entry(version: version, silent: true)
                self.keep(subject, version: version, text: nil)
            case .failure:
                // May pass: shown as nothing for now, asked again later, never kept on disk.
                let count = failures + 1
                self.entries[subject] = Entry(version: version, silent: true,
                                              retryAfter: count < Self.maxFailures ? self.now().addingTimeInterval(Self.retryDelay) : nil,
                                              failures: count)
            }
        }
    }

    /// The subject no longer has anything to describe (the channel was read, the issue closed).
    func drop(_ subject: Subject) {
        tasks.removeValue(forKey: subject)?.cancel()
        entries[subject] = nil
    }

    /// A switch was turned off: what the feature wrote goes with it, on disk too.
    func drop(_ feature: IntelligenceFeature) {
        for subject in entries.keys where subject.feature == feature { drop(subject) }
        if feature == .messageSummary { cache.removeAll() }
    }

    /// A summary (or the model's final silence) goes to disk, read or not: a read message stays
    /// in the rail while its thread has new replies, and on the Overview. It goes after the
    /// "Quiet" days of Settings (`SummaryCache.maxAge`) or with the switch.
    private func keep(_ subject: Subject, version: String, text: GeneratedText?) {
        guard subject.feature == .messageSummary else { return }
        cache.save(subject.id, version: version, text: text)
    }

    /// Drops what has outlived the limit on disk; what is on screen stays, in memory.
    func pruneKept() { cache.prune() }

    /// Waits for whatever is being written; tests only.
    func settle() async {
        for task in tasks.values { await task.value }
    }
}
