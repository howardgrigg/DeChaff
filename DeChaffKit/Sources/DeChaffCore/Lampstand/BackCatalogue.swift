import Foundation

// MARK: - API

extension LampstandClient {
    /// Sermons Lampstand has no transcript for, newest first.
    public func sermonsMissingTranscript() async throws -> [LampstandSermon] {
        struct Reply: Decodable { var sermons: [LampstandSermon] }
        var components = URLComponents(url: base.appendingPathComponent("api/v1/sermons"), resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "transcript", value: "missing")]
        var r = makeRequest("sermons")
        r.url = components.url
        return try decode(Reply.self, try await send(r)).sermons
    }

    /// Replaces one sermon's transcript; nothing else about the sermon changes.
    /// `transcript` is Podcasting 2.0 transcript JSON (`version` and `segments`).
    @discardableResult
    public func putTranscript(sermonID: String, transcript: [String: Any]) async throws -> LampstandSermon {
        var r = makeRequest("sermons/\(sermonID)/transcript", method: "PUT")
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try JSONSerialization.data(withJSONObject: ["transcript": transcript],
                                                options: [.withoutEscapingSlashes])
        r.timeoutInterval = 120
        return try decode(LampstandSermon.self, try await send(r))
    }
}

/// Podcasting 2.0 transcript JSON for a whole recording: one segment a sentence, with
/// times in seconds into that file.
public enum PodcastTranscript {
    public static func segments(_ words: [TranscriptWord]) -> [[String: Any]] {
        let whole = [KeptSpan(start: 0, end: .greatestFiniteMagnitude)]
        return TranscriptSentences.split(words, spans: whole).compactMap { s in
            let text = s.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            return ["startTime": round3(s.start), "endTime": round3(max(s.start, s.end)), "body": text]
        }
    }

    public static func object(_ words: [TranscriptWord]) -> [String: Any] {
        ["version": "1.0.0", "segments": segments(words)]
    }

    private static func round3(_ x: Double) -> Double { (x * 1000).rounded() / 1000 }
}

// MARK: - The job

/// Transcribes Lampstand's past sermons that have no transcript and sends each one back.
/// Safe to stop and start: it asks Lampstand what's left before every sermon, so a sermon
/// that's done drops off the list. A transcript that couldn't be sent is kept on disk and
/// sent next time without transcribing again.
public final class BackCatalogueTranscriber: @unchecked Sendable {
    public struct Item: Sendable, Equatable {
        public var id: String
        public var date: String
        public var title: String
        public var label: String { [date, title].filter { !$0.isEmpty }.joined(separator: " – ") }
    }
    public struct Failure: Sendable, Equatable, Identifiable {
        public var item: Item
        public var reason: String
        /// On the skip list (later runs leave it alone), or only skipped for this run.
        public var skipped: Bool
        public var id: String { item.id }
    }
    public struct Status: Sendable, Equatable {
        public var done = 0
        /// Sermons Lampstand still lists as having no transcript, at the last check.
        public var left: Int?
        public var current: Item?
        public var stage = ""
        /// 0–1 through the current sermon.
        public var progress = 0.0
        public var failures: [Failure] = []
        public var stopping = false
        /// Set when the run is over.
        public var finished: String?
        public init() {}
    }

    public typealias Update = @Sendable (Status) -> Void

    private let client: LampstandClient
    private let limit: Int?
    private let lock = NSLock()
    private var status = Status()
    private var update: Update = { _ in }

    /// The run in this process, if one is going.
    public static var current: BackCatalogueTranscriber? { registry.withLock { $0 } }
    private static let registry = LockedBox<BackCatalogueTranscriber?>(nil)

    public init(client: LampstandClient, limit: Int? = nil) {
        self.client = client
        self.limit = limit.map { max(1, $0) }
    }

    public var snapshot: Status { lock.withLock { status } }

    /// Finishes the sermon in hand, then stops.
    public func stopAfterCurrent() { change { $0.stopping = true } }

    private func change(_ body: (inout Status) -> Void) {
        let s: Status = lock.withLock { body(&status); return status }
        update(s)
    }

    // MARK: Storage

    public static var folder: URL { YtDlpPaths.supportDirectory.appendingPathComponent("Back Catalogue") }
    static var skipListURL: URL { folder.appendingPathComponent("skipped.json") }
    public static var logURL: URL { folder.appendingPathComponent("log.txt") }
    static func pendingURL(_ id: String) -> URL { folder.appendingPathComponent("pending-\(id).json") }

    public struct Skipped: Codable, Sendable {
        public var id: String
        public var date: String
        public var title: String
        public var reason: String
        public var at: Date
    }

    public static func skipList() -> [Skipped] {
        let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: skipListURL) else { return [] }
        return (try? d.decode([Skipped].self, from: data)) ?? []
    }

    static func saveSkipList(_ list: [Skipped]) {
        let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; e.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? e.encode(list).write(to: skipListURL, options: .atomic)
    }

    /// Whether a run holds the lock, in this process or another (the app or the MCP server).
    public static var isRunningElsewhere: Bool {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        guard let lock = RunLock(folder.appendingPathComponent(".running")) else { return true }
        lock.release()
        return false
    }

    /// Lets every skipped sermon be tried again.
    public static func clearSkipList() { try? FileManager.default.removeItem(at: skipListURL) }

    static func log(_ line: String) {
        let f = ISO8601DateFormatter()
        let text = "\(f.string(from: Date()))  \(line)\n"
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if let h = try? FileHandle(forWritingTo: logURL) {
            defer { try? h.close() }
            _ = try? h.seekToEnd()
            try? h.write(contentsOf: Data(text.utf8))
        } else {
            try? Data(text.utf8).write(to: logURL)
        }
    }

    // MARK: Run

    /// Runs until every sermon is done, `limit` sermons have been tried, the person stops it,
    /// or Lampstand can't be used (disconnected, or unreachable for several minutes).
    /// Returns what happened, as a sentence. Throws `CancellationError` if the task is cancelled.
    public func run(onUpdate: @escaping Update = { _ in }) async throws -> String {
        try FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        guard let lockFile = RunLock(Self.folder.appendingPathComponent(".running")) else {
            throw LampstandError.other("DeChaff is already transcribing past sermons (in the app or for Claude).")
        }
        defer { lockFile.release() }
        lock.withLock { update = onUpdate }
        Self.registry.withLock { $0 = self }
        defer { Self.registry.withLock { if $0 === self { $0 = nil } } }

        // Keep the Mac awake until the run is over.
        let activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .idleSystemSleepDisabled],
            reason: "Transcribing past sermons for Lampstand")
        defer { ProcessInfo.processInfo.endActivity(activity) }

        Self.log("Started" + (limit.map { " (limit \($0))" } ?? ""))
        let message: String
        do {
            message = try await loop()
        } catch {
            let reason = error is CancellationError ? "Cancelled" : error.localizedDescription
            Self.log("Stopped: \(reason)")
            change { $0.current = nil; $0.stage = ""; $0.finished = reason }
            throw error
        }
        Self.log(message)
        change { $0.current = nil; $0.stage = ""; $0.progress = 0; $0.finished = message }
        return message
    }

    private func loop() async throws -> String {
        var triedThisRun = Set<String>()
        var attempts = 0
        while true {
            try Task.checkCancellation()
            let s = snapshot
            if s.stopping { return "Stopped. \(summary(s))" }
            if let limit, attempts >= limit { return "Did the \(limit) asked for. \(summary(s))" }

            change { $0.current = nil; $0.stage = "Asking Lampstand what's left"; $0.progress = 0 }
            let list = try await retrying(times: 4, waits: [30, 60, 120]) { try await self.client.sermonsMissingTranscript() }
            let skipped = Set(Self.skipList().map(\.id))
            let withAudio = list.filter { $0.audio?.url?.isEmpty == false }
            change { $0.left = withAudio.count }
            if withAudio.isEmpty {
                return list.isEmpty ? "Every sermon has a transcript. \(summary(snapshot))"
                    : "The \(list.count) sermon\(list.count == 1 ? "" : "s") left have no recording. \(summary(snapshot))"
            }
            guard let next = withAudio.first(where: { !triedThisRun.contains($0.id) && !skipped.contains($0.id) }) else {
                return "The \(withAudio.count) left were skipped (see the failures). \(summary(snapshot))"
            }
            triedThisRun.insert(next.id)
            attempts += 1
            try await transcribe(next)
        }
    }

    private func summary(_ s: Status) -> String {
        var parts = ["\(s.done) done this run"]
        if let left = s.left { parts.append("\(left) left") }
        if !s.failures.isEmpty { parts.append("\(s.failures.count) failed") }
        return parts.joined(separator: ", ") + "."
    }

    /// One sermon: download, transcribe, send. Failures are recorded, not thrown, unless
    /// Lampstand can't be used at all.
    private func transcribe(_ sermon: LampstandSermon) async throws {
        let item = Item(id: sermon.id, date: sermon.preached_on ?? "", title: sermon.title ?? "Untitled")
        change { $0.current = item; $0.progress = 0 }

        // Transcribed before but not sent: send that.
        var transcript: [String: Any]?
        if let data = try? Data(contentsOf: Self.pendingURL(item.id)),
           let saved = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            transcript = saved
        }

        if transcript == nil {
            guard let address = sermon.audio?.url, let url = URL(string: address) else { return }
            let file: URL
            do {
                change { $0.stage = "Downloading" }
                file = try await download(url)
            } catch is CancellationError { throw CancellationError()
            } catch {
                fail(item, "Couldn't download the recording: \(error.localizedDescription)", skip: true)
                return
            }
            defer { try? FileManager.default.removeItem(at: file) }

            do {
                change { $0.stage = "Transcribing"; $0.progress = 0.05 }
                let words = try await transcribeWords(url: file, onProgress: { [weak self] p in
                    self?.change { $0.progress = 0.05 + p * 0.9 }
                })
                try Task.checkCancellation()
                guard !words.isEmpty else {
                    fail(item, "No speech was recognised in the recording.", skip: true)
                    return
                }
                let object = PodcastTranscript.object(words)
                if (object["segments"] as? [Any])?.isEmpty != false {
                    fail(item, "The transcript had no sentences.", skip: true)
                    return
                }
                transcript = object
                if let data = try? JSONSerialization.data(withJSONObject: object) {
                    try? data.write(to: Self.pendingURL(item.id), options: .atomic)
                }
            } catch is CancellationError { throw CancellationError()
            } catch {
                fail(item, "Couldn't transcribe it: \(error.localizedDescription)", skip: true)
                return
            }
        }

        guard let transcript else { return }
        change { $0.stage = "Sending to Lampstand"; $0.progress = 0.97 }
        do {
            try await retrying(times: 3, waits: [20, 60]) {
                try await self.client.putTranscript(sermonID: item.id, transcript: transcript)
            }
            try? FileManager.default.removeItem(at: Self.pendingURL(item.id))
            let lines = (transcript["segments"] as? [Any])?.count ?? 0
            Self.log("Done \(item.id) \(item.label) (\(lines) segments)")
            change { $0.done += 1; $0.progress = 1; $0.left = $0.left.map { max(0, $0 - 1) } }
        } catch let e as LampstandError {
            switch e {
            case .reconnect, .forbidden: throw e
            case .invalid:
                try? FileManager.default.removeItem(at: Self.pendingURL(item.id))
                fail(item, "Lampstand turned the transcript down: \(e.localizedDescription)", skip: true)
            default:
                // Lampstand was busy or unreachable: keep the transcript to send next time.
                fail(item, "Couldn't send it: \(e.localizedDescription) The transcript is kept and will be sent next run.",
                     skip: false)
            }
        }
    }

    private func fail(_ item: Item, _ reason: String, skip: Bool) {
        Self.log("Failed \(item.id) \(item.label): \(reason)")
        if skip {
            var list = Self.skipList().filter { $0.id != item.id }
            list.append(Skipped(id: item.id, date: item.date, title: item.title, reason: reason, at: Date()))
            Self.saveSkipList(list)
        }
        change { $0.failures.append(Failure(item: item, reason: reason, skipped: skip)) }
    }

    /// Downloads to a temporary file, following redirects, trying again on network errors.
    private func download(_ url: URL) async throws -> URL {
        try await retrying(times: 3, waits: [10, 30]) {
            var request = URLRequest(url: url)
            request.timeoutInterval = 120
            let (temp, response) = try await URLSession.shared.download(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 200
            guard (200..<300).contains(status) else {
                try? FileManager.default.removeItem(at: temp)
                let error = LampstandError.other("the server answered \(status)")
                throw status >= 500 ? error : Permanent(error)
            }
            let ext = url.pathExtension.isEmpty ? "mp3" : url.pathExtension
            let file = FileManager.default.temporaryDirectory
                .appendingPathComponent("dechaff-backcatalogue-\(UUID().uuidString).\(ext)")
            try FileManager.default.moveItem(at: temp, to: file)
            return file
        }
    }

    /// Tries `body` up to `times` times, waiting between tries, for errors that might pass
    /// (network trouble, Lampstand busy or rate-limited). Others are thrown at once.
    @discardableResult
    private func retrying<T>(times: Int, waits: [Double], _ body: () async throws -> T) async throws -> T {
        var attempt = 0
        while true {
            do { return try await body() }
            catch let p as Permanent { throw p.error }
            catch {
                attempt += 1
                let passing: Bool = {
                    if error is CancellationError { return false }
                    if error is URLError { return true }
                    if case LampstandError.other = error { return true }
                    return false
                }()
                guard passing, attempt < times else { throw error }
                let wait = waits[min(attempt - 1, waits.count - 1)]
                change { $0.stage += " (trying again in \(Int(wait)) s)" }
                try await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
            }
        }
    }

    private struct Permanent: Error { let error: Error; init(_ e: Error) { error = e } }
}

/// A value behind a lock.
final class LockedBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T
    init(_ value: T) { self.value = value }
    func withLock<R>(_ body: (inout T) -> R) -> R { lock.withLock { body(&value) } }
}

/// An exclusive lock on a file, so the app and the MCP server don't both run the job.
/// The system lets go of it if the process ends.
final class RunLock: @unchecked Sendable {
    private let fd: Int32
    init?(_ url: URL) {
        fd = open(url.path, O_CREAT | O_RDWR, 0o644)
        guard fd >= 0 else { return nil }
        if flock(fd, LOCK_EX | LOCK_NB) != 0 { close(fd); return nil }
    }
    func release() { flock(fd, LOCK_UN); close(fd) }
}
