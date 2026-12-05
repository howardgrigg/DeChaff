import Foundation
import MCPServer
import DeChaffCore

extension DeChaffTools {
    /// A one-off job: transcribe Lampstand's past sermons and send the transcripts back.
    var transcribeBackCatalogue: MCPTool {
        MCPTool(name: "transcribe_back_catalogue", title: "Transcribe past sermons for Lampstand",
                description: "A one-off job, separate from the weekly steps: finds the sermons in Lampstand with no "
                    + "transcript (newest first), downloads each recording as published, transcribes the whole file "
                    + "on-device and sends the transcript to Lampstand (only the transcript; nothing else about the "
                    + "sermon changes). About 340 sermons take many hours, so it runs as a job: poll with get_job.\n\n"
                    + "Safe to stop and start: it asks Lampstand what's left before each sermon. A sermon that fails "
                    + "(download, transcription, or Lampstand turning the transcript down) is logged and put on a skip "
                    + "list so later runs pass it by; retry_skipped clears that list. The Mac is kept awake while it "
                    + "runs. Try limit: 2 first and check those sermons on Lampstand's Sermons page.\n\n"
                    + "Calling it while it's running returns its progress; stop: true stops it after the current "
                    + "sermon (cancel_job stops at once, losing that sermon's work). DeChaff must be connected to "
                    + "Lampstand (Settings → Lampstand in the app). The app has the same job: File → Transcribe Past "
                    + "Sermons for Lampstand….",
                inputSchema: Schema.object([
                    "limit": Schema.integer("Stop after this many sermons (for a trial run). Default: all of them."),
                    "stop": Schema.boolean("Stop the running job after the sermon it's on."),
                    "retry_skipped": Schema.boolean("Clear the skip list first, so sermons that failed before are "
                        + "tried again."),
                    "wait_seconds": Schema.waitSeconds,
                ]),
                annotations: ["destructiveHint": false, "idempotentHint": true, "openWorldHint": true]) { raw, context in
            let args = Args(raw)
            let wait = try args.double("wait_seconds") ?? 20

            if let running = jobs.all.last(where: { $0.kind == "back-catalogue" && $0.state == .running }) {
                if try args.bool("stop") == true {
                    BackCatalogueTranscriber.current?.stopAfterCurrent()
                    running.update(progress: running.progress, message: "Stopping after the current sermon…")
                }
                return .json(try await jobs.wait(for: running, upTo: wait, context: context))
            }
            if try args.bool("stop") == true {
                if BackCatalogueTranscriber.current == nil, BackCatalogueTranscriber.isRunningElsewhere {
                    throw ToolError("It's running in the DeChaff app: stop it there (File → Transcribe Past Sermons for Lampstand…).")
                }
                return .json(["status": "Not running."])
            }

            let settings = AppSettings()
            guard let base = LampstandAccount.baseURL(settings.defaults), let token = LampstandAccount.token else {
                throw ToolError("DeChaff isn't connected to Lampstand. In DeChaff, open Settings → Lampstand and "
                                + "choose Connect to Lampstand.")
            }
            if try args.bool("retry_skipped") == true { BackCatalogueTranscriber.clearSkipList() }
            let limit = try args.int("limit")
            let runner = BackCatalogueTranscriber(client: LampstandClient(base: base, token: token), limit: limit)
            let summary = "Transcribe past sermons" + (limit.map { " (limit \($0))" } ?? "")

            let job = jobs.start(kind: "back-catalogue", summary: summary) { job in
                final class Counter: @unchecked Sendable { var logged = 0 }
                let counter = Counter()
                do {
                    let message = try await runner.run { s in
                        job.update(progress: Self.backCatalogueProgress(s, limit: limit), message: Self.backCatalogueLine(s))
                        for f in s.failures.dropFirst(counter.logged) {
                            job.appendLog("Failed: \(f.item.label) (\(f.item.id)): \(f.reason)")
                        }
                        counter.logged = s.failures.count
                    }
                    return Self.backCatalogueResult(runner.snapshot, message: message)
                } catch let e as LampstandError {
                    throw ToolError(Self.lampstandMessage(e))
                }
            }
            return .json(try await jobs.wait(for: job, upTo: wait, context: context))
        }
    }

    static func backCatalogueLine(_ s: BackCatalogueTranscriber.Status) -> String {
        var parts = ["\(s.done) done this run"]
        if let left = s.left { parts.append("\(left) left") }
        if !s.failures.isEmpty { parts.append("\(s.failures.count) failed") }
        var line = parts.joined(separator: ", ")
        if let c = s.current {
            line += " — now \(c.label): \(s.stage)"
            if s.stage.hasPrefix("Transcribing") { line += " \(Int(s.progress * 100))%" }
        } else if !s.stage.isEmpty {
            line += " — \(s.stage)"
        }
        if s.stopping { line += " (stopping after this one)" }
        return line
    }

    static func backCatalogueProgress(_ s: BackCatalogueTranscriber.Status, limit: Int?) -> Double {
        let finished = Double(s.done + s.failures.count)
        let total = limit.map(Double.init) ?? Double(s.done + s.failures.count + (s.left ?? 0))
        guard total > 0 else { return 0 }
        let current = s.current == nil ? 0 : s.progress
        return min(0.99, (finished + current) / total)
    }

    static func backCatalogueResult(_ s: BackCatalogueTranscriber.Status, message: String) -> JSONValue {
        var o: [String: JSONValue] = [
            "result": .string(message),
            "done": .number(Double(s.done)),
            "log": .string(BackCatalogueTranscriber.logURL.path),
        ]
        if let left = s.left { o["left"] = .number(Double(left)) }
        if !s.failures.isEmpty {
            o["failures"] = .array(s.failures.map {
                .object(["id": .string($0.item.id), "date": .string($0.item.date), "title": .string($0.item.title),
                         "reason": .string($0.reason), "on_skip_list": .bool($0.skipped)])
            })
        }
        return .object(o)
    }
}
