import SwiftUI
import AppKit
import DeChaffCore

/// The optional step after Output: Claude picks the sermon's best moments, the user
/// reviews them, and DeChaff renders each as a portrait video in the church's template.
@MainActor
final class SocialClipsModel: ObservableObject {
    enum Phase: Equatable { case idle, choosing, review, rendering, done }

    @AppStorage("dechaff.clips.enabled") var enabled = false
    @AppStorage("dechaff.clips.count") var clipCount = 10

    @Published var phase: Phase = .idle
    @Published var clips: [SocialClip] = []
    @Published var included: Set<UUID> = []
    /// Clips the user made themselves; Claude's "Choose Again" leaves these alone.
    @Published var customIDs: Set<UUID> = []
    @Published var error: String?

    // The service video
    @Published var videoURL: URL?
    @Published var videoDownloadProgress: Double?
    @Published var videoError: String?

    // Rendering
    @Published var renderProgress: Double = 0
    @Published var renderingIndex = 0
    @Published var logs: [String] = []
    @Published var outputFolder: URL?
    @Published var madeFiles: [URL] = []

    /// The recording these clips belong to; everything resets when it changes.
    private var recording: URL?
    private(set) var words: [TranscriptWord] = []
    /// The kept sermon as sentences — what Claude reads and the clip picker shows.
    private(set) var sentences: [TranscriptSentence] = []
    /// Which kept span each word is in, so a clip can't cross a section that was cut out.
    private var wordSpan: [Int: Int] = [:]
    private var chooseTask: Task<Void, Never>?
    private var videoTask: Task<Void, Never>?
    private var renderTask: Task<Void, Never>?
    private var downloadProcess: Process?
    private var maker: SocialClipMaker?

    var moods: [ClipMood] { ClipMood.defaults }
    var includedClips: [SocialClip] { clips.filter { included.contains($0.id) } }

    // MARK: - Choosing clips

    /// Loads the episode's transcript (as processed: its trim, minus cut sections) and
    /// starts fetching the video, since the download is the slow part. False if there's
    /// nothing to make clips from yet.
    @discardableResult
    func prepare(from model: ProcessingModel) -> Bool {
        guard let recording = model.inputURL else { return false }
        resetIfNewRecording(recording)
        guard !model.trimWords.isEmpty else {
            error = "The transcript isn't ready yet. Try again once it has finished."
            return false
        }
        if words.count != model.trimWords.count || sentences.isEmpty {
            words = model.trimWords
            sentences = TranscriptSentences.split(words, spans: model.keptSpans)
            wordSpan = [:]
            for s in sentences { for i in s.firstWord...s.lastWord { wordSpan[i] = s.span } }
        }
        guard !sentences.isEmpty else {
            error = "There's no transcript inside the trimmed sermon to make clips from."
            return false
        }
        fetchVideo()
        return true
    }

    /// Asks Claude for clips. Any clips the user made themselves are kept, and Claude's
    /// picks that overlap them are dropped.
    func chooseClips(from model: ProcessingModel) {
        guard prepare(from: model), let recording else { return }
        guard let keyData = KeychainHelper.load(account: "claude-api-key"),
              let apiKey = String(data: keyData, encoding: .utf8), !apiKey.isEmpty else {
            error = "Choosing clips needs a Claude API key. Add one in Settings → AI Assistant — or add your own clips."
            return
        }
        let sentences = self.sentences
        error = nil
        phase = .choosing

        let words = self.words
        let count = clipCount
        let system = ClipSuggestions.systemPrompt(count: count, moods: moods)
        let transcript = ClipSuggestions.transcript(sentences)
        let aiModel = model.aiModel
        chooseTask?.cancel()
        chooseTask = Task {
            do {
                let reply = try await ClaudeAPIClient.sendMessage(apiKey: apiKey, model: aiModel,
                                                                  systemPrompt: system, transcript: transcript)
                let choices = try ClipSuggestions.parse(reply)
                // Refining each cut reads a little audio around it, so do it off the main thread.
                let made = await Task.detached(priority: .userInitiated) {
                    ClipSuggestions.clips(from: choices, sentences: sentences, words: words, audioURL: recording)
                }.value
                guard !Task.isCancelled else { return }
                let custom = clips.filter { customIDs.contains($0.id) }
                let fresh = made.filter { c in
                    !custom.contains { $0.firstWord <= c.lastWord && c.firstWord <= $0.lastWord }
                }
                guard !fresh.isEmpty else { throw ClipError("Claude didn't suggest any usable clips. Try again.") }
                clips = (custom + fresh).sorted { $0.start < $1.start }
                included = included.intersection(customIDs).union(fresh.map(\.id))
                phase = .review
            } catch is CancellationError {
            } catch {
                guard !Task.isCancelled else { return }
                self.error = error.localizedDescription
                phase = .idle
            }
        }
    }

    func cancelChoosing() {
        chooseTask?.cancel()
        phase = clips.isEmpty ? .idle : .review
    }

    // MARK: - The service video

    /// Finds the video the recording came from, downloading it from YouTube if needed.
    func fetchVideo() {
        guard let recording, videoURL == nil, videoTask == nil else { return }
        videoError = nil
        videoTask = Task {
            defer { videoTask = nil; downloadProcess = nil; videoDownloadProgress = nil }
            do {
                let url = try await ClipVideoSource.resolve(
                    for: recording, client: YtDlpClient.installed,
                    onStart: { process in await MainActor.run { self.downloadProcess = process; self.videoDownloadProgress = 0 } },
                    onProgress: { p in await MainActor.run { self.videoDownloadProgress = p } })
                guard self.recording == recording else { return }
                videoURL = url
            } catch {
                guard self.recording == recording, !Task.isCancelled else { return }
                videoError = error.localizedDescription
            }
        }
    }

    /// Lets the user pick the service video when DeChaff can't find or fetch it.
    func chooseVideoFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.movie, .mpeg4Movie, .quickTimeMovie]
        panel.message = "Choose the video of this service — the same recording the audio came from."
        guard panel.runModal() == .OK, let url = panel.url, let recording else { return }
        Task {
            guard await ClipVideoSource.hasVideo(url) else {
                videoError = "That file has no picture."
                return
            }
            SourceVideoIndex.record(audio: recording, videoFile: url)
            videoTask?.cancel(); downloadProcess?.terminate()
            videoURL = url
            videoError = nil
        }
    }

    // MARK: - Rendering

    func render(from model: ProcessingModel) {
        guard let recording, !includedClips.isEmpty else { return }
        guard let episode = model.outputURL else {
            error = "Process the episode first — clips are saved beside it."
            return
        }
        error = nil
        phase = .rendering
        renderProgress = 0
        renderingIndex = 0
        logs = []
        madeFiles = []
        let folder = SocialClipMaker.outputFolder(forEpisode: episode)
        outputFolder = folder
        let clips = includedClips
        let words = self.words
        let template = ClipTemplate.installed
        // The episode's own processing settings, so the clips sound like the podcast.
        let options = ProcessingOptions(
            voiceIsolation: model.doIsolation, compression: model.doCompression,
            normalization: model.doNormalization, targetLUFS: model.targetLUFS,
            slowLeveler: model.doSlowLeveler,
            compressorThreshold: Float(model.compressorThreshold), compressorHeadRoom: Float(model.compressorHeadRoom),
            compressorAttack: Float(model.compressorAttack), compressorRelease: Float(model.compressorRelease),
            compressorMakeupGain: Float(model.compressorMakeupGain))
        let maker = SocialClipMaker()
        self.maker = maker

        renderTask = Task {
            do {
                if videoURL == nil {
                    logs.append("Waiting for the service video…")
                    fetchVideo()
                    await videoTask?.value
                }
                guard let video = videoURL else {
                    throw ClipError(videoError ?? "The service video isn't available.")
                }
                let made = try await maker.make(
                    clips: clips, words: words, recording: recording, video: video, folder: folder,
                    template: template, audioOptions: options,
                    progress: { index, p in Task { @MainActor in self.renderingIndex = index; self.renderProgress = p } },
                    log: { line in Task { @MainActor in self.logs.append(line) } })
                madeFiles = made
                phase = .done
                if made.count < clips.count {
                    error = "\(clips.count - made.count) clip\(clips.count - made.count == 1 ? "" : "s") couldn't be made — see details."
                }
            } catch is CancellationError {
                phase = .review
                logs.append("⏹ Cancelled")
            } catch {
                self.error = error.localizedDescription
                phase = .review
            }
            self.maker = nil
        }
    }

    func cancelRendering() {
        maker?.cancel()
        renderTask?.cancel()
    }

    func revealOutput() {
        if !madeFiles.isEmpty {
            NSWorkspace.shared.activateFileViewerSelecting(madeFiles)
        } else if let outputFolder {
            NSWorkspace.shared.open(outputFolder)
        }
    }

    // MARK: - Editing

    func binding(for clip: SocialClip) -> Binding<SocialClip> {
        Binding(get: { [weak self] in self?.clips.first { $0.id == clip.id } ?? clip },
                set: { [weak self] new in
                    guard let self, let i = self.clips.firstIndex(where: { $0.id == clip.id }) else { return }
                    self.clips[i] = new
                })
    }

    func isIncluded(_ clip: SocialClip) -> Binding<Bool> {
        Binding(get: { [weak self] in self?.included.contains(clip.id) ?? false },
                set: { [weak self] on in
                    if on { self?.included.insert(clip.id) } else { self?.included.remove(clip.id) }
                })
    }

    /// Why a passage can't be a clip, or nil when it can.
    func problem(firstWord: Int, lastWord: Int) -> String? {
        guard let a = wordSpan[firstWord], let b = wordSpan[lastWord] else {
            return "Choose words from the kept sermon."
        }
        if a != b { return "A clip can't run across a section you cut out." }
        return nil
    }

    /// Adds a passage the user picked, or changes `replacing`'s passage, theme and colours.
    /// The cuts are refined into the silence around the words, as Claude's clips are.
    func saveClip(firstWord: Int, lastWord: Int, theme: String, mood: String, replacing id: UUID? = nil) {
        guard let recording, problem(firstWord: firstWord, lastWord: lastWord) == nil else { return }
        let words = self.words
        let name = theme.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? Self.defaultTheme(words[firstWord...min(lastWord, firstWord + 5)].map(\.text))
            : theme
        Task {
            let made = await Task.detached(priority: .userInitiated) {
                SocialClip.make(theme: name, mood: mood, firstWord: firstWord, lastWord: lastWord,
                                words: words, audioURL: recording)
            }.value
            guard var clip = made, self.recording == recording else { return }
            if let id, let i = clips.firstIndex(where: { $0.id == id }) {
                clip.id = id
                clips[i] = clip
            } else {
                clips.append(clip)
                customIDs.insert(clip.id)
                included.insert(clip.id)
            }
            clips.sort { $0.start < $1.start }
            if phase == .idle || phase == .done { phase = .review }
        }
    }

    func removeClip(_ id: UUID) {
        clips.removeAll { $0.id == id }
        included.remove(id)
        customIDs.remove(id)
        if clips.isEmpty { phase = .idle }
    }

    /// "Grace is free" from a passage's first few words.
    static func defaultTheme(_ words: [String]) -> String {
        let text = words.prefix(5).joined(separator: " ")
            .trimmingCharacters(in: CharacterSet.punctuationCharacters.union(.whitespaces))
        return text.isEmpty ? "Clip" : text.prefix(1).uppercased() + text.dropFirst()
    }

    /// Back to the start, keeping the video.
    func startOver() {
        clips = []; included = []; customIDs = []; phase = .idle; error = nil; logs = []; madeFiles = []
    }

    private func resetIfNewRecording(_ url: URL) {
        guard recording != url else { return }
        chooseTask?.cancel(); videoTask?.cancel(); downloadProcess?.terminate()
        recording = url
        videoURL = nil; videoError = nil; videoDownloadProgress = nil
        startOver()
    }

    /// Called when a different recording is loaded.
    func recordingChanged(to url: URL?) {
        guard let url else { return }
        if recording != nil && recording != url { resetIfNewRecording(url) }
    }
}
