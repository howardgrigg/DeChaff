import Foundation
import AVFoundation

// MARK: - Which video goes with a recording

/// Remembers which YouTube video each downloaded recording came from, and where its
/// picture was saved once fetched, so social clips can be made from an episode however
/// it was loaded — in the app or by the MCP server.
public enum SourceVideoIndex {
    struct Entry: Codable {
        var webURL: String?
        var videoPath: String?
    }

    static var url: URL { YtDlpPaths.supportDirectory.appendingPathComponent("source-videos.json") }
    private static let lock = NSLock()

    static func load() -> [String: Entry] {
        guard let data = try? Data(contentsOf: url) else { return [:] }
        return (try? JSONDecoder().decode([String: Entry].self, from: data)) ?? [:]
    }

    static func update(_ audio: URL, _ change: (inout Entry) -> Void) {
        lock.lock(); defer { lock.unlock() }
        var all = load().filter { FileManager.default.fileExists(atPath: $0.key) }
        var entry = all[audio.path] ?? Entry()
        change(&entry)
        all[audio.path] = entry
        try? FileManager.default.createDirectory(at: YtDlpPaths.supportDirectory, withIntermediateDirectories: true)
        try? JSONEncoder().encode(all).write(to: url, options: .atomic)
    }

    public static func record(audio: URL, webURL: String) {
        update(audio) { $0.webURL = webURL }
    }

    public static func record(audio: URL, videoFile: URL) {
        update(audio) { $0.videoPath = videoFile.path }
    }

    /// The YouTube (or other) URL the recording was downloaded from.
    public static func webURL(for audio: URL) -> String? { load()[audio.path]?.webURL }

    /// A video file already saved for the recording, if it's still there.
    public static func videoFile(for audio: URL) -> URL? {
        guard let path = load()[audio.path]?.videoPath, FileManager.default.fileExists(atPath: path) else { return nil }
        return URL(fileURLWithPath: path)
    }
}

public enum ClipVideoSource {
    /// True when the file has a picture (a video file loaded directly).
    public static func hasVideo(_ url: URL) async -> Bool {
        let tracks = try? await AVURLAsset(url: url).loadTracks(withMediaType: .video)
        return !(tracks ?? []).isEmpty
    }

    /// The video to cut clips from, without downloading: the recording itself when it's a
    /// video file, or the video saved for it earlier.
    public static func existing(for recording: URL) async -> URL? {
        if await hasVideo(recording) { return recording }
        return SourceVideoIndex.videoFile(for: recording)
    }

    /// The video to cut clips from, downloading it from the recording's YouTube URL if needed.
    public static func resolve(for recording: URL, client: YtDlpClient?,
                               onStart: @escaping @Sendable (Process) async -> Void = { _ in },
                               onProgress: @escaping @Sendable (Double) async -> Void = { _ in }) async throws -> URL {
        if let found = await existing(for: recording) { return found }
        guard let web = SourceVideoIndex.webURL(for: recording) else {
            throw ClipError("DeChaff doesn't know which video this recording came from. Choose the service video file.")
        }
        guard let client else { throw YtDlpError.notInstalled }
        let file = try await client.downloadVideo(url: web, onStart: onStart, onLine: { line in
            if let p = YtDlpClient.parseProgress(line) { await onProgress(p) }
        })
        SourceVideoIndex.record(audio: recording, videoFile: file)
        return file
    }
}

// MARK: - Making the clips

/// Makes the reels for a set of clips: cleans each clip's audio with the episode's own
/// processing chain (voice isolation, compression, levelling, loudness — no silence
/// shortening, so the picture stays in sync), then renders it into the template.
public final class SocialClipMaker: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var activeProcessor: VoiceIsolationProcessor?

    public init() {}

    public func cancel() {
        lock.lock(); cancelled = true; let p = activeProcessor; lock.unlock()
        p?.cancel()
    }

    public var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }

    /// The folder clips for an episode are saved in: beside the episode, named after it.
    public static func outputFolder(forEpisode episode: URL) -> URL {
        episode.deletingLastPathComponent()
            .appendingPathComponent(episode.deletingPathExtension().lastPathComponent + " – Social Clips", isDirectory: true)
    }

    /// Renders each clip into `folder`, numbered in sermon order. `progress` reports the
    /// clip being worked on (0-based) and the overall fraction done. Returns the files made;
    /// a clip that fails is logged and skipped.
    public func make(clips: [SocialClip], words: [TranscriptWord], recording: URL, video: URL,
                     folder: URL, template: ClipTemplate, audioOptions: ProcessingOptions,
                     progress: @escaping @Sendable (Int, Double) -> Void = { _, _ in },
                     log: @escaping @Sendable (String) -> Void = { _ in }) async throws -> [URL] {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let style = ReelRenderer.CaptionStyle(fontURL: template.captionFont)
        let ordered = clips.sorted { $0.start < $1.start }
        var made: [URL] = []

        for (i, clip) in ordered.enumerated() {
            if isCancelled { throw CancellationError() }
            let base = Double(i) / Double(ordered.count)
            let share = 1 / Double(ordered.count)
            progress(i, base)
            log("🎬 Clip \(i + 1) of \(ordered.count): \(clip.theme)")

            // 1. Audio, cleaned up and levelled on its own.
            let tempAudio = FileManager.default.temporaryDirectory
                .appendingPathComponent("dechaff-clip-\(UUID().uuidString).wav")
            defer { try? FileManager.default.removeItem(at: tempAudio) }
            var options = audioOptions
            options.trimInSeconds = clip.start
            options.trimOutSeconds = clip.end
            options.excludedRanges = []
            options.shortenSilences = false
            options.monoOutput = false
            options.outputFormat = .wav
            let processor = VoiceIsolationProcessor()
            lock.withLock { activeProcessor = processor }
            let ok = await Task.detached(priority: .userInitiated) {
                // The passes report every few thousand samples; pass on 2% steps.
                var last = -1.0
                return processor.process(inputPath: recording.path, outputPath: tempAudio.path, options: options,
                                         progressHandler: { p in
                                             guard p - last >= 0.02 else { return }
                                             last = p
                                             progress(i, base + share * 0.4 * p)
                                         },
                                         logHandler: { _ in })
            }.value
            lock.withLock { activeProcessor = nil }
            if isCancelled { throw CancellationError() }
            guard ok else {
                log("⚠️ Couldn't process the audio for “\(clip.theme)” — skipped.")
                continue
            }

            // 2. Picture.
            let output = folder.appendingPathComponent(clip.fileName(number: i + 1))
            let captions = ReelRenderer.captions(for: clip, words: words, style: style)
            let request = ReelRenderRequest(videoURL: video, audioURL: tempAudio, clip: clip,
                                            template: template, outputURL: output)
            do {
                try await ReelRenderer().render(request, captions: captions, style: style,
                                                progress: { p in progress(i, base + share * (0.4 + 0.6 * p)) },
                                                isCancelled: { [weak self] in self?.isCancelled ?? true })
                made.append(output)
                log("✅ \(output.lastPathComponent)")
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                log("⚠️ “\(clip.theme)” failed: \(error.localizedDescription)")
            }
        }
        progress(ordered.count, 1)
        return made
    }
}
