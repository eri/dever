import Foundation

/// A model held in Dever's own memory: loaded on first use, kept while it is used, let go after
/// `idle` without use. An MLX model takes about 4.5 GB while loaded and gives it all back when
/// unloaded; loading again costs 2 to 4 s (docs/local-model-benchmark.md, section 6).
/// Generic over what is loaded, so the timing is tested without a model.
actor ResidentModel<Value: Sendable> {
    private let idle: Duration
    private let load: @Sendable (URL) async throws -> Value
    private let unloaded: @Sendable () -> Void

    private var value: Value?
    private var location: URL?
    /// The load under way, shared by everyone who asks meanwhile.
    private var loading: Task<Value, Error>?
    private var inUse = 0
    /// Raised by every use: a timer armed before the last use has nothing to unload.
    private var epoch = 0

    init(idle: Duration, load: @escaping @Sendable (URL) async throws -> Value,
         unloaded: @escaping @Sendable () -> Void = {}) {
        self.idle = idle
        self.load = load
        self.unloaded = unloaded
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
            armTimer()
        }
        let model = try await loaded(url)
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
    }

    private func loaded(_ url: URL) async throws -> Value {
        if let value, location == url { return value }
        if location != url { unload() }
        if let loading { return try await loading.value }
        let load = self.load
        let task = Task { try await load(url) }
        loading = task
        location = url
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
