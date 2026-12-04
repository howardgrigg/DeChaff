import SwiftUI
import AppKit
import DeChaffCore

/// The finished screen's Episode Description: Claude's options as cards to choose from,
/// the chosen one editable, and copy buttons for the description or the Squarespace block.
struct DescriptionSection: View {
    @ObservedObject var model: ProcessingModel
    @State private var copied: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            if let error = model.aiAssistantError {
                Text(error).font(.subheadline).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            } else if model.descriptions.isEmpty {
                Text(model.isAIAssistantLoading ? "Claude is reading the transcript and writing \(model.descriptionCount) options…"
                     : model.transcriptText.isEmpty ? "Waiting for the transcript…"
                     : "Choose Write Descriptions to have Claude suggest some.")
                    .font(.subheadline).foregroundStyle(.secondary)
            } else {
                Text("Choose one. You can edit it; it's used for Lampstand and the Squarespace copy.")
                    .font(.caption).foregroundStyle(.secondary)
                ForEach(model.descriptions.indices, id: \.self) { i in option(i) }
                HStack(spacing: 8) {
                    Button { copy(model.episodeDescription, as: "description") } label: {
                        Label(copied == "description" ? "Copied" : "Copy Description",
                              systemImage: copied == "description" ? "checkmark" : "doc.on.doc")
                    }
                    Button { copy(squarespace, as: "squarespace") } label: {
                        Label(copied == "squarespace" ? "Copied" : "Copy for Squarespace",
                              systemImage: copied == "squarespace" ? "checkmark" : "chevron.left.forwardslash.chevron.right")
                    }
                    .help("Post title, episode title, subtitle, the HTML summary and duration, ready to paste into Squarespace")
                }
                .buttonStyle(.bordered).controlSize(.small)
            }
        }
    }

    private var header: some View {
        HStack {
            Text("Episode Description").font(.headline)
            Spacer()
            if model.isAIAssistantLoading {
                ProgressView().controlSize(.small)
                Text("Writing…").font(.caption).foregroundStyle(.secondary)
            } else {
                Button { model.startAIAssistant() } label: {
                    Label(model.descriptions.isEmpty ? "Write Descriptions" : "New Options", systemImage: "sparkles")
                }
                .buttonStyle(.bordered).controlSize(.small)
                .disabled(model.transcriptText.isEmpty)
                .help("Ask Claude for fresh options from the transcript")
            }
        }
    }

    private func option(_ i: Int) -> some View {
        let chosen = i == model.chosenDescription
        let text = model.descriptions[i]
        let words = text.split(whereSeparator: \.isWhitespace).count
        return HStack(alignment: .top, spacing: 10) {
            Image(systemName: chosen ? "largecircle.fill.circle" : "circle")
                .foregroundStyle(chosen ? Color.accentColor : .secondary)
                .font(.body).padding(.top, chosen ? 6 : 1)
            VStack(alignment: .leading, spacing: 4) {
                if chosen {
                    TextEditor(text: Binding(get: { model.descriptions.indices.contains(i) ? model.descriptions[i] : "" },
                                             set: { if model.descriptions.indices.contains(i) { model.descriptions[i] = $0 } }))
                        .font(.subheadline)
                        .scrollContentBackground(.hidden)
                        .frame(minHeight: 64)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel("Chosen description")
                } else {
                    Text(text).font(.subheadline).foregroundStyle(.primary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text("\(words) words" + (words > 80 ? " — long for the website" : ""))
                    .font(.caption2).foregroundStyle(words > 80 ? Color.orange : .secondary)
            }
        }
        .padding(10)
        .background(chosen ? Color.accentColor.opacity(0.08) : Color(NSColor.controlBackgroundColor),
                    in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8)
            .strokeBorder(chosen ? Color.accentColor.opacity(0.5) : Color.secondary.opacity(0.15)))
        .contentShape(Rectangle())
        .onTapGesture { if !chosen { model.chosenDescription = i } }
        .accessibilityElement(children: chosen ? .contain : .combine)
        .accessibilityAddTraits(chosen ? .isSelected : .isButton)
        .accessibilityHint(chosen ? "" : "Use this description")
    }

    private var squarespace: String {
        let duration = model.outputDurationSeconds > 0 ? model.outputDurationSeconds : model.keptDurationSeconds
        return EpisodeDescriptions.squarespaceBlock(tags: model.tags, description: model.episodeDescription,
                                                    durationSeconds: duration)
    }

    private func copy(_ text: String, as kind: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copied = kind
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { if copied == kind { copied = nil } }
    }
}
