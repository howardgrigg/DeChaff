import Foundation
import MCPServer
import DeChaffCore

extension DeChaffTools {
    /// Social clips: the optional step after Output. The assistant reads the transcript and
    /// picks the moments itself (it's Claude already), then this renders them.
    var makeSocialClips: MCPTool {
        MCPTool(name: "make_social_clips", title: "Make social clips",
                description: "Optional extra step after process_sermon: renders short portrait videos (1080×1920 "
                    + "MP4) from the sermon for Instagram Reels, TikTok, YouTube Shorts and Facebook, in the church's "
                    + "template (Settings → Social Clips): the speaker cropped to portrait top right, subtitles in a "
                    + "mood-coloured box below, the church's frame over the top and its outro over the end. Each clip's "
                    + "audio gets the episode's cleanup (voice isolation, compression, levelling, loudness).\n\n"
                    + "Choose the clips yourself from get_transcript, as SermonForge did: usually 10, each one "
                    + "continuous passage of whole sentences, 15–40 seconds (never under 10 or over 60), self-contained, "
                    + "inspiring or thought-provoking complete thoughts that make sense to someone who hasn't heard the "
                    + "rest of the sermon, spread across the sermon, not overlapping, and not announcements, prayers or "
                    + "long Bible readings. Give each a 3–6 word theme and the mood that fits it (the moods are listed "
                    + "in get_settings → social_clips). Show the user your picks before rendering.\n\n"
                    + "The video is the YouTube upload the recording came from (downloaded automatically, ~1 GB for a "
                    + "service, so the first run takes a few minutes) or video_path. Returns a job_id to poll with "
                    + "get_job if it runs past wait_seconds.",
                inputSchema: Schema.object([
                    "path": Schema.string("The recording (the source audio, as for process_sermon). Defaults to "
                        + "the episode in DeChaff (get_dechaff_plan)."),
                    "clips": Schema.array(Schema.object([
                        "start_word": Schema.integer("Transcript index of the first word spoken."),
                        "end_word": Schema.integer("Transcript index of the last word spoken."),
                        "theme": Schema.string("3–6 words saying what the clip is about; also the file name."),
                        "mood": Schema.string("Colour scheme, from get_settings → social_clips.moods."),
                    ], required: ["start_word", "end_word", "theme", "mood"]), "The clips, in any order."),
                    "video_path": Schema.string("The service video, if it wasn't downloaded from YouTube by DeChaff."),
                    "output_folder": Schema.string("Where to save. Defaults to a “– Social Clips” folder beside the "
                        + "processed episode."),
                    "wait_seconds": Schema.waitSeconds,
                ], required: ["clips"]),
                annotations: ["destructiveHint": false, "idempotentHint": false, "openWorldHint": true]) { raw, context in
            let args = Args(raw)
            let settings = AppSettings()
            let plan = EpisodePlanFile.load()
            let recording: URL
            if args.string("path") != nil {
                recording = try args.existingFile("path")
            } else if let plan, FileManager.default.fileExists(atPath: plan.sourcePath) {
                recording = URL(fileURLWithPath: plan.sourcePath)
            } else {
                throw ToolError("Give \"path\": there's no episode open in DeChaff.")
            }
            let words = try await requireTranscript(recording)

            guard let raw = try args.array("clips"), !raw.isEmpty else { throw ToolError("\"clips\" is empty.") }
            let moods = ClipMood.defaults
            var clips: [SocialClip] = []
            var warnings: [JSONValue] = []
            for (i, value) in raw.enumerated() {
                let c = Args(value)
                guard let first = try c.int("start_word"), let last = try c.int("end_word") else {
                    throw ToolError("clips[\(i)] needs start_word and end_word.")
                }
                guard words.indices.contains(first), words.indices.contains(last), first <= last else {
                    throw ToolError("clips[\(i)]: words \(first)–\(last) aren't in the transcript (0–\(words.count - 1)).")
                }
                let moodName = c.string("mood") ?? ""
                let mood = ClipMood.named(moodName, in: moods)
                if mood.name != moodName.lowercased() {
                    warnings.append(.string("clips[\(i)]: unknown mood “\(moodName)”, used \(mood.name)."))
                }
                guard let clip = SocialClip.make(theme: c.string("theme") ?? "Clip \(i + 1)", mood: mood.name,
                                                 firstWord: first, lastWord: last, words: words,
                                                 audioURL: recording) else { continue }
                if clip.duration < 10 || clip.duration > 60 {
                    warnings.append(.string(String(format: "“%@” is %.0f s; social clips work best at 15–60 s.",
                                                   clip.theme, clip.duration)))
                }
                clips.append(clip)
            }

            let folder: URL
            if let given = args.string("output_folder") {
                folder = expandPath(given)
            } else if let plan, plan.sourcePath == recording.path, let episode = plan.processedOutput {
                folder = SocialClipMaker.outputFolder(forEpisode: URL(fileURLWithPath: episode))
            } else {
                let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first!
                folder = SocialClipMaker.outputFolder(forEpisode: downloads.appendingPathComponent(
                    recording.deletingPathExtension().lastPathComponent + ".mp3"))
            }
            let givenVideo = try args.string("video_path").map { _ in try args.existingFile("video_path") }
            if let givenVideo {
                guard await ClipVideoSource.hasVideo(givenVideo) else {
                    throw ToolError("\(givenVideo.lastPathComponent) has no picture.")
                }
                SourceVideoIndex.record(audio: recording, videoFile: givenVideo)
            }

            let options = ProcessingOptions(
                compressorThreshold: Float(settings.compressorThreshold),
                compressorHeadRoom: Float(settings.compressorHeadRoom),
                compressorAttack: Float(settings.compressorAttack),
                compressorRelease: Float(settings.compressorRelease),
                compressorMakeupGain: Float(settings.compressorMakeupGain))
            let template = ClipTemplate.installed
            if template.frameImage == nil {
                warnings.append("No template is set in DeChaff → Settings → Social Clips, so the clips are unbranded.")
            }
            let chosen = clips, finalWarnings = warnings

            let job = jobs.start(kind: "clips", summary: "Make \(chosen.count) social clips") { job in
                // The download is most of the wait on a first run; give it the first 40%.
                let video = try await ClipVideoSource.resolve(
                    for: recording, client: YtDlpClient.installed,
                    onStart: { process in job.onCancel { process.terminate() } },
                    onProgress: { p in job.update(progress: p * 0.4, message: "Downloading the service video") })
                let maker = SocialClipMaker()
                job.onCancel { maker.cancel() }
                let made = try await maker.make(
                    clips: chosen, words: words, recording: recording, video: video, folder: folder,
                    template: template, audioOptions: options,
                    progress: { i, p in job.update(progress: 0.4 + 0.6 * p,
                                                   message: "Clip \(min(i + 1, chosen.count)) of \(chosen.count)") },
                    log: { job.appendLog($0) })
                return [
                    "folder": .string(folder.path),
                    "clips": .array(chosen.sorted { $0.start < $1.start }.enumerated().map { i, c in
                        let file = folder.appendingPathComponent(c.fileName(number: i + 1))
                        return [
                            "file": made.contains(file) ? .string(file.path) : .null,
                            "theme": .string(c.theme), "mood": .string(c.mood),
                            "start": timeJSON(c.start), "seconds": rounded(c.duration, 1),
                        ]
                    }),
                    "made": .number(Double(made.count)),
                    "warnings": .array(finalWarnings + job.log.filter { $0.hasPrefix("⚠️") }.map { .string($0) }),
                    "next_step": "reveal_in_finder on the folder shows the clips, ready to post.",
                ]
            }
            return .json(try await jobs.wait(for: job, upTo: try args.double("wait_seconds") ?? 40, context: context))
        }
    }

    /// Social-clip settings for get_settings.
    static var socialClipsJSON: JSONValue {
        let t = ClipTemplate.installed
        return [
            "template": [
                "frame": JSONValue(t.frameImage?.path),
                "outro": JSONValue(t.outroVideo?.path),
                "font": JSONValue(t.captionFont?.path),
            ],
            "moods": .array(ClipMood.defaults.map {
                ["name": .string($0.name), "background": .string($0.background), "text": .string($0.text)]
            }),
            "suggested_count": .number(Double(AppSettings().defaults.object(forKey: "dechaff.clips.count") as? Int ?? 10)),
        ]
    }
}
