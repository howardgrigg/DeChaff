import SwiftUI
import DeChaffCore

/// The Lampstand section of the finished screen: send the episode, its details, chapters
/// and transcript to Lampstand for the website and podcast.
struct LampstandSection: View {
    @ObservedObject var model: ProcessingModel
    @ObservedObject var publisher: LampstandPublisher
    @ObservedObject var connection = LampstandConnection.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if !connection.isConnected {
                connect
            } else if !connection.canAddSermons {
                Label("\(connection.name)'s Lampstand account can't add sermons.", systemImage: "lock")
                    .font(.subheadline).foregroundStyle(.orange)
            } else {
                switch publisher.phase {
                case .idle, .checking: checking
                case .ready:           form
                case .uploading:       uploading
                case .done:            done
                }
            }
            if let error = publisher.error ?? connection.error {
                Text(error).font(.subheadline).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        }
        .onAppear(perform: prepare)
        .onChange(of: connection.isConnected) { _ in prepare() }
        .onChange(of: model.outputURL) { _ in prepare() }
        .onChange(of: model.episodeDescription) { text in publisher.useDescription(text) }
    }

    private func prepare() {
        guard connection.isConnected, let output = model.outputURL, model.isDone else { return }
        publisher.prepare(output: output, words: model.trimWords, summary: model.episodeDescription,
                          connection: connection)
    }

    // MARK: Header

    private var header: some View {
        HStack {
            Text("Lampstand").font(.headline)
            Spacer()
            if connection.isConnected, !connection.name.isEmpty {
                Text("Connected as \(connection.name)").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    // MARK: Connecting

    private var connect: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Send this episode to Lampstand for the website and podcast, with its chapters and transcript. Connect this Mac once: you'll sign in to Lampstand in your browser.")
                .font(.subheadline).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                if connection.isConnecting {
                    ProgressView().controlSize(.small)
                    Text("Finish connecting in your browser…").font(.subheadline).foregroundStyle(.secondary)
                    Button("Cancel") { connection.cancelConnecting() }.controlSize(.small)
                } else {
                    Button { connection.connect() } label: {
                        Label("Connect to Lampstand", systemImage: "link")
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
        }
    }

    // MARK: Phases

    private var checking: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text("Checking what Lampstand has for this Sunday…").font(.subheadline).foregroundStyle(.secondary)
        }
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 12) {
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 8) {
                GridRow {
                    label("Sunday")
                    Text(sundayText).font(.subheadline)
                }
                field("Title", $publisher.title, theirs: "Title")
                field("Passage", $publisher.passage, theirs: "Passage")
                GridRow {
                    label("Series")
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            TextField("Series", text: $publisher.series).textFieldStyle(.roundedBorder)
                                .accessibilityLabel("Series")
                            if !publisher.allSeries.isEmpty {
                                Menu {
                                    ForEach(publisher.allSeries) { s in
                                        Button(s.name) { publisher.series = s.name }
                                    }
                                } label: { Image(systemName: "list.bullet") }
                                .menuStyle(.borderlessButton).fixedSize()
                                .help("Choose one of Lampstand's series")
                                .accessibilityLabel("Lampstand's series")
                            }
                        }
                        if !publisher.seriesIsKnown {
                            Label("Lampstand has no series called “\(publisher.series)”. Choose one of its series, or add it in Lampstand's Service planner first.",
                                  systemImage: "exclamationmark.triangle")
                                .font(.caption).foregroundStyle(.red)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        difference("Series")
                    }
                }
                field("Preacher", $publisher.preacher, theirs: "Preacher")
                GridRow {
                    label("YouTube")
                    VStack(alignment: .leading, spacing: 4) {
                        TextField("https://youtu.be/…", text: $publisher.youtube).textFieldStyle(.roundedBorder)
                            .accessibilityLabel("YouTube link")
                        Text(publisher.youtube.isEmpty
                             ? "No link: the website shows no video. Paste the service's YouTube link to embed it. Left blank, Lampstand keeps any video it already has."
                             : "Embedded on the sermon's web page, above the audio player.")
                            .font(.caption).foregroundStyle(publisher.youtube.isEmpty ? Color.orange : .secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                GridRow(alignment: .top) {
                    label("Summary")
                    VStack(alignment: .leading, spacing: 4) {
                        TextEditor(text: Binding(get: { publisher.summary },
                                                 set: { publisher.summary = $0; publisher.summaryEdited = true }))
                            .font(.subheadline)
                            .frame(minHeight: 70, maxHeight: 140)
                            .scrollContentBackground(.hidden)
                            .padding(4)
                            .background(Color(NSColor.textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.secondary.opacity(0.2)))
                            .accessibilityLabel("Summary")
                        Text(model.aiAssistantEnabled ? "The description chosen above. One plain paragraph; the first sentence shows in search results."
                                                      : "One plain paragraph about the sermon, about 40–60 words. The first sentence shows in search results.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }

            Text(includedText).font(.caption).foregroundStyle(.secondary)

            if !publisher.choices.isEmpty {
                Picker("Update which sermon?", selection: $publisher.chosenSermonID) {
                    Text("Choose…").tag(String?.none)
                    ForEach(publisher.choices) { s in
                        Text(s.title ?? "Untitled").tag(Optional(s.id))
                    }
                }
                .frame(maxWidth: 420)
            } else if let existing = publisher.sunday?.sermons.first {
                Label("Lampstand already has “\(existing.title ?? "a sermon")” for this Sunday. Sending updates it.",
                      systemImage: "arrow.triangle.2.circlepath")
                    .font(.caption).foregroundStyle(.secondary)
            }

            HStack(spacing: 12) {
                Picker("Publish", selection: $publisher.publishNow) {
                    Text("Publish on the website").tag(true)
                    Text("Save to finish in Lampstand").tag(false)
                }
                .pickerStyle(.radioGroup).labelsHidden()
                Spacer()
                Button { publisher.send(connection: connection) } label: {
                    Label("Send to Lampstand", systemImage: "paperplane")
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(!publisher.seriesIsKnown || (!publisher.choices.isEmpty && publisher.chosenSermonID == nil))
            }
        }
    }

    private var uploading: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(publisher.progress < 0.99 ? "Uploading the episode…" : "Lampstand is saving it…")
                    .font(.subheadline)
                Spacer()
                Text("\(Int(publisher.progress * 100))%").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                Button("Cancel") { publisher.cancel() }.controlSize(.small)
            }
            ProgressView(value: publisher.progress)
                .accessibilityLabel("Uploading to Lampstand")
        }
    }

    private var done: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(doneText, systemImage: "checkmark.circle.fill")
                .font(.subheadline).foregroundStyle(.green)
            if let result = publisher.result {
                Label(result.youtube == nil ? "No YouTube video on the page." : "The YouTube video is embedded on the page.",
                      systemImage: result.youtube == nil ? "video.slash" : "play.rectangle")
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack(spacing: 10) {
                if let link = publisher.result?.website_url, let url = URL(string: link) {
                    Link(destination: url) { Label("View on Website", systemImage: "globe") }
                        .buttonStyle(.borderedProminent)
                }
                if let link = publisher.result?.lampstand_url, let url = URL(string: link) {
                    Link(destination: url) { Label("Open in Lampstand", systemImage: "arrow.up.right.square") }
                        .buttonStyle(.bordered)
                }
                Spacer()
                Button("Change and Send Again") { publisher.sendAgain() }.controlSize(.small)
            }
        }
    }

    // MARK: Pieces

    private var doneText: String {
        let verb = publisher.created ? "Added to Lampstand" : "Updated in Lampstand"
        return publisher.result?.published == true ? "\(verb) and published on the website."
                                                   : "\(verb). It isn't on the website yet: finish it in Lampstand."
    }

    private var sundayText: String {
        model.tagDate.formatted(date: .complete, time: .omitted)
    }

    private var includedText: String {
        var parts = ["The MP3"]
        if model.outputDurationSeconds > 0 { parts[0] += " (\(formatPlaybackTime(model.outputDurationSeconds)))" }
        if !model.chapters.isEmpty { parts.append("\(model.chapters.count) chapter\(model.chapters.count == 1 ? "" : "s")") }
        let sentences = publisher.transcriptSentences
        parts.append(sentences > 0 ? "the transcript (\(sentences) sentences, staff only)" : "no transcript")
        return "Sends " + ListFormatter.localizedString(byJoining: parts) + "."
    }

    private func label(_ text: String) -> some View {
        Text(text).font(.subheadline).foregroundStyle(.secondary).gridColumnAlignment(.trailing)
    }

    @ViewBuilder
    private func field(_ title: String, _ text: Binding<String>, theirs: String?) -> some View {
        GridRow {
            label(title)
            VStack(alignment: .leading, spacing: 4) {
                TextField(title, text: text).textFieldStyle(.roundedBorder).accessibilityLabel(title)
                if let theirs { difference(theirs) }
            }
        }
    }

    /// "Lampstand's plan has “Romans 13:8-14”  [Use That]"
    @ViewBuilder
    private func difference(_ field: String) -> some View {
        if let d = publisher.differences.first(where: { $0.field == field }) {
            HStack(spacing: 6) {
                Label("Lampstand's plan has “\(d.theirs)”", systemImage: "exclamationmark.circle")
                    .font(.caption).foregroundStyle(.orange)
                Button("Use That") { use(d.theirs, for: field) }.controlSize(.mini)
            }
        }
    }

    private func use(_ value: String, for field: String) {
        switch field {
        case "Title":
            publisher.title = [value, publisher.passage].filter { !$0.isEmpty }.joined(separator: ", ")
        case "Passage":  publisher.passage = value
        case "Series":   publisher.series = value
        case "Preacher": publisher.preacher = value
        default: break
        }
    }
}

// MARK: - Settings

/// Settings → Lampstand: where Lampstand is, and connecting this Mac to it.
struct LampstandSettingsView: View {
    @ObservedObject var connection = LampstandConnection.shared
    @State private var addressDraft = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                settingsGroup("Lampstand") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Lampstand's address").font(.subheadline)
                        TextField("https://lampstand.example.org", text: $addressDraft)
                            .textFieldStyle(.roundedBorder)
                            .onSubmit(saveAddress)
                            .accessibilityLabel("Lampstand's address")
                        HStack {
                            Text("After an episode is processed, DeChaff can send it to Lampstand with its details, chapters and transcript, for the website and podcast.")
                                .font(.caption).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer()
                            if addressDraft != connection.urlText {
                                Button("Save", action: saveAddress).controlSize(.small)
                            }
                        }
                        if !addressDraft.isEmpty, LampstandAccount.normalisedURL(addressDraft) == nil {
                            Text("That isn't a web address.").font(.caption).foregroundStyle(.red)
                        }
                    }
                    .padding(.horizontal, 16).padding(.vertical, 10)
                }

                settingsGroup("This Mac") {
                    HStack(alignment: .center, spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            if connection.isConnected {
                                Text(connection.name.isEmpty ? "Connected" : "Connected as \(connection.name)")
                                    .font(.subheadline)
                                Text("Sermons are sent as this person. To stop, choose Disconnect here or under Settings › Security in Lampstand.")
                                    .font(.caption).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            } else if connection.isConnecting {
                                Text("Finish connecting in your browser…").font(.subheadline)
                            } else {
                                Text("Not connected").font(.subheadline)
                                Text("You'll sign in to Lampstand in your browser and choose Connect. Nothing to copy or paste.")
                                    .font(.caption).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        Spacer()
                        if connection.isConnected {
                            Button("Disconnect") { connection.disconnect() }
                        } else if connection.isConnecting {
                            Button("Cancel") { connection.cancelConnecting() }
                        } else {
                            Button("Connect to Lampstand") { saveAddress(); connection.connect() }
                                .buttonStyle(.borderedProminent)
                                .disabled(LampstandAccount.normalisedURL(addressDraft) == nil)
                        }
                    }
                    .padding(.horizontal, 16).padding(.vertical, 10)
                }
                if let error = connection.error {
                    Text(error).font(.caption).foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if connection.isConnected && !connection.canAddSermons {
                    Label("\(connection.name)'s Lampstand account can't add sermons.", systemImage: "lock")
                        .font(.caption).foregroundStyle(.orange)
                }
            }
            .padding(24)
        }
        .onAppear {
            addressDraft = connection.urlText
            Task { await connection.check() }
        }
    }

    private func saveAddress() {
        guard let url = LampstandAccount.normalisedURL(addressDraft) else { return }
        if url.absoluteString != connection.urlText, connection.isConnected {
            // A key belongs to one Lampstand.
            connection.disconnect()
        }
        connection.urlText = url.absoluteString
        addressDraft = url.absoluteString
    }
}

// MARK: - Info step

/// On the Info step: Lampstand's plan for the Sunday. Empty fields are filled from it;
/// where DeChaff has something different, each shows Lampstand's version to use instead.
struct LampstandInfoCard: View {
    @ObservedObject var model: ProcessingModel
    @ObservedObject var lookup: LampstandInfoLookup
    @ObservedObject var connection = LampstandConnection.shared
    /// Sets the episode artwork (JPEG), with undo.
    var setArtwork: (Data) -> Void
    /// The Lampstand picture last used, so it isn't offered again once it's in place.
    @AppStorage("dechaff.lampstand.artworkURL") private var usedArtworkURL = ""
    @State private var artworkBusy = false
    @State private var artworkError: String?

    private var date: String { model.tags.datePrefix }

    var body: some View {
        if connection.isConnected {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label("From Lampstand", systemImage: "building.columns").font(.subheadline.weight(.medium))
                    Spacer()
                    if lookup.isLoading {
                        ProgressView().controlSize(.small)
                    } else {
                        Button { lookup.reload(date: date, connection: connection, fill: fillEmpty) } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                        .buttonStyle(.borderless).help("Check Lampstand again")
                        .accessibilityLabel("Check Lampstand again")
                    }
                }
                content
            }
            .padding(12)
            .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
            .onAppear { lookup.load(date: date, connection: connection, fill: fillEmpty) }
            .onChange(of: date) { d in lookup.load(date: d, connection: connection, fill: fillEmpty) }
            .onChange(of: model.tagSeries) { _ in artworkError = nil; fillArtworkIfEmpty() }
        }
    }

    @ViewBuilder
    private var content: some View {
        if let error = lookup.error {
            Text(error).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
        } else if let sunday = lookup.sunday, sunday.date == date {
            let rows = differences(sunday)
            if [sunday.title, sunday.passage, sunday.series, sunday.preacher].allSatisfy({ ($0 ?? "").isEmpty }) {
                Text("Lampstand has nothing planned for \(model.tagDate.formatted(date: .abbreviated, time: .omitted)).")
                    .font(.caption).foregroundStyle(.secondary)
            } else if rows.isEmpty {
                Label("Matches Lampstand's plan for this Sunday.", systemImage: "checkmark.circle")
                    .font(.caption).foregroundStyle(.green)
            } else {
                ForEach(rows, id: \.field) { row in
                    HStack(spacing: 6) {
                        Text("\(row.field):").font(.caption).foregroundStyle(.secondary)
                        Text(row.value).font(.caption.weight(.medium)).lineLimit(1).truncationMode(.tail)
                        Spacer(minLength: 4)
                        Button("Use") { apply(row.field, row.value) }.controlSize(.mini)
                    }
                }
                if rows.count > 1 {
                    Button("Use All of Lampstand's Details") { rows.forEach { apply($0.field, $0.value) } }
                        .controlSize(.small)
                }
            }
            artworkRow
            if !model.tagSeries.isEmpty, !lookup.allSeries.isEmpty,
               !lookup.allSeries.contains(where: { $0.name.caseInsensitiveCompare(model.tagSeries) == .orderedSame }) {
                HStack(spacing: 6) {
                    Label("Lampstand has no series called “\(model.tagSeries)”.", systemImage: "exclamationmark.triangle")
                        .font(.caption).foregroundStyle(.orange)
                    Menu("Choose…") {
                        ForEach(lookup.allSeries) { s in Button(s.name) { model.tagSeries = s.name } }
                    }
                    .menuStyle(.borderlessButton).fixedSize().controlSize(.small)
                }
            }
        } else if !lookup.isLoading {
            Text("Checking Lampstand…").font(.caption).foregroundStyle(.secondary)
        }
    }

    private struct Row { var field: String; var value: String }

    // MARK: Artwork

    /// The picture of the series in the Series field, from Lampstand.
    private var seriesArtwork: LampstandArtwork? {
        if let match = lookup.allSeries.first(where: { $0.name.caseInsensitiveCompare(model.tagSeries) == .orderedSame }) {
            return match.artwork
        }
        if let s = lookup.sunday, let name = s.series, name.caseInsensitiveCompare(model.tagSeries) == .orderedSame {
            return s.series_artwork
        }
        return nil
    }

    @ViewBuilder
    private var artworkRow: some View {
        if let art = seriesArtwork, art.url != usedArtworkURL || model.tagArtwork == nil, let url = URL(string: art.url) {
            HStack(spacing: 8) {
                AsyncImage(url: url) { image in image.resizable().scaledToFill() } placeholder: { Color.secondary.opacity(0.1) }
                    .frame(width: 34, height: 34).clipShape(RoundedRectangle(cornerRadius: 4))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Artwork: this series' picture (\(art.sizeText))").font(.caption)
                    if !art.isPodcastSize {
                        Text("Smaller than podcasts want (at least 1400 px square).")
                            .font(.caption2).foregroundStyle(.orange)
                    }
                    if let artworkError {
                        Text(artworkError).font(.caption2).foregroundStyle(.red)
                    }
                }
                Spacer(minLength: 4)
                if artworkBusy {
                    ProgressView().controlSize(.small)
                } else {
                    Button(art.isPodcastSize ? "Use" : "Use Anyway") { useArtwork(art) }.controlSize(.mini)
                }
            }
        }
    }

    private func useArtwork(_ art: LampstandArtwork) {
        guard let url = URL(string: art.url) else { return }
        artworkBusy = true
        artworkError = nil
        Task {
            defer { artworkBusy = false }
            do {
                let (data, response) = try await URLSession.shared.data(from: url)
                guard (response as? HTTPURLResponse)?.statusCode ?? 200 < 400,
                      let image = NSImage(data: data), let tiff = image.tiffRepresentation,
                      let bitmap = NSBitmapImageRep(data: tiff),
                      let jpeg = bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.85]) else {
                    artworkError = "Couldn't load the picture from Lampstand."
                    return
                }
                setArtwork(jpeg)
                usedArtworkURL = art.url
            } catch {
                artworkError = "Couldn't load the picture from Lampstand: \(error.localizedDescription)"
            }
        }
    }

    /// With no artwork yet, a podcast-sized series picture goes straight in.
    private func fillArtworkIfEmpty() {
        guard model.tagArtwork == nil, let art = seriesArtwork, art.isPodcastSize else { return }
        useArtwork(art)
    }

    private func differences(_ s: LampstandSunday) -> [Row] {
        var rows: [Row] = []
        func check(_ field: String, _ theirs: String?, _ ours: String) {
            guard let theirs, !theirs.isEmpty, theirs.caseInsensitiveCompare(ours) != .orderedSame else { return }
            rows.append(Row(field: field, value: theirs))
        }
        check("Title", s.title, model.tagSermonTitle)
        check("Reading", s.passage, model.tagBibleReading)
        check("Preacher", s.preacher, model.tagPreacher)
        check("Series", s.series, model.tagSeries)
        return rows
    }

    private func apply(_ field: String, _ value: String) {
        switch field {
        case "Title":    model.tagSermonTitle = value
        case "Reading":  model.tagBibleReading = value
        case "Preacher": model.tagPreacher = value
        case "Series":   model.tagSeries = value
        default: break
        }
    }

    /// Fills only what's empty; anything already there is left for the user to choose.
    private func fillEmpty(_ s: LampstandSunday) {
        if model.tagSermonTitle.isEmpty, let v = s.title, !v.isEmpty { model.tagSermonTitle = v }
        if model.tagBibleReading.isEmpty, let v = s.passage, !v.isEmpty { model.tagBibleReading = v }
        if model.tagPreacher.isEmpty, let v = s.preacher, !v.isEmpty { model.tagPreacher = v }
        if model.tagSeries.isEmpty, let v = s.series, !v.isEmpty { model.tagSeries = v }
        fillArtworkIfEmpty()
    }
}
