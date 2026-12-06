import Foundation

/// Where a resident model stands, told to whoever shows it (Settings › Intelligence).
enum ResidentPhase: Equatable, Sendable {
    /// Not in memory.
    case unloaded
    /// Being read from disk into memory.
    case loading
    /// In memory, waiting for a use, let go after `idle`.
    case ready
    /// In memory, answering.
    case busy
}

/// A model held in Dever's own memory: loaded on first use, kept while it is used, let go after
/// `idle` without use. An MLX model takes about 4.5 GB while loaded and gives it all back when
/// unloaded; loading again costs 2 to 4 s (docs/local-model-benchmark.md, section 6).
/// Generic over what is loaded, so the timing is tested without a model.
actor ResidentModel<Value: Sendable> {
    private let idle: Duration
    private let load: @Sendable (URL) async throws -> Value
    private let unloaded: @Sendable () -> Void
    /// Every change of phase, numbered so that a reader that receives them out of order keeps the last.
    private let report: @Sendable (ResidentPhase, Int) -> Void
    private var reports = 0

    private var value: Value?
    private var location: URL?
    /// The load under way, shared by everyone who asks meanwhile.
    private var loading: Task<Value, Error>?
    private var inUse = 0
    /// Raised by every use: a timer armed before the last use has nothing to unload.
    private var epoch = 0

    init(idle: Duration, load: @escaping @Sendable (URL) async throws -> Value,
         unloaded: @escaping @Sendable () -> Void = {},
         report: @escaping @Sendable (ResidentPhase, Int) -> Void = { _, _ in }) {
        self.idle = idle
        self.load = load
        self.unloaded = unloaded
        self.report = report
    }

    private func tell(_ phase: ResidentPhase) {
        reports += 1
        report(phase, reports)
    }

    /// Whether the model is in memory now.
    var isLoaded: Bool { value != nil }

    /// Runs `body` with the model at `url`, loading it first when it is not in memory, or when
    /// another location was loaded (a new revision). The idle timer starts when the last use ends.
    func use<T: Sendable>(_ url: URL, _ body: @Sendable (Value) async throws -> T) async throws -> T {
        epoch += 1
        inUse += 1
        defer {
            inUse -= 1
            if inUse == 0 { tell(value == nil ? .unloaded : .ready) }
            armTimer()
        }
        let model = try await loaded(url)
        tell(.busy)
        return try await body(model)
    }

    /// Lets the model go now: removed from disk, or the feature switched off.
    func unload() {
        guard value != nil || loading != nil else { return }
        loading?.cancel()
        loading = nil
        value = nil
        location = nil
        unloaded()
        tell(.unloaded)
    }

    private func loaded(_ url: URL) async throws -> Value {
        if let value, location == url { return value }
        if location != url { unload() }
        if let loading { return try await loading.value }
        let load = self.load
        let task = Task { try await load(url) }
        loading = task
        location = url
        tell(.loading)
        do {
            let model = try await task.value
            if loading == task { value = model; loading = nil }
            return model
        } catch {
            if loading == task { loading = nil; location = nil }
            throw error
        }
    }

    private func armTimer() {
        guard inUse == 0 else { return }
        let armed = epoch, idle = self.idle
        Task { [weak self] in
            try? await Task.sleep(for: idle)
            await self?.expire(armed)
        }
    }

    private func expire(_ armed: Int) {
        guard armed == epoch, inUse == 0 else { return }
        unload()
    }
}
