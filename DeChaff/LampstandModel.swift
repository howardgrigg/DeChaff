import SwiftUI
import AppKit
import DeChaffCore

/// DeChaff's connection to Lampstand, shared by Settings and the finished screen.
/// Connecting is OAuth for native apps: the browser signs in, then opens
/// a one-off address on 127.0.0.1 with a code that is swapped for a key kept in the Keychain.
@MainActor
final class LampstandConnection: ObservableObject {
    static let shared = LampstandConnection()

    @AppStorage(LampstandAccount.urlKey) var urlText = ""
    @AppStorage("dechaff.lampstand.name") private var savedName = ""

    @Published private(set) var isConnected = LampstandAccount.hasToken
    @Published private(set) var isConnecting = false
    @Published private(set) var canAddSermons = true
    @Published var error: String?

    private var connectTask: Task<Void, Never>?

    var baseURL: URL? { LampstandAccount.normalisedURL(urlText) }
    var isSetUp: Bool { baseURL != nil }
    var name: String { savedName }

    var client: LampstandClient? {
        guard let baseURL, isConnected, let token = LampstandAccount.token else { return nil }
        return LampstandClient(base: baseURL, token: token)
    }

    /// Opens Lampstand's Connect page in the browser and waits for the answer on a
    /// loopback address only this copy of DeChaff is listening on.
    func connect() {
        guard let baseURL else {
            error = "Enter Lampstand's address first."
            return
        }
        connectTask?.cancel()
        error = nil
        isConnecting = true
        connectTask = Task {
            defer { isConnecting = false; connectTask = nil }
            var redirect: LoopbackRedirect?
            do {
                let loopback = try await LoopbackRedirect.start()
                redirect = loopback
                let request = LampstandConnectRequest(base: baseURL, device: Host.current().localizedName ?? "Mac",
                                                      redirectURI: loopback.redirectURI)
                NSWorkspace.shared.open(request.url)
                let (url, reply) = try await loopback.callback()
                NSApp.activate(ignoringOtherApps: true)
                switch request.callback(url) {
                case .wrongState, .invalid:
                    reply("Not connected", "That answer wasn't for this attempt. Try connecting again from DeChaff.")
                    error = "Lampstand's answer wasn't for this attempt. Try connecting again."
                case .denied:
                    reply("Not connected", "You chose Cancel, so DeChaff isn't connected. You can close this tab.")
                    error = "Connecting was cancelled in Lampstand."
                case .code(let code):
                    do {
                        let connection = try await LampstandClient(base: baseURL, token: nil)
                            .connect(code: code, request: request)
                        LampstandAccount.saveToken(connection.token)
                        savedName = connection.name
                        isConnected = true
                        reply("DeChaff is connected", "Connected as \(connection.name). You can close this tab and go back to DeChaff.")
                        await check()
                    } catch {
                        reply("Not connected", error.localizedDescription)
                        throw error
                    }
                }
            } catch is CancellationError {
            } catch let e as URLError where e.code == .timedOut {
                error = "Connecting took too long. Try again."
            } catch {
                self.error = error.localizedDescription
            }
            redirect?.stop()
        }
    }

    func cancelConnecting() {
        connectTask?.cancel()
        connectTask = nil
        isConnecting = false
    }

    /// Asks Lampstand who we are; forgets the key if it's been disconnected.
    func check() async {
        guard let client else { return }
        do {
            let me = try await client.me()
            savedName = me.name
            canAddSermons = me.can.sermons
        } catch let e as LampstandError where e.needsReconnect {
            forget(because: e.localizedDescription)
        } catch {
            // Offline or Lampstand is down: keep the key and try again later.
        }
    }

    func disconnect() {
        LampstandAccount.deleteToken()
        isConnected = false
        savedName = ""
        canAddSermons = true
    }

    /// Lampstand said the key no longer works.
    func forget(because reason: String) {
        disconnect()
        error = reason
    }
}

/// Sending one finished episode to Lampstand: check what Lampstand already has for that
/// Sunday, let the user adjust, then upload.
@MainActor
final class LampstandPublisher: ObservableObject {
    enum Phase: Equatable { case idle, checking, ready, uploading, done }

    @Published var phase: Phase = .idle
    @Published var error: String?

    // What's sent — editable on screen
    @Published var title = ""
    @Published var passage = ""
    @Published var series = ""
    @Published var preacher = ""
    @Published var youtube = ""
    @Published var summary = ""
    @Published var publishNow = true { didSet { publishChosen = true } }
    private var publishChosen = false
    /// Set once the user edits the summary, so the website copy doesn't overwrite it.
    var summaryEdited = false

    // What Lampstand has
    @Published var sunday: LampstandSunday?
    @Published var allSeries: [LampstandSeries] = []
    @Published var choices: [LampstandSermon] = []
    @Published var chosenSermonID: String?

    @Published var progress: Double = 0
    @Published var result: LampstandSermon?
    @Published var created = false

    private var episode: ProcessedEpisode?
    private var words: [TranscriptWord] = []
    private var task: Task<Void, Never>?

    var seriesIsKnown: Bool {
        let s = series.trimmingCharacters(in: .whitespaces)
        return s.isEmpty || allSeries.isEmpty
            || allSeries.contains { $0.name.caseInsensitiveCompare(s) == .orderedSame }
    }

    var transcriptSentences: Int { episode?.transcriptSegments(words).count ?? 0 }

    /// Differences between what DeChaff will send and Lampstand's plan for that Sunday.
    var differences: [(field: String, theirs: String)] {
        guard let sunday else { return [] }
        var out: [(String, String)] = []
        func check(_ field: String, _ ours: String, _ theirs: String?) {
            guard let theirs, !theirs.isEmpty, !ours.isEmpty,
                  ours.caseInsensitiveCompare(theirs) != .orderedSame else { return }
            out.append((field, theirs))
        }
        check("Passage", passage, sunday.passage)
        check("Series", series, sunday.series)
        check("Preacher", preacher, sunday.preacher)
        if let t = sunday.title, !t.isEmpty, !title.localizedCaseInsensitiveContains(t) { out.append(("Title", t)) }
        return out
    }

    /// Fills the form from the episode just processed and checks it against Lampstand.
    func prepare(output: URL, words: [TranscriptWord], summary websiteCopy: String,
                 connection: LampstandConnection) {
        guard let episode = ProcessedEpisodeIndex.episode(at: output) else {
            error = "DeChaff has no record of how this episode was made. Process it again to send it to Lampstand."
            return
        }
        if self.episode?.outputPath != episode.outputPath || self.episode?.processedAt != episode.processedAt {
            reset()
            self.episode = episode
            let upload = LampstandUpload(episode: episode, words: nil, publish: true)
            title = upload.title ?? ""
            passage = upload.passage ?? ""
            series = upload.series ?? ""
            preacher = upload.preacher ?? ""
            youtube = upload.youtube ?? ""
        }
        self.words = words
        useDescription(websiteCopy)
        check(connection: connection)
    }

    /// Follows the description chosen on the finished screen, until the summary is edited here.
    func useDescription(_ text: String) {
        guard !summaryEdited, !text.isEmpty else { return }
        summary = EpisodeDescriptions.plainText(text)
    }

    func check(connection: LampstandConnection) {
        guard let client = connection.client, let episode else { return }
        task?.cancel()
        phase = .checking
        error = nil
        let date = LampstandUpload(episode: episode, words: nil, publish: true).preachedOn
        task = Task {
            do {
                async let s = client.sunday(date)
                async let list = client.series()
                let (sunday, all) = try await (s, list)
                self.sunday = sunday
                allSeries = all
                choices = sunday.sermons.count > 1 ? sunday.sermons : []
                // Updating a sermon: start from whether it's on the website now, since
                // sending publish false would take it off.
                if sunday.sermons.count == 1, let published = sunday.sermons[0].published, !publishChosen {
                    publishNow = published
                }
                // Lampstand's spelling of the series wins when it's the same name.
                if let match = all.first(where: { $0.name.caseInsensitiveCompare(series) == .orderedSame }) {
                    series = match.name
                }
                if result == nil { phase = .ready }
            } catch let e as LampstandError where e.needsReconnect {
                connection.forget(because: e.localizedDescription)
                phase = .idle
            } catch {
                self.error = error.localizedDescription
                phase = .ready
            }
        }
    }

    func send(connection: LampstandConnection) {
        guard let client = connection.client, let episode else { return }
        var upload = LampstandUpload(episode: episode, words: words.isEmpty ? nil : words, publish: publishNow)
        // A blank field is left out rather than sent empty: Lampstand clears a field sent
        // empty, which would wipe a video or detail someone added there.
        func value(_ s: String) -> String? {
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? nil : t
        }
        upload.title = value(title)
        upload.passage = value(passage)
        upload.series = value(series)
        upload.preacher = value(preacher)
        upload.youtube = value(youtube)
        let summary = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        upload.summary = summary.isEmpty ? nil : summary
        upload.sermonID = chosenSermonID

        task?.cancel()
        error = nil
        progress = 0
        phase = .uploading
        task = Task {
            do {
                let (sermon, created) = try await client.publish(upload) { p in
                    Task { @MainActor in self.progress = p }
                }
                result = sermon
                self.created = created
                phase = .done
            } catch let e as LampstandError {
                switch e {
                case .reconnect(let m):
                    connection.forget(because: m)
                    phase = .ready
                case .choose(let m, let sermons):
                    choices = sermons
                    error = m + " Choose which one to update."
                    phase = .ready
                default:
                    error = e.localizedDescription
                    phase = .ready
                }
            } catch {
                self.error = error.localizedDescription
                phase = .ready
            }
        }
    }

    func cancel() {
        task?.cancel()
        phase = result == nil ? .ready : .done
    }

    func sendAgain() {
        result = nil
        phase = .ready
    }

    private func reset() {
        task?.cancel()
        phase = .idle; error = nil; sunday = nil; choices = []; chosenSermonID = nil
        result = nil; progress = 0; summary = ""; summaryEdited = false; publishNow = true; publishChosen = false
    }
}

/// What Lampstand's plan says about the Sunday on the Info step, so the title, reading,
/// preacher and series can come from Lampstand before the episode is made.
@MainActor
final class LampstandInfoLookup: ObservableObject {
    @Published private(set) var sunday: LampstandSunday?
    @Published private(set) var allSeries: [LampstandSeries] = []
    @Published private(set) var isLoading = false
    @Published private(set) var error: String?
    private var loadedDate: String?
    private var task: Task<Void, Never>?

    /// Loads `date` (yyyy-MM-dd) unless it's already loaded; `fill` gets the result once.
    func load(date: String, connection: LampstandConnection, fill: @escaping (LampstandSunday) -> Void) {
        guard let client = connection.client, date != loadedDate else { return }
        loadedDate = date
        task?.cancel()
        isLoading = true
        error = nil
        task = Task {
            defer { isLoading = false }
            do {
                async let s = client.sunday(date)
                async let list = allSeries.isEmpty ? client.series() : allSeries
                let (sunday, all) = try await (s, list)
                guard !Task.isCancelled else { return }
                self.sunday = sunday
                allSeries = all
                fill(sunday)
            } catch let e as LampstandError where e.needsReconnect {
                connection.forget(because: e.localizedDescription)
                loadedDate = nil
            } catch {
                guard !Task.isCancelled else { return }
                self.error = error.localizedDescription
                loadedDate = nil
            }
        }
    }

    func reload(date: String, connection: LampstandConnection, fill: @escaping (LampstandSunday) -> Void) {
        loadedDate = nil
        load(date: date, connection: connection, fill: fill)
    }
}
