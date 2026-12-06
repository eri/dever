import Foundation

// What Local Intelligence is doing right now, for Settings › Intelligence: asleep, loading,
// in memory and waiting, or writing; when it last wrote, how often since Dever opened.
//
// Data contract. Reads: the resident model's phase changes (`ResidentModel`), nothing remote.
// Writes: none. Invalidates: nothing. Budget: none, every change is pushed as it happens.
// Loading: none, "asleep" until the model is first used. Failure: none (a failed load reports
// "unloaded"). Exits: none. Cost: one main-actor hop per phase change.

/// The model's phase and use since launch, for views; app lifetime, in memory only.
@MainActor
final class LocalModelActivity: ObservableObject {
    static let shared = LocalModelActivity()

    enum Phase: Equatable, Sendable {
        /// Not in memory: nothing used, a few seconds to wake.
        case asleep
        case loading
        /// In memory, waiting for a use; let go after `LocalLanguageModel.idle`.
        case ready
        case writing
    }

    @Published private(set) var phase: Phase
    /// When the model last finished an answer.
    @Published private(set) var lastUse: Date?
    /// Answers since Dever opened.
    @Published private(set) var answers = 0

    let idle: Duration
    private var order = 0

    /// Captures: `DEVER_SNAPSHOT_LOCAL_ACTIVITY=asleep|loading|ready|writing` stands in for the
    /// model's phase, with a made-up use a minute ago.
    nonisolated static var snapshotOverride: Phase? {
        switch ProcessInfo.processInfo.environment["DEVER_SNAPSHOT_LOCAL_ACTIVITY"] {
        case "asleep": .asleep
        case "loading": .loading
        case "ready": .ready
        case "writing": .writing
        default: nil
        }
    }

    init(idle: Duration = LocalLanguageModel.idle, now: Date = .now) {
        self.idle = idle
        if let snapshot = Self.snapshotOverride {
            phase = snapshot
            lastUse = now.addingTimeInterval(-60)
            answers = 12
        } else {
            phase = .asleep
        }
    }

    /// A change told by the resident model. `order` drops a report overtaken by a later one.
    func record(_ resident: ResidentPhase, order: Int, at now: Date = .now) {
        guard Self.snapshotOverride == nil, order > self.order else { return }
        self.order = order
        let next: Phase = switch resident {
        case .unloaded: .asleep
        case .loading: .loading
        case .ready: .ready
        case .busy: .writing
        }
        if phase == .writing, next != .writing {
            answers += 1
            lastUse = now
        }
        if next != phase { phase = next }
    }

    /// When the model lets its memory go if nothing uses it meanwhile; nil unless it waits in memory.
    var freesAt: Date? {
        guard phase == .ready, let lastUse else { return nil }
        return lastUse.addingTimeInterval(Double(idle.components.seconds))
    }
}
