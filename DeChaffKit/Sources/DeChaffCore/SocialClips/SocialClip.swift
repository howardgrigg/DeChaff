import Foundation

// MARK: - Clip

/// One short portrait video cut from the sermon. Times are source seconds (S), the same
/// timeline as the transcript, so the clip lines up with both the audio and the video
/// downloaded from the same YouTube upload.
public struct SocialClip: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    /// A few words saying what the clip is about; also used in the file name.
    public var theme: String
    /// Name of a `ClipMood`.
    public var mood: String
    /// Transcript word indexes of the first and last word spoken in the clip.
    public var firstWord: Int
    public var lastWord: Int
    /// Cut points, refined into the silence around the first and last words.
    public var start: Double
    public var end: Double
    /// What's said, for review before rendering.
    public var text: String

    public init(id: UUID = UUID(), theme: String, mood: String, firstWord: Int, lastWord: Int,
                start: Double, end: Double, text: String) {
        self.id = id
        self.theme = theme
        self.mood = mood
        self.firstWord = firstWord
        self.lastWord = lastWord
        self.start = start
        self.end = end
        self.text = text
    }

    public var duration: Double { max(0, end - start) }

    /// Builds a clip spanning `words[first...last]`, with cuts refined into silence
    /// when the audio is available (otherwise a small fixed margin either side).
    public static func make(theme: String, mood: String, firstWord: Int, lastWord: Int,
                            words: [TranscriptWord], audioURL: URL?) -> SocialClip? {
        guard words.indices.contains(firstWord), words.indices.contains(lastWord), firstWord <= lastWord else {
            return nil
        }
        var start = max(0, words[firstWord].startTime - 0.15)
        var end = words[lastWord].endTime + 0.3
        if let audioURL {
            let refiner = CutPointRefiner()
            if let r = try? refiner.refine(edge: .start, wordIndex: firstWord, words: words, audioURL: audioURL) {
                start = r.time
            }
            if let r = try? refiner.refine(edge: .end, wordIndex: lastWord, words: words, audioURL: audioURL) {
                // The refiner leaves a long tail for an episode's last "Amen"; a clip wants it short.
                end = min(r.time, words[lastWord].endTime + 0.5)
            }
        }
        let text = words[firstWord...lastWord].map(\.text).joined(separator: " ")
        return SocialClip(theme: theme, mood: mood, firstWord: firstWord, lastWord: lastWord,
                          start: start, end: max(end, start + 0.5), text: text)
    }

    /// "03 Grace eliminates pride" — numbered so the files sort in sermon order.
    public func fileName(number: Int) -> String {
        let cleaned = theme
            .components(separatedBy: CharacterSet(charactersIn: "/\\:*?\"<>|\n\r\t"))
            .joined(separator: " ")
            .split(separator: " ").joined(separator: " ")
        let stem = cleaned.isEmpty ? "Clip" : String(cleaned.prefix(60))
        return String(format: "%02d %@.mp4", number, stem)
    }
}

// MARK: - Sentences

/// A sentence of the transcript (or a run of words between long pauses), the unit the
/// clip picker works in, so clips always start and end on whole sentences.
public struct TranscriptSentence: Sendable, Equatable {
    public let id: Int
    public let firstWord: Int
    public let lastWord: Int
    public let start: Double
    public let end: Double
    public let text: String
    /// Which kept span it's in; a clip can't cross a section the user cut out.
    public let span: Int
}

public enum TranscriptSentences {
    /// Splits the words inside `spans` into sentences: at sentence-ending punctuation,
    /// pauses over 1.2 s and the edges of cut sections, and never longer than 45 words.
    public static func split(_ words: [TranscriptWord], spans: [KeptSpan]) -> [TranscriptSentence] {
        var sentences: [TranscriptSentence] = []
        var current: [Int] = []
        var currentSpan = -1

        func flush() {
            guard let first = current.first, let last = current.last else { return }
            sentences.append(TranscriptSentence(
                id: sentences.count + 1, firstWord: first, lastWord: last,
                start: words[first].startTime, end: words[last].endTime,
                text: current.map { words[$0].text }.joined(separator: " "), span: currentSpan))
            current = []
        }

        for (i, word) in words.enumerated() {
            guard let span = spans.firstIndex(where: { word.startTime >= $0.start && word.endTime <= $0.end + 0.25 }) else {
                flush()
                continue
            }
            if span != currentSpan { flush(); currentSpan = span }
            if let prev = current.last, word.startTime - words[prev].endTime > 1.2 { flush() }
            current.append(i)
            if endsSentence(word.text) || current.count >= 45 { flush() }
        }
        flush()
        return sentences
    }

    static func endsSentence(_ text: String) -> Bool {
        guard let last = text.trimmingCharacters(in: CharacterSet(charactersIn: "\"'”’)")).last else { return false }
        return ".?!".contains(last)
    }
}

// MARK: - Captions

/// A subtitle shown during part of a clip. Times are seconds from the clip's start.
public struct CaptionPhrase: Equatable, Sendable {
    public var text: String
    public var start: Double
    public var end: Double
}

public enum CaptionBuilder {
    /// Groups a clip's words into short subtitles, as SermonForge did: a few words at a
    /// time, broken at sentence ends, commas and pauses. A clause too long for one subtitle
    /// (more than `maxWords`, or more than `fits` allows on screen) is split into evenly
    /// sized pieces, so no subtitle is left holding a single stray word. Each subtitle stays
    /// up until the next begins, unless there's a real pause, so they don't flicker.
    public static func phrases(words: ArraySlice<TranscriptWord>, clipStart: Double, clipEnd: Double,
                               maxWords: Int = 8, fits: (String) -> Bool) -> [CaptionPhrase] {
        // 1. Clauses: break after sentence ends, after commas once there are a few words,
        //    and at pauses.
        var clauses: [[TranscriptWord]] = []
        var current: [TranscriptWord] = []
        func flush() { if !current.isEmpty { clauses.append(current); current = [] } }
        for word in words {
            let text = word.text.trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty else { continue }
            if let prev = current.last, word.startTime - prev.endTime > 0.6 { flush() }
            current.append(word)
            let last = text.last.map(String.init) ?? ""
            if ".?!".contains(last) { flush() }
            else if ",;:".contains(last) && current.count >= 3 { flush() }
        }
        flush()

        // 2. Split long clauses into the fewest even pieces that each fit.
        func text(_ ws: ArraySlice<TranscriptWord>) -> String { ws.map(\.text).joined(separator: " ") }
        var groups: [ArraySlice<TranscriptWord>] = []
        for clause in clauses {
            let n = clause.count
            var pieces = max(1, Int((Double(n) / Double(maxWords)).rounded(.up)))
            while pieces < n {
                let split = (0..<pieces).map { i in clause[(i * n / pieces)..<((i + 1) * n / pieces)] }
                if split.allSatisfy({ fits(text($0)) }) { break }
                pieces += 1
            }
            groups += (0..<pieces).map { i in clause[(i * n / pieces)..<((i + 1) * n / pieces)] }
                .filter { !$0.isEmpty }
        }

        let length = clipEnd - clipStart
        var phrases = groups.map { g in
            CaptionPhrase(text: text(g),
                          start: max(0, g.first!.startTime - clipStart),
                          end: min(length, g.last!.endTime - clipStart))
        }
        for i in phrases.indices {
            if i + 1 < phrases.count {
                let next = phrases[i + 1].start
                if next - phrases[i].end < 0.7 { phrases[i].end = next }
            } else {
                phrases[i].end = min(length, phrases[i].end + 0.4)
            }
        }
        return phrases.filter { $0.end > $0.start }
    }
}

// MARK: - Choosing clips

/// The prompt that asks Claude to choose clips, and the parser for its answer. Shared by
/// the app (which calls the Claude API) and the MCP server (whose client is itself Claude).
public enum ClipSuggestions {
    public static func systemPrompt(count: Int, moods: [ClipMood] = ClipMood.defaults) -> String {
        """
        You choose short clips from a church sermon to share as portrait videos on social media \
        (Instagram Reels, TikTok, YouTube Shorts, Facebook).

        The transcript is given as numbered sentences, each with its start time and length. Choose \(count) clips. \
        Each clip is a run of consecutive sentences, given by its first and last sentence number.

        Guidelines:
        - Each clip must be one continuous passage — consecutive sentences only.
        - Aim for 15–40 seconds; never under 10 or over 60. Add up the sentence lengths to check.
        - Choose self-contained, inspiring or thought-provoking complete thoughts that make sense \
        to someone who hasn't heard the rest of the sermon. Avoid starting mid-argument ("And so…", \
        "That's why…") or ending before the point lands.
        - Prefer the sermon's strongest lines about God, Jesus and the gospel, spread across the sermon. \
        Clips must not overlap.
        - Skip announcements, Bible readings read aloud at length, and prayers.
        - Give each clip a theme: a short phrase of 3–6 words saying what it's about.
        - Give each clip the mood that best fits its content, from exactly these: \
        \(moods.map(\.name).joined(separator: ", ")).

        Reply with only JSON, no other text, in this shape:
        {"clips": [{"first_sentence": 12, "last_sentence": 15, "theme": "Grace eliminates pride", "mood": "reverent"}]}
        """
    }

    /// The transcript as the numbered sentences the prompt describes.
    public static func transcript(_ sentences: [TranscriptSentence]) -> String {
        sentences.map { s in
            let t = Int(s.start)
            return String(format: "[%d] (%d:%02d, %.0fs) %@", s.id, t / 60, t % 60, s.end - s.start, s.text)
        }.joined(separator: "\n")
    }

    public struct Choice: Decodable, Sendable {
        public var first_sentence: Int
        public var last_sentence: Int
        public var theme: String
        public var mood: String
    }

    /// Reads Claude's JSON reply (tolerating text or code fences around it).
    public static func parse(_ reply: String) throws -> [Choice] {
        guard let open = reply.firstIndex(of: "{"), let close = reply.lastIndex(of: "}"), open < close else {
            throw ClipError("Claude's reply didn't contain any clips.")
        }
        struct Reply: Decodable { var clips: [Choice] }
        do {
            return try JSONDecoder().decode(Reply.self, from: Data(reply[open...close].utf8)).clips
        } catch {
            throw ClipError("Couldn't read Claude's clip choices: \(error.localizedDescription)")
        }
    }

    /// Turns Claude's choices into clips, dropping any that cross a cut section, overlap an
    /// earlier choice or name sentences that don't exist. Returned in sermon order.
    public static func clips(from choices: [Choice], sentences: [TranscriptSentence],
                             words: [TranscriptWord], audioURL: URL?,
                             moods: [ClipMood] = ClipMood.defaults) -> [SocialClip] {
        let byID = Dictionary(uniqueKeysWithValues: sentences.map { ($0.id, $0) })
        var taken: [ClosedRange<Int>] = []
        var result: [SocialClip] = []
        for choice in choices {
            guard let first = byID[min(choice.first_sentence, choice.last_sentence)],
                  let last = byID[max(choice.first_sentence, choice.last_sentence)],
                  first.span == last.span else { continue }
            let range = first.firstWord...last.lastWord
            guard !taken.contains(where: { $0.overlaps(range) }) else { continue }
            let mood = ClipMood.named(choice.mood, in: moods).name
            guard let clip = SocialClip.make(theme: choice.theme, mood: mood, firstWord: first.firstWord,
                                             lastWord: last.lastWord, words: words, audioURL: audioURL) else { continue }
            taken.append(range)
            result.append(clip)
        }
        return result.sorted { $0.start < $1.start }
    }
}

public struct ClipError: LocalizedError, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}
