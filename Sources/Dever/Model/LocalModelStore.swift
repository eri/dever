import CryptoKit
import Foundation

// Local Intelligence's files: Gemma 4 E4B, downloaded on the user's yes from a pinned revision,
// checked against the checksums below, kept under Application Support out of backups, removable
// from Settings (docs/on-device-ai.md, section 6; docs/local-model-benchmark.md, section 7).
//
// Data contract. Reads: the model's files from Hugging Face at a pinned revision, once, on the
// user's yes (Settings › Intelligence or onboarding), resumed where it stopped; nothing of the
// user's is sent. Writes: none remote; the files on disk. Invalidates: `IntelligenceStatus`'s local
// availability (features move to the local model when installed, back when removed). Budget: none,
// the revision changes only with an app release. Loading: progress in Settings, features appear
// when it is ready. Failure: the bytes received are kept, "Resume"; a file that does not match its
// checksum is deleted, "Try again". Exits: none. Cost: 5.2 GB once.

/// What is downloaded: one revision of one repository, every file with its size and checksum.
enum LocalModel {
    static let repository = "mlx-community/gemma-4-e4b-it-4bit"
    /// The revision measured in docs/local-model-benchmark.md. A new one is a new behaviour:
    /// it comes with an app release, after the real-model tests ran on it.
    static let revision = "475b9088d29754a3379866cf5aeb6b41acd313c2"
    static let name = "Gemma 4 E4B"
    static let maker = "Google"
    static let licence = "Apache 2.0"

    struct File: Equatable, Sendable {
        var name: String
        var size: Int64
        var sha256: String
    }

    /// The weights last: the small files first make a broken link show at once.
    static let files: [File] = [
        File(name: "config.json", size: 6_628, sha256: "780ccb3a514a5f1ced161d383f948fc22eca9b84b752ca19494f625bd9bad7a6"),
        File(name: "generation_config.json", size: 208, sha256: "d4226bbe3117d2d253ba4609720ba82c6c4ce4627a9a6ae05387c78983ac03de"),
        File(name: "chat_template.jinja", size: 17_336, sha256: "2f1b4d75d067bae3fe44e676721c7f077d243bc007156cb9c2f8b5836613d082"),
        File(name: "tokenizer_config.json", size: 2_740, sha256: "080d9e1aff284e2f6043889cd05367966f7c7b80e025fbc0b06745e218158656"),
        File(name: "processor_config.json", size: 1_316, sha256: "de3e580aebdc98272d4c4547daffe6525fcbae18a83a0e0bcf0d7444d4ee6f37"),
        File(name: "model.safetensors.index.json", size: 240_961, sha256: "f8accac59ee7efe87e0c298c854610b262c3cadd477407503147c71209ff0093"),
        File(name: "tokenizer.json", size: 32_169_626, sha256: "cc8d3a0ce36466ccc1278bf987df5f71db1719b9ca6b4118264f45cb627bfe0f"),
        File(name: "model.safetensors", size: 5_146_800_534, sha256: "932b8271fc3fe65adcc78b96c10c6268bbfb13e8f67d1358727c0d6ee97e1eff"),
    ]

    static var size: Int64 { files.reduce(0) { $0 + $1.size } }

    static func url(_ file: File) -> URL {
        URL(string: "https://huggingface.co/\(repository)/resolve/\(revision)/\(file.name)")!
    }

    /// The memory the benchmark's recommendation asks for.
    static let memoryFloor: UInt64 = 16 * 1_073_741_824

    static var appleSilicon: Bool {
        #if arch(arm64)
        true
        #else
        false
        #endif
    }

    /// Offered only where the recommendation reaches: Apple silicon with 16 GB or more. The model
    /// takes 4.5 GB while it writes; on 8 GB it would be more than half the Mac.
    static func offered(memory: UInt64 = ProcessInfo.processInfo.physicalMemory,
                        appleSilicon: Bool = LocalModel.appleSilicon) -> Bool {
        appleSilicon && memory >= memoryFloor
    }

    /// Where every revision lives, shared by Dever and Dever Canary (5 GB is not kept twice).
    static var root: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Dever/Models/gemma-4-e4b-it-4bit", isDirectory: true)
    }

    /// The files of the pinned revision, when they are all there and were checked; nil otherwise.
    /// A few file system reads: cheap enough for every use of the model.
    /// Where the model runs from: installed, and not set aside by the user.
    static func usableLocation(defaults: UserDefaults = .standard) -> URL? {
        LocalModelStore.isInUse(defaults: defaults) ? installedLocation() : nil
    }

    static func installedLocation(root: URL = LocalModel.root) -> URL? {
        let files = LocalModelFiles(root: root)
        return files.isInstalled ? files.folder : nil
    }
}

/// The files on disk, apart from the network, so that they are tested in a temporary folder.
struct LocalModelFiles: Sendable {
    let root: URL
    var files: [LocalModel.File] = LocalModel.files
    var revision: String = LocalModel.revision

    var folder: URL { root.appendingPathComponent(revision, isDirectory: true) }
    /// Written once every file matched its checksum: later launches check sizes, not 5 GB of hashes.
    var marker: URL { folder.appendingPathComponent(".checked") }

    func path(_ file: LocalModel.File) -> URL { folder.appendingPathComponent(file.name) }
    func part(_ file: LocalModel.File) -> URL { folder.appendingPathComponent(file.name + ".part") }

    private func size(_ url: URL) -> Int64? {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value
    }

    func isComplete(_ file: LocalModel.File) -> Bool { size(path(file)) == file.size }

    var isInstalled: Bool {
        FileManager.default.fileExists(atPath: marker.path) && files.allSatisfy(isComplete)
    }

    /// Bytes already on disk, whole files and parts.
    var received: Int64 {
        files.reduce(0) { sum, file in
            sum + (isComplete(file) ? file.size : min(size(part(file)) ?? 0, file.size))
        }
    }

    var total: Int64 { files.reduce(0) { $0 + $1.size } }

    /// Makes the folder, out of Time Machine: the files come back from the network, not a backup.
    func prepare() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var root = self.root
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try root.setResourceValues(values)
    }

    /// Free space on the volume, as the system counts it for what the user asked for.
    func available() -> Int64? {
        let probe = FileManager.default.fileExists(atPath: root.path) ? root : root.deletingLastPathComponent()
        let values = try? probe.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage
    }

    /// The whole file's SHA-256, read in pieces (5 GB in a few seconds, never in memory at once).
    static func sha256(_ url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 8 * 1_048_576), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// A downloaded part becomes the file when its size and checksum match; otherwise it goes.
    func accept(_ file: LocalModel.File) throws -> Bool {
        let part = part(file)
        guard size(part) == file.size, try Self.sha256(part) == file.sha256 else {
            try? FileManager.default.removeItem(at: part)
            return false
        }
        try? FileManager.default.removeItem(at: path(file))
        try FileManager.default.moveItem(at: part, to: path(file))
        return true
    }

    func markChecked() throws {
        try Data().write(to: marker)
    }

    /// Other revisions, left by an earlier release.
    func removeOtherRevisions() {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        for name in names where name != revision {
            try? FileManager.default.removeItem(at: root.appendingPathComponent(name))
        }
    }

    func removeAll() {
        try? FileManager.default.removeItem(at: root)
    }
}

/// Fetches one file into a part, from `offset` on. Behind a protocol so the store is tested offline.
protocol ModelFileFetcher: Sendable {
    /// Appends the bytes of `url` from `offset` to `part`, calling `progress` with the part's size.
    func fetch(_ url: URL, into part: URL, from offset: Int64, progress: @escaping @Sendable (Int64) -> Void) async throws
}

/// Resumable download of the model's files, from Hugging Face.
@MainActor
final class LocalModelStore: ObservableObject {
    static let shared = LocalModelStore()

    /// Captures: `DEVER_SNAPSHOT_LOCAL_MODEL=absent|downloading|interrupted|checking|noRoom|damaged|installed`
    /// stands in for the files on disk; nothing is downloaded or removed.
    nonisolated static var snapshotOverride: State? {
        let gb: Int64 = 1_000_000_000
        switch ProcessInfo.processInfo.environment["DEVER_SNAPSHOT_LOCAL_MODEL"] {
        case "absent": return .absent
        case "downloading": return .downloading(received: 2 * gb, total: LocalModel.size)
        case "interrupted": return .interrupted(received: 3 * gb, total: LocalModel.size)
        case "checking": return .checking
        case "noRoom": return .noRoom(needed: 3 * gb)
        case "damaged": return .damaged
        case "installed": return .installed
        default: return nil
        }
    }

    enum State: Equatable, Sendable {
        /// Not a Mac the model is offered on.
        case notOffered
        /// Offered, not on disk, not asked for.
        case absent
        case downloading(received: Int64, total: Int64)
        /// The last file is being checked against its checksum.
        case checking
        /// Stopped by the network or a quit; what came is kept.
        case interrupted(received: Int64, total: Int64)
        /// Not enough room: `needed` bytes more must be free.
        case noRoom(needed: Int64)
        /// A file did not match its checksum and was deleted.
        case damaged
        case installed

        var isBusy: Bool {
            switch self { case .downloading, .checking: true; default: false }
        }
    }

    @Published private(set) var state: State

    /// The user said yes and has not said no since: a quit mid-download resumes at the next launch.
    static let wantedKey = "intelligence.local.wanted"

    private let files: LocalModelFiles
    private let fetcher: ModelFileFetcher
    private let defaults: UserDefaults
    private var offered: Bool
    /// What else must know: the status the views read, the model to let go of on removal.
    private let changed: @MainActor () -> Void
    private let unload: @Sendable () async -> Void
    /// Room kept free beyond the files themselves.
    static let margin: Int64 = 1_073_741_824
    /// Waits between automatic retries after a network failure, then it stops and says so.
    var retryDelays: [Duration] = [.seconds(5), .seconds(30), .seconds(120)]
    private var task: Task<Void, Never>?
    private var lastPublished = Date.distantPast

    init(files: LocalModelFiles = LocalModelFiles(root: LocalModel.root),
         fetcher: ModelFileFetcher = URLSessionModelFetcher(),
         defaults: UserDefaults = .standard,
         offered: Bool = LocalModel.offered(),
         changed: @escaping @MainActor () -> Void = { IntelligenceStatus.shared.refresh() },
         unload: @escaping @Sendable () async -> Void = { await Intelligence.shared.unloadLocal() }) {
        self.files = files
        self.fetcher = fetcher
        self.defaults = defaults
        self.offered = offered
        self.changed = changed
        self.unload = unload
        if let snapshot = Self.snapshotOverride { state = snapshot; self.offered = false }
        else if files.isInstalled { state = .installed }
        else if !offered { state = .notOffered }
        else if defaults.bool(forKey: Self.wantedKey) { state = .interrupted(received: files.received, total: files.total) }
        else { state = .absent }
    }

    var wanted: Bool { defaults.bool(forKey: Self.wantedKey) }

    /// An installed model the user chose to keep on disk and not use: the features go back to
    /// Apple's model, or off, and the files stay for the day they change their mind.
    static let inUseKey = "intelligence.local.inUse"

    nonisolated static func isInUse(defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: inUseKey) as? Bool ?? true
    }

    var inUse: Bool { Self.isInUse(defaults: defaults) }

    /// Local Intelligence is the user's answer: installed and in use, or asked for and on its way.
    var chosen: Bool {
        // Captures: DEVER_SNAPSHOT_LOCAL_CHOSEN=0|1 stands in for the saved answer.
        if let forced = ProcessInfo.processInfo.environment["DEVER_SNAPSHOT_LOCAL_CHOSEN"] { return forced == "1" }
        return state == .installed ? inUse : wanted
    }

    /// Uses the installed model, or stops using it and lets its memory go. The files stay.
    func use(_ on: Bool) async {
        guard on != inUse else { return }
        objectWillChange.send()
        defaults.set(on, forKey: Self.inUseKey)
        if !on { await unload() }
        changed()
    }

    /// At launch: a download the user asked for and that did not finish goes on by itself.
    func resumeIfWanted() {
        guard wanted, state != .installed, offered else { return }
        download()
    }

    /// The user's yes, or "Resume", or "Try again".
    func download() {
        guard offered, task == nil, state != .installed else { return }
        objectWillChange.send()
        defaults.set(true, forKey: Self.wantedKey)
        defaults.removeObject(forKey: Self.inUseKey)
        task = Task {
            await run()
            task = nil
        }
    }

    /// Stops a download and forgets it: the user said no after all.
    func cancel() {
        guard state != .installed else { return }
        task?.cancel()
        task = nil
        defaults.set(false, forKey: Self.wantedKey)
        files.removeAll()
        state = offered ? .absent : .notOffered
    }

    /// Removes the model from this Mac: the memory first, then the files.
    func remove() async {
        task?.cancel()
        task = nil
        defaults.set(false, forKey: Self.wantedKey)
        defaults.removeObject(forKey: Self.inUseKey)
        await unload()
        files.removeAll()
        state = offered ? .absent : .notOffered
        changed()
    }

    /// Waits for the download under way; tests only.
    func settle() async { await task?.value }

    private func run() async {
        state = .downloading(received: files.received, total: files.total)
        do {
            try files.prepare()
            files.removeOtherRevisions()
            let needed = files.total - files.received + Self.margin
            if let free = files.available(), free < needed {
                state = .noRoom(needed: needed - free)
                return
            }
            for file in files.files where !files.isComplete(file) {
                try await fetch(file)
                if Task.isCancelled { return }
                if file == files.files.last { state = .checking }
                let checked = files
                guard try await Task.detached(operation: { try checked.accept(file) }).value else {
                    state = .damaged
                    return
                }
            }
            try files.markChecked()
            state = .installed
            changed()
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            state = .interrupted(received: files.received, total: files.total)
        }
    }

    /// One file, retried after a network failure with growing waits.
    private func fetch(_ file: LocalModel.File) async throws {
        var attempt = 0
        while true {
            let part = files.part(file)
            let offset = (try? FileManager.default.attributesOfItem(atPath: part.path)[.size] as? NSNumber)?.int64Value ?? 0
            let before = files.received - min(offset, file.size)
            do {
                if offset < file.size {
                    try await fetcher.fetch(LocalModel.url(file), into: part, from: offset) { [weak self] size in
                        Task { @MainActor in self?.progress(before + size) }
                    }
                }
                return
            } catch {
                if Task.isCancelled { throw CancellationError() }
                guard attempt < retryDelays.count else { throw error }
                try await Task.sleep(for: retryDelays[attempt])
                attempt += 1
            }
        }
    }

    /// Progress, four times a second at most.
    private func progress(_ received: Int64) {
        guard case .downloading = state, Date().timeIntervalSince(lastPublished) > 0.25 else { return }
        lastPublished = Date()
        state = .downloading(received: received, total: files.total)
    }
}

/// HTTP with a byte range, written to disk as it comes: a 5 GB file never sits in memory, and a
/// broken connection keeps every byte received.
final class URLSessionModelFetcher: NSObject, ModelFileFetcher, URLSessionDataDelegate, @unchecked Sendable {
    private struct Transfer {
        var handle: FileHandle
        var written: Int64
        var progress: @Sendable (Int64) -> Void
        var done: CheckedContinuation<Void, Error>
        var failure: Error?
    }

    private let lock = NSLock()
    private var transfers: [Int: Transfer] = [:]
    private lazy var session: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 60
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        return URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }()

    enum FetchError: Error { case status(Int), noRange }

    func fetch(_ url: URL, into part: URL, from offset: Int64, progress: @escaping @Sendable (Int64) -> Void) async throws {
        if !FileManager.default.fileExists(atPath: part.path) {
            FileManager.default.createFile(atPath: part.path, contents: nil)
        }
        let handle = try FileHandle(forWritingTo: part)
        try handle.truncate(atOffset: UInt64(offset))
        try handle.seekToEnd()
        var request = URLRequest(url: url)
        if offset > 0 { request.setValue("bytes=\(offset)-", forHTTPHeaderField: "Range") }
        let task = session.dataTask(with: request)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
                lock.withLock {
                    transfers[task.taskIdentifier] = Transfer(handle: handle, written: offset, progress: progress, done: done)
                }
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let error: Error? = lock.withLock {
            guard let transfer = transfers[dataTask.taskIdentifier] else { return nil }
            if status == 206 || (status == 200 && transfer.written == 0) { return nil }
            // A 200 to a range request would start the file again on top of its first bytes.
            return status == 200 ? FetchError.noRange : FetchError.status(status)
        }
        if let error {
            lock.withLock { transfers[dataTask.taskIdentifier]?.failure = error }
            completionHandler(.cancel)
        } else {
            completionHandler(.allow)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let report: (@Sendable (Int64) -> Void, Int64)? = lock.withLock {
            guard var transfer = transfers[dataTask.taskIdentifier] else { return nil }
            do {
                try transfer.handle.write(contentsOf: data)
                transfer.written += Int64(data.count)
                transfers[dataTask.taskIdentifier] = transfer
                return (transfer.progress, transfer.written)
            } catch {
                transfers[dataTask.taskIdentifier]?.failure = error
                dataTask.cancel()
                return nil
            }
        }
        if let (progress, written) = report { progress(written) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let transfer = lock.withLock({ transfers.removeValue(forKey: task.taskIdentifier) }) else { return }
        try? transfer.handle.synchronize()
        try? transfer.handle.close()
        if let failure = transfer.failure ?? error {
            transfer.done.resume(throwing: failure)
        } else {
            transfer.done.resume()
        }
    }
}
