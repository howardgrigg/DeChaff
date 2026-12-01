import SwiftUI
import DeChaffCore

/// The Social Clips section of the finished screen: choose clips with Claude, review
/// them, then render them into the template.
struct SocialClipsSection: View {
    @ObservedObject var clips: SocialClipsModel
    @ObservedObject var model: ProcessingModel
    @State private var showLog = false
    @State private var previewing: UUID?
    @State private var picker: PickerTarget?

    /// What the clip picker sheet is for: a new clip, or changing one in the list.
    enum PickerTarget: Identifiable {
        case new
        case edit(SocialClip)
        var id: String {
            switch self {
            case .new: return "new"
            case .edit(let clip): return clip.id.uuidString
            }
        }
        var clip: SocialClip? { if case .edit(let c) = self { return c } else { return nil } }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            switch clips.phase {
            case .idle:      intro
            case .choosing:  choosing
            case .review:    review
            case .rendering: rendering
            case .done:      done
            }
            if let error = clips.error {
                Text(error).font(.subheadline).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onChange(of: model.inputURL) { url in clips.recordingChanged(to: url) }
        .sheet(item: $picker) { target in
            ClipPickerSheet(clips: clips, model: model, editing: target.clip)
        }
    }

    private func openPicker(_ target: PickerTarget) {
        stopPreview()
        if clips.prepare(from: model) { picker = target }
    }

    // MARK: Header

    private var header: some View {
        HStack {
            Text("Social Clips").font(.headline)
            Spacer()
            if clips.phase == .review || clips.phase == .done {
                Button { stopPreview(); clips.chooseClips(from: model) } label: {
                    Label("Choose Again", systemImage: "arrow.clockwise")
                }
                .buttonStyle(.bordered).controlSize(.small)
                .help("Ask Claude for a fresh set of clips — clips you added yourself are kept")
            }
        }
    }

    // MARK: Phases

    private var intro: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Claude picks \(clips.clipCount) short moments from the sermon, or choose your own from the transcript. Check them over, then DeChaff makes each one a portrait video with subtitles in your template.")
                .font(.subheadline).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if ClipTemplate.installed.frameImage == nil {
                Label("No template yet — clips will be plain. Add your frame, outro and font in Settings → Social Clips.",
                      systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange)
            }
            HStack {
                Button { clips.chooseClips(from: model) } label: {
                    Label("Choose Clips", systemImage: "sparkles")
                }
                .buttonStyle(.borderedProminent)
                .disabled(model.trimWords.isEmpty || model.isTrimTranscribing)
                Button { openPicker(.new) } label: {
                    Label("Add Your Own…", systemImage: "text.badge.plus")
                }
                .buttonStyle(.bordered)
                .disabled(model.trimWords.isEmpty || model.isTrimTranscribing)
                .help("Pick a passage from the transcript")
                if model.isTrimTranscribing {
                    Text("Waiting for the transcript…").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private var choosing: some View {
        HStack(spacing: 10) {
            ProgressView().controlSize(.small)
            Text("Claude is reading the sermon and choosing clips…")
                .font(.subheadline).foregroundStyle(.secondary)
            Spacer()
            Button("Cancel") { clips.cancelChoosing() }.controlSize(.small)
        }
    }

    private var review: some View {
        VStack(alignment: .leading, spacing: 10) {
            videoStatus
            VStack(spacing: 0) {
                ForEach(Array(clips.clips.enumerated()), id: \.element.id) { index, clip in
                    if index > 0 { Divider().padding(.leading, 44) }
                    ClipRow(clip: clips.binding(for: clip), included: clips.isIncluded(clip),
                            moods: clips.moods, isCustom: clips.customIDs.contains(clip.id),
                            isPreviewing: previewing == clip.id && model.playback.isPlaying,
                            onPreview: { togglePreview(clip) },
                            onEdit: { openPicker(.edit(clip)) },
                            onRemove: { stopPreview(); clips.removeClip(clip.id) })
                }
            }
            .background(Color(NSColor.controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
            HStack {
                let n = clips.includedClips.count
                Button { stopPreview(); clips.render(from: model) } label: {
                    Label("Make \(n) Clip\(n == 1 ? "" : "s")", systemImage: "film.stack")
                }
                .buttonStyle(.borderedProminent)
                .disabled(n == 0)
                Button { openPicker(.new) } label: { Label("Add Clip…", systemImage: "plus") }
                    .buttonStyle(.bordered)
                    .help("Pick another passage from the transcript")
                Text(totalLength).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var rendering: some View {
        VStack(alignment: .leading, spacing: 8) {
            let total = clips.includedClips.count
            if clips.videoURL == nil {
                videoStatus
            } else {
                Text("Making clip \(min(clips.renderingIndex + 1, total)) of \(total)…")
                    .font(.subheadline)
            }
            HStack {
                ProgressView(value: clips.renderProgress).progressViewStyle(.linear)
                Button("Cancel") { clips.cancelRendering() }.controlSize(.small)
            }
            logDisclosure
        }
    }

    private var done: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                Text("Made \(clips.madeFiles.count) clip\(clips.madeFiles.count == 1 ? "" : "s")")
                    .font(.subheadline)
                if let folder = clips.outputFolder {
                    Text("in “\(folder.lastPathComponent)”").font(.subheadline).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                }
            }
            HStack {
                Button { clips.revealOutput() } label: { Label("Reveal in Finder", systemImage: "folder") }
                    .buttonStyle(.borderedProminent)
                Button("Edit and Remake") { clips.phase = .review }
                    .buttonStyle(.bordered)
            }
            logDisclosure
        }
    }

    // MARK: Pieces

    @ViewBuilder private var videoStatus: some View {
        if let p = clips.videoDownloadProgress {
            HStack(spacing: 8) {
                Image(systemName: "arrow.down.circle").foregroundStyle(.secondary)
                Text("Downloading the service video").font(.caption).foregroundStyle(.secondary)
                ProgressView(value: p).progressViewStyle(.linear).frame(width: 140)
                Text("\(Int(p * 100))%").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
        } else if let error = clips.videoError {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                Text(error).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Choose Video…") { clips.chooseVideoFile() }.controlSize(.small)
            }
        } else if clips.videoURL == nil {
            HStack(spacing: 8) {
                ProgressView().controlSize(.mini)
                Text("Finding the service video…").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var logDisclosure: some View {
        VStack(alignment: .leading, spacing: 4) {
            if !clips.logs.isEmpty {
                Button { withMotion { showLog.toggle() } } label: {
                    HStack(spacing: 4) {
                        Image(systemName: showLog ? "chevron.down" : "chevron.right").font(.caption2)
                        Text("Show details").font(.caption)
                    }
                    .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                if showLog {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 3) {
                            ForEach(Array(clips.logs.enumerated()), id: \.offset) { _, line in
                                Text(line).font(.system(.caption2, design: .monospaced))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                        .padding(10)
                    }
                    .frame(maxHeight: 100)
                    .background(Color(NSColor.textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                }
            }
        }
    }

    private var totalLength: String {
        let seconds = clips.includedClips.reduce(0) { $0 + $1.duration }
        return "\(formatPlaybackTime(seconds)) in total"
    }

    // MARK: Preview

    private func togglePreview(_ clip: SocialClip) {
        if previewing == clip.id && model.playback.isPlaying {
            stopPreview()
            return
        }
        previewing = clip.id
        model.playback.skipRanges = []
        model.playback.stopAt = clip.end
        model.playback.playFrom(clip.start, url: model.inputURL)
    }

    private func stopPreview() {
        if previewing != nil { model.playback.pause() }
        previewing = nil
    }
}

// MARK: - A clip in the list

private struct ClipRow: View {
    @Binding var clip: SocialClip
    @Binding var included: Bool
    let moods: [ClipMood]
    let isCustom: Bool
    let isPreviewing: Bool
    let onPreview: () -> Void
    let onEdit: () -> Void
    let onRemove: () -> Void
    @State private var expanded = false

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Toggle("Include “\(clip.theme)”", isOn: $included)
                .toggleStyle(.checkbox).labelsHidden()
                .padding(.top, 3)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    if isCustom {
                        Image(systemName: "person.fill").font(.caption2).foregroundStyle(.secondary)
                            .help("A clip you chose")
                            .accessibilityLabel("Your clip")
                    }
                    TextField("Theme", text: $clip.theme)
                        .textFieldStyle(.plain).font(.subheadline.weight(.medium))
                        .accessibilityLabel("Clip theme")
                    Spacer(minLength: 8)
                    Text(formatPlaybackTime(clip.start)).font(.caption.monospacedDigit()).foregroundStyle(.tertiary)
                    Text(String(format: "%.0fs", clip.duration))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(clip.duration > 60 || clip.duration < 10 ? Color.orange : .secondary)
                        .help(clip.duration > 60 || clip.duration < 10 ? "Social clips work best at 15–60 seconds" : "")
                    MoodMenu(mood: $clip.mood, moods: moods)
                    Button(action: onPreview) {
                        Image(systemName: isPreviewing ? "stop.fill" : "play.fill")
                    }
                    .buttonStyle(.borderless)
                    .help(isPreviewing ? "Stop" : "Listen to this clip")
                    .accessibilityLabel(isPreviewing ? "Stop preview" : "Play clip")
                    Menu {
                        Button("Change Start and End…", action: onEdit)
                        Divider()
                        Button("Remove Clip", role: .destructive, action: onRemove)
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .accessibilityLabel("More actions for this clip")
                }
                Text(clip.text)
                    .font(.caption).foregroundStyle(.secondary)
                    .lineLimit(expanded ? nil : 2)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .onTapGesture { expanded.toggle() }
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .opacity(included ? 1 : 0.55)
        .contextMenu {
            Button("Change Start and End…", action: onEdit)
            Button("Remove Clip", role: .destructive, action: onRemove)
        }
    }
}

/// Picks a clip's colours, showing each mood as a swatch.
struct MoodMenu: View {
    @Binding var mood: String
    let moods: [ClipMood]

    var body: some View {
        Menu {
            ForEach(moods) { m in
                Button {
                    mood = m.name
                } label: {
                    Label { Text(m.name.capitalized) } icon: { Image(nsImage: MoodSwatch.image(m)) }
                }
            }
        } label: {
            Image(nsImage: MoodSwatch.image(ClipMood.named(mood, in: moods)))
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .help("Colours: \(mood.capitalized)")
        .accessibilityLabel("Colours, \(mood)")
    }
}

/// A small "Aa" chip in a mood's caption colours.
enum MoodSwatch {
    private static var cache: [String: NSImage] = [:]

    static func image(_ mood: ClipMood) -> NSImage {
        if let cached = cache[mood.name] { return cached }
        let size = NSSize(width: 30, height: 18)
        let image = NSImage(size: size, flipped: false) { rect in
            NSColor(cgColor: mood.backgroundColor)?.setFill()
            NSBezierPath(roundedRect: rect, xRadius: 4, yRadius: 4).fill()
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 11, weight: .heavy),
                .foregroundColor: NSColor(cgColor: mood.textColor) ?? .white,
            ]
            let text = NSAttributedString(string: "Aa", attributes: attrs)
            let t = text.size()
            text.draw(at: NSPoint(x: (rect.width - t.width) / 2, y: (rect.height - t.height) / 2))
            return true
        }
        cache[mood.name] = image
        return image
    }
}
