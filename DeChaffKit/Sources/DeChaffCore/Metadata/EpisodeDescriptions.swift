import Foundation

/// Episode descriptions written by Claude from the transcript. The church's prompt
/// (Settings → AI Assistant) sets the tone and content; DeChaff asks for the options as
/// JSON so they can be offered as choices, and builds the Squarespace block itself.
public enum EpisodeDescriptions {
    /// The church's prompt with the episode's details filled in.
    public static func fill(_ template: String, tags: SermonTags, durationSeconds: Double) -> String {
        let date = DateFormatter()
        date.dateFormat = "dd/MM/yyyy"
        return template
            .replacingOccurrences(of: "{title}", with: tags.title)
            .replacingOccurrences(of: "{preacher}", with: tags.preacher)
            .replacingOccurrences(of: "{series}", with: tags.series)
            .replacingOccurrences(of: "{reading}", with: tags.reading)
            .replacingOccurrences(of: "{date}", with: date.string(from: tags.date))
            .replacingOccurrences(of: "{year}", with: tags.year)
            .replacingOccurrences(of: "{duration}", with: duration(durationSeconds))
    }

    /// The system prompt: the church's guidance for what to write, and DeChaff's own
    /// output format, which wins over any format the guidance describes.
    public static func systemPrompt(guidance: String, count: Int) -> String {
        """
        You write short descriptions of a church's sermon episodes, for its website and podcast. \
        The user's message is the transcript of the Bible reading and sermon.

        The church's guidance for the descriptions:
        <guidance>
        \(guidance)
        </guidance>

        Follow the guidance for tone, length, content and theology. Ignore any output format, \
        template, HTML, labels ("Post Title:", "Summary:", "Alternative 2:") or field list it \
        describes: DeChaff lays those out itself.

        Write \(count) different description option\(count == 1 ? "" : "s"), best first. Each is one \
        paragraph of plain text: no HTML, Markdown, headings, labels, quotation marks around it, or \
        line breaks. Unless the guidance says otherwise, keep each to about 40–60 words (never over 80), \
        and make the first sentence stand on its own: search results and share cards show only the \
        first 155 characters or so.

        Reply with only this JSON and nothing else:
        {"descriptions": ["first option", "second option"]}
        """
    }

    /// The descriptions in Claude's reply. Copes with JSON in a code fence, and with
    /// replies in the old Squarespace layout (the description `<p>` plus "Alternative N:").
    public static func parse(_ reply: String) -> [String] {
        if let open = reply.firstIndex(of: "{"), let close = reply.lastIndex(of: "}"), open < close,
           let data = String(reply[open...close]).data(using: .utf8),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let list = object["descriptions"] as? [String] {
            let clean = list.map(plainText).filter { !$0.isEmpty }
            if !clean.isEmpty { return clean }
        }
        var found: [String] = []
        let lines = reply.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
        // Old layout: the last long <p> in the Summary block is the best description.
        let labels = ["Preacher:", "Date:", "Series:", "Reading:"]
        if let best = lines.last(where: { line in
            guard line.hasPrefix("<p>") else { return false }
            let text = plainText(line)
            return text.count > 60 && !labels.contains { text.hasPrefix($0) }
        }) {
            found.append(plainText(best))
        }
        for line in lines {
            if let r = line.range(of: #"^Alternative\s*\d+\s*:\s*"#, options: .regularExpression) {
                let text = plainText(String(line[r.upperBound...]))
                if !text.isEmpty { found.append(text) }
            }
        }
        if !found.isEmpty { return found }
        let whole = plainText(reply)
        return whole.isEmpty ? [] : [whole]
    }

    /// Tags, Markdown emphasis and stray whitespace removed; entities decoded.
    public static func plainText(_ text: String) -> String {
        var s = text.replacingOccurrences(of: #"<[^>]+>"#, with: " ", options: .regularExpression)
        for (entity, char) in [("&amp;", "&"), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"),
                               ("&rsquo;", "’"), ("&lsquo;", "‘"), ("&mdash;", "—"), ("&ndash;", "–"), ("&nbsp;", " ")] {
            s = s.replacingOccurrences(of: entity, with: char)
        }
        s = s.replacingOccurrences(of: #"(\*\*|__|\*|`)"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        return s.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"“”")))
    }

    /// The block pasted into Squarespace's podcast fields, as the AI Assistant used to write it.
    public static func squarespaceBlock(tags: SermonTags, description: String, durationSeconds: Double) -> String {
        let date = DateFormatter()
        date.dateFormat = "dd/MM/yyyy"
        func esc(_ s: String) -> String {
            s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;")
        }
        let joined = [tags.title, tags.reading].filter { !$0.isEmpty }.joined(separator: ", ")
        var lines = [
            "Post Title: \(joined)",
            "Episode Title: \(joined)" + (tags.preacher.isEmpty ? "" : " | \(tags.preacher)"),
            "Subtitle: \(tags.series)",
            "Summary:",
        ]
        if !tags.title.isEmpty { lines.append("<h2>\(esc(tags.title))</h2>") }
        for (label, value) in [("Preacher", tags.preacher), ("Date", date.string(from: tags.date)),
                               ("Series", tags.series), ("Reading", tags.reading)] where !value.isEmpty {
            lines.append("<p>\(label): \(esc(value))</p>")
        }
        if !description.isEmpty { lines.append("<p>\(esc(description))</p>") }
        lines.append("Episode Duration: \(duration(durationSeconds))")
        return lines.joined(separator: "\n")
    }

    static func duration(_ seconds: Double) -> String {
        let t = Int(seconds.rounded())
        let h = t / 3600, m = (t % 3600) / 60, s = t % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }
}
