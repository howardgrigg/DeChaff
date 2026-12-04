import Foundation
import MCPServer
import DeChaffCore

extension DeChaffTools {
    /// The last step: send the finished episode to Lampstand, the church's management
    /// system, for the website and podcast.
    var publishToLampstand: MCPTool {
        MCPTool(name: "publish_to_lampstand", title: "Publish to Lampstand",
                description: "Final step after process_sermon: sends the finished MP3 to Lampstand (the church's "
                    + "management system) with its date, title, passage, series, preacher, YouTube link, summary, "
                    + "chapters and transcript (staff-only in Lampstand; times are on the episode's timeline). "
                    + "DeChaff must be connected first (Settings → Lampstand in the app).\n\n"
                    + "Run it first with check_only: true. That compares DeChaff's details with what Lampstand "
                    + "already has for that Sunday (the week's plan, and any sermon already added) and checks the "
                    + "series is one Lampstand knows. Tell the user about any differences, and ask whether to put it "
                    + "on the website now (publish: true) or save it in Lampstand to finish there (publish: false). "
                    + "Then send it. Sending again for the same Sunday updates that sermon, so retrying is safe.\n\n"
                    + "Use the website copy (or a short description written from the transcript) as summary, as plain "
                    + "text. Returns the sermon's website_url and lampstand_url.",
                inputSchema: Schema.object([
                    "output_path": Schema.string("The processed episode (MP3). Defaults to the episode last processed."),
                    "publish": Schema.boolean("true: on the website and podcast now. false: saved in Lampstand, not "
                        + "published. Required unless check_only."),
                    "check_only": Schema.boolean("Compare with Lampstand and check the series, without sending."),
                    "summary": Schema.string("A few sentences about the sermon, plain text."),
                    "title": Schema.string("Override the title (default: DeChaff's “Title, Reading”)."),
                    "passage": Schema.string("Override the Bible passage."),
                    "series": Schema.string("Override the series; must be one of Lampstand's series names."),
                    "preacher": Schema.string("Override the preacher."),
                    "youtube": Schema.string("Override the YouTube link (default: the video the recording came from)."),
                    "sermon_id": Schema.string("Only when Lampstand answered that the Sunday has more than one sermon: "
                        + "the id of the one to update."),
                    "wait_seconds": Schema.waitSeconds,
                ]),
                annotations: ["destructiveHint": false, "idempotentHint": true, "openWorldHint": true]) { raw, context in
            let args = Args(raw)
            let settings = AppSettings()
            guard let base = LampstandAccount.baseURL(settings.defaults) else {
                throw ToolError("Lampstand isn't set up. In DeChaff, open Settings → Lampstand, enter its address and "
                                + "choose Connect.")
            }
            guard let token = LampstandAccount.token else {
                throw ToolError("DeChaff isn't connected to Lampstand. In DeChaff, open Settings → Lampstand and "
                                + "choose Connect to Lampstand.")
            }
            let client = LampstandClient(base: base, token: token)

            let episode: ProcessedEpisode
            if let path = args.string("output_path") {
                let url = expandPath(path)
                guard let found = ProcessedEpisodeIndex.episode(at: url) else {
                    throw ToolError("DeChaff has no record of processing \(url.lastPathComponent). It's recorded when "
                                    + "process_sermon (or the app) makes it, so process it again first.")
                }
                episode = found
            } else if let plan = EpisodePlanFile.load(), let output = plan.processedOutput,
                      let found = ProcessedEpisodeIndex.episode(at: URL(fileURLWithPath: output)) {
                episode = found
            } else if let latest = ProcessedEpisodeIndex.latest() {
                episode = latest
            } else {
                throw ToolError("There's no processed episode to send. Run process_sermon first.")
            }
            guard FileManager.default.fileExists(atPath: episode.outputPath) else {
                throw ToolError("\(episode.outputPath) has gone.")
            }

            let words = await transcripts.words(for: URL(fileURLWithPath: episode.sourcePath))
            var upload = LampstandUpload(episode: episode, words: words, publish: try args.bool("publish") ?? false)
            if let v = args.string("title") { upload.title = v }
            if let v = args.string("passage") { upload.passage = v }
            if let v = args.string("series") { upload.series = v }
            if let v = args.string("preacher") { upload.preacher = v }
            if let v = args.string("youtube") { upload.youtube = v }
            if let v = args.string("summary") { upload.summary = v }
            if let v = args.string("sermon_id") { upload.sermonID = v }

            // Check against what Lampstand has before sending anything.
            let sunday: LampstandSunday, allSeries: [LampstandSeries]
            do {
                let me = try await client.me()
                guard me.can.sermons else { throw ToolError("\(me.name)'s Lampstand account can't add sermons.") }
                async let s = client.sunday(upload.preachedOn)
                async let list = client.series()
                (sunday, allSeries) = try await (s, list)
            } catch let error as LampstandError {
                throw ToolError(Self.lampstandMessage(error))
            }
            var problems: [JSONValue] = []
            if let series = upload.series,
               !allSeries.contains(where: { $0.name.caseInsensitiveCompare(series) == .orderedSame }) {
                let close = allSeries.prefix(8).map(\.name).joined(separator: "; ")
                problems.append(.string("Lampstand has no series called “\(series)”. Pass series with one of its names "
                                        + "(newest first: \(close)), or ask the user to add it in Lampstand's Service planner."))
            }
            let comparison = Self.compare(upload, with: sunday)
            let preview: [String: JSONValue] = [
                "lampstand_url": .string(base.absoluteString),
                "preached_on": .string(upload.preachedOn),
                "sending": [
                    "title": JSONValue(upload.title), "passage": JSONValue(upload.passage),
                    "series": JSONValue(upload.series), "preacher": JSONValue(upload.preacher),
                    "youtube": JSONValue(upload.youtube), "summary": .bool(upload.summary != nil),
                    "chapters": .number(Double(episode.chapters.count)),
                    "transcript_sentences": .number(Double(words.map { episode.transcriptSegments($0).count } ?? 0)),
                    "audio": .string(episode.outputPath),
                    "duration": .string(formatTime(episode.durationSeconds)),
                ],
                "lampstand_has": [
                    "title": JSONValue(sunday.title), "passage": JSONValue(sunday.passage),
                    "series": JSONValue(sunday.series), "preacher": JSONValue(sunday.preacher),
                    "sermons": .array(sunday.sermons.map(Self.sermonJSON)),
                ],
                "differences": .array(comparison.map { .string($0) }),
                "problems": .array(problems),
            ]
            if try args.bool("check_only") == true { return .json(.object(preview)) }
            guard try args.bool("publish") != nil else {
                throw ToolError("Say whether to publish it on the website now: publish true or false.")
            }
            guard problems.isEmpty else {
                throw ToolError(problems.compactMap(\.stringValue).joined(separator: "\n"))
            }
            if words == nil {
                upload.transcript = nil
            }
            let finalUpload = upload
            let job = jobs.start(kind: "lampstand", summary: "Send \(URL(fileURLWithPath: episode.outputPath).lastPathComponent) to Lampstand") { job in
                do {
                    let (sermon, created) = try await client.publish(finalUpload) { p in
                        job.update(progress: p, message: "Uploading")
                    }
                    var o = Self.sermonJSON(sermon).objectValue ?? [:]
                    o["result"] = .string(created ? "Added to Lampstand." : "Updated the sermon already in Lampstand.")
                    o["differences"] = .array(comparison.map { .string($0) })
                    if words == nil {
                        o["warning"] = "No transcript was sent: DeChaff has none cached for this recording."
                    }
                    return .object(o)
                } catch let error as LampstandError {
                    throw ToolError(Self.lampstandMessage(error))
                }
            }
            return .json(try await jobs.wait(for: job, upTo: try args.double("wait_seconds") ?? 60, context: context))
        }
    }

    static func sermonJSON(_ s: LampstandSermon) -> JSONValue {
        [
            "id": .string(s.id), "preached_on": JSONValue(s.preached_on), "title": JSONValue(s.title),
            "passage": JSONValue(s.passage), "series": JSONValue(s.series), "preacher": JSONValue(s.preacher),
            "published": .bool(s.published ?? false), "has_audio": .bool(s.audio?.url != nil),
            "website_url": JSONValue(s.website_url), "lampstand_url": JSONValue(s.lampstand_url),
        ]
    }

    /// Where DeChaff's details differ from what Lampstand has for that Sunday.
    static func compare(_ upload: LampstandUpload, with sunday: LampstandSunday) -> [String] {
        var notes: [String] = []
        func check(_ field: String, _ ours: String?, _ theirs: String?) {
            guard let ours, let theirs, !theirs.isEmpty,
                  ours.caseInsensitiveCompare(theirs) != .orderedSame else { return }
            notes.append("\(field): DeChaff has “\(ours)”, Lampstand's plan has “\(theirs)”.")
        }
        check("Passage", upload.passage, sunday.passage)
        check("Series", upload.series, sunday.series)
        check("Preacher", upload.preacher, sunday.preacher)
        if let title = upload.title, let theirs = sunday.title, !theirs.isEmpty,
           !title.localizedCaseInsensitiveContains(theirs) {
            notes.append("Title: DeChaff has “\(title)”, Lampstand's plan has “\(theirs)”.")
        }
        if sunday.sermons.count == 1 {
            notes.append("Lampstand already has a sermon for this Sunday; sending updates it.")
        } else if sunday.sermons.count > 1 {
            notes.append("Lampstand has \(sunday.sermons.count) sermons for this Sunday; pass sermon_id to choose one.")
        }
        return notes
    }

    static func lampstandMessage(_ error: LampstandError) -> String {
        switch error {
        case .reconnect(let m):
            LampstandAccount.deleteToken()
            return m + " DeChaff has forgotten its key: in DeChaff, open Settings → Lampstand and connect again."
        case .choose(let m, let sermons):
            return m + " Pass sermon_id with one of: "
                + sermons.map { "\($0.id) (\($0.title ?? "untitled"))" }.joined(separator: "; ")
        default:
            return error.localizedDescription
        }
    }
}
