import Foundation

/// What DeChaff knows about an episode it has written: where its audio came from, how the
/// source timeline (S) maps onto the finished file (O), and its tags. Saved for every
/// episode so a later step — publishing to Lampstand, from the app or the MCP server —
/// can place the transcript on the episode's timeline long after processing finished.
public struct ProcessedEpisode: Codable, Equatable, Sendable {
    public struct Span: Codable, Equatable, Sendable {
        public var start: Double
        public var end: Double
    }
    public struct Silence: Codable, Equatable, Sendable {
        public var start: Double
        public var end: Double
        public var kept: Double
    }
    public struct Marker: Codable, Equatable, Sendable {
        /// Seconds into the finished episode (O).
        public var time: Double
        public var title: String
    }

    public var outputPath: String
    public var sourcePath: String
    /// Kept spans of the source (S): the trim minus any cut sections.
    public var kept: [Span]
    /// Silences shortened in the kept audio (K).
    public var silences: [Silence]
    /// Chapters as written to the file (O).
    public var chapters: [Marker]
    public var durationSeconds: Double
    public var title: String
    public var reading: String
    public var preacher: String
    public var series: String
    public var date: Date
    public var processedAt: Date
    /// The video the recording was downloaded from, kept here because the downloaded
    /// recording is a temporary file whose own record goes with it.
    public var youtube: String?

    public init(outputPath: String, sourcePath: String, kept: [KeptSpan], silences: [SilenceSegment],
                chapters: [Chapter], durationSeconds: Double, tags: SermonTags, processedAt: Date = Date()) {
        self.outputPath = outputPath
        self.sourcePath = sourcePath
        self.kept = kept.map { Span(start: $0.start, end: $0.end) }
        self.silences = silences.map { Silence(start: $0.startSeconds, end: $0.endSeconds, kept: $0.keptSeconds) }
        self.chapters = chapters.map { Marker(time: $0.timeSeconds, title: $0.title) }
        self.durationSeconds = durationSeconds
        self.title = tags.title
        self.reading = tags.reading
        self.preacher = tags.preacher
        self.series = tags.series
        self.date = tags.date
        self.processedAt = processedAt
        self.youtube = SourceVideoIndex.webURL(for: URL(fileURLWithPath: sourcePath))
    }

    public var keptSpans: [KeptSpan] { kept.map { KeptSpan(start: $0.start, end: $0.end) } }
    var silenceSegments: [SilenceSegment] {
        silences.map { SilenceSegment(startSeconds: $0.start, endSeconds: $0.end, keptSeconds: $0.kept) }
    }

    /// "Title, Reading", as in the MP3's title tag.
    public var joinedTitle: String { [title, reading].filter { !$0.isEmpty }.joined(separator: ", ") }

    /// Where a source time (S) is heard in the finished episode (O) — the same mapping the
    /// chapters get: through the trim and cut sections, then the shortened silences.
    public func outputTime(_ source: Double) -> Double {
        let k = sourceToKept(source, keptRanges: keptSpans)
        return silences.isEmpty ? k : remapChapterTime(k, using: silenceSegments)
    }

    // MARK: Podcasting 2.0 JSON

    /// The episode's chapters as Podcasting 2.0 JSON chapters.
    public var chaptersJSON: String {
        let list: [[String: Any]] = chapters.map { ["startTime": round3($0.time), "title": $0.title] }
        return Self.json(["version": "1.2.0", "chapters": list])
    }

    /// One transcript segment a sentence, on the episode's timeline. Words outside the trim
    /// or in a cut section are left out.
    public func transcriptSegments(_ words: [TranscriptWord]) -> [(start: Double, end: Double, text: String)] {
        TranscriptSentences.split(words, spans: keptSpans).compactMap { s in
            let start = outputTime(s.start)
            let end = max(start, outputTime(min(s.end, kept[s.span].end)))
            let text = s.text.trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : (start, end, text)
        }
    }

    /// The transcript as Podcasting 2.0 JSON, one segment a sentence.
    public func transcriptJSON(_ words: [TranscriptWord]) -> String {
        let segments: [[String: Any]] = transcriptSegments(words).map {
            ["startTime": round3($0.start), "endTime": round3($0.end), "body": $0.text]
        }
        return Self.json(["version": "1.0.0", "segments": segments])
    }

    private func round3(_ x: Double) -> Double { (x * 1000).rounded() / 1000 }

    static func json(_ object: [String: Any]) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }
}

/// Every episode DeChaff has written, by output path, in Application Support.
public enum ProcessedEpisodeIndex {
    static var url: URL { YtDlpPaths.supportDirectory.appendingPathComponent("processed-episodes.json") }
    private static let lock = NSLock()

    private static var encoder: JSONEncoder {
        let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; e.outputFormatting = [.sortedKeys]; return e
    }
    private static var decoder: JSONDecoder {
        let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d
    }

    static func load() -> [String: ProcessedEpisode] {
        guard let data = try? Data(contentsOf: url) else { return [:] }
        return (try? decoder.decode([String: ProcessedEpisode].self, from: data)) ?? [:]
    }

    /// Saves `episode`, dropping records whose file has gone.
    public static func record(_ episode: ProcessedEpisode) {
        lock.withLock {
            var all = load().filter { FileManager.default.fileExists(atPath: $0.key) }
            all[episode.outputPath] = episode
            try? FileManager.default.createDirectory(at: YtDlpPaths.supportDirectory, withIntermediateDirectories: true)
            try? encoder.encode(all).write(to: url, options: .atomic)
        }
    }

    public static func episode(at output: URL) -> ProcessedEpisode? {
        load()[output.standardizedFileURL.path] ?? load()[output.path]
    }

    /// The most recently processed episode that's still on disk.
    public static func latest() -> ProcessedEpisode? {
        load().values.filter { FileManager.default.fileExists(atPath: $0.outputPath) }
            .max { $0.processedAt < $1.processedAt }
    }
}
