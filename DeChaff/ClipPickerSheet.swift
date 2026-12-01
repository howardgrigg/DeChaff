import SwiftUI
import DeChaffCore

/// Pick a passage from the sermon's transcript to make into a social clip — tap the
/// first word, then the last — or change the passage of a clip already in the list.
struct ClipPickerSheet: View {
    @ObservedObject var clips: SocialClipsModel
    @ObservedObject var model: ProcessingModel
    /// The clip being changed, or nil to add a new one.
    let editing: SocialClip?
    @Environment(\.dismiss) private var dismiss

    @State private var startIdx = -1
    @State private var endIdx = -1
    @State private var theme = ""
    @State private var mood = ClipMood.defaults[0].name
    @State private var takenIndices: Set<Int> = []
    @State private var isPreviewing = false

    private var words: [TranscriptWord] { clips.words }
    private var hasSelection: Bool { startIdx >= 0 && endIdx >= 0 }

    /// Roughly how long the clip will run, allowing for the cuts landing in the silence either side.
    private var duration: Double {
        guard hasSelection else { return 0 }
        return words[endIdx].endTime - words[startIdx].startTime + 0.45
    }

    private var problem: String? {
        hasSelection ? clips.problem(firstWord: startIdx, lastWord: endIdx) : nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(editing == nil ? "Add a Clip" : "Change Clip").font(.title3.weight(.semibold))
                Text("Tap the first word of the passage, then the last. Social clips work best at 15–60 seconds.")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            selectionBar
            transcript
            Divider()
            footer
        }
        .padding(20)
        .frame(width: 720, height: 640)
        .onAppear(perform: setUp)
        .onDisappear { if isPreviewing { model.playback.pause() } }
        .onChange(of: model.playback.isPlaying) { playing in if !playing { isPreviewing = false } }
    }

    // MARK: Pieces

    private var selectionBar: some View {
        HStack(spacing: 10) {
            if startIdx < 0 {
                Image(systemName: "hand.tap").foregroundStyle(.secondary)
                Text("Tap a word to start the clip.").foregroundStyle(.secondary)
            } else if endIdx < 0 {
                Image(systemName: "1.circle.fill").foregroundStyle(.orange)
                Text("Starts at \(formatPlaybackTime(words[startIdx].startTime))").fontWeight(.medium)
                Text("— now tap the last word.").foregroundStyle(.secondary)
            } else {
                Image(systemName: "text.insert").foregroundStyle(.orange)
                Text("\(formatPlaybackTime(words[startIdx].startTime)) → \(formatPlaybackTime(words[endIdx].endTime))")
                    .fontWeight(.medium)
                Text(String(format: "%.0f seconds", duration))
                    .foregroundStyle(duration < 10 || duration > 60 ? Color.orange : .secondary)
                if let problem {
                    Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                }
            }
            Spacer()
            if hasSelection {
                Button { togglePreview() } label: {
                    Label(isPreviewing ? "Stop" : "Listen", systemImage: isPreviewing ? "stop.fill" : "play.fill")
                }
                .controlSize(.small)
            }
            if startIdx >= 0 {
                Button("Clear") { stopPreview(); startIdx = -1; endIdx = -1 }.controlSize(.small)
            }
        }
        .font(.body)
        .padding(.vertical, 8).padding(.horizontal, 12)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
    }

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(clips.sentences, id: \.id) { sentence in
                        SentenceRow(words: words, indices: Array(sentence.firstWord...sentence.lastWord),
                                    startIdx: startIdx, endIdx: endIdx, cutIndices: [],
                                    takenIndices: takenIndices, onTap: handleTap)
                            .id(sentence.id)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(4)
            }
            .background(Color(NSColor.textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
            .onAppear {
                if let editing, let s = clips.sentences.first(where: { $0.lastWord >= editing.firstWord }) {
                    proxy.scrollTo(max(1, s.id - 2), anchor: .top)
                }
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 10) {
            TextField("Theme (optional — e.g. Grace eliminates pride)", text: $theme)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel("Clip theme")
            MoodMenu(mood: $mood, moods: clips.moods)
            if !takenIndices.isEmpty {
                HStack(spacing: 4) {
                    RoundedRectangle(cornerRadius: 3).fill(Color.accentColor.opacity(0.12)).frame(width: 14, height: 12)
                    Text("In another clip").font(.caption).foregroundStyle(.secondary)
                }
                .fixedSize()
            }
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            Button(editing == nil ? "Add Clip" : "Save") { save() }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(!hasSelection || problem != nil)
        }
    }

    // MARK: Actions

    private func setUp() {
        var taken = Set<Int>()
        for clip in clips.clips where clip.id != editing?.id {
            taken.formUnion(clip.firstWord...clip.lastWord)
        }
        takenIndices = taken
        if let editing {
            startIdx = editing.firstWord
            endIdx = editing.lastWord
            theme = editing.theme
            mood = editing.mood
        }
    }

    /// Same rhythm as the Trim step's transcript: first tap starts, second ends, a third starts over.
    private func handleTap(_ idx: Int) {
        stopPreview()
        if startIdx < 0 {
            startIdx = idx
        } else if endIdx < 0 {
            if idx == startIdx { startIdx = -1 }
            else if idx < startIdx { endIdx = startIdx; startIdx = idx }
            else { endIdx = idx }
        } else {
            startIdx = idx; endIdx = -1
        }
    }

    private func save() {
        guard hasSelection, problem == nil else { return }
        stopPreview()
        clips.saveClip(firstWord: startIdx, lastWord: endIdx, theme: theme, mood: mood, replacing: editing?.id)
        dismiss()
    }

    private func togglePreview() {
        if isPreviewing { stopPreview(); return }
        guard hasSelection else { return }
        model.playback.skipRanges = []
        model.playback.stopAt = words[endIdx].endTime + 0.3
        model.playback.playFrom(max(0, words[startIdx].startTime - 0.15), url: model.inputURL)
        isPreviewing = true
    }

    private func stopPreview() {
        if isPreviewing { model.playback.pause() }
        isPreviewing = false
    }
}
