import XCTest
@testable import DeChaffCore

final class SocialClipTests: XCTestCase {
    /// Words spoken back to back, 0.3 s each, with a pause wherever a word is "|".
    private func words(_ text: String) -> [TranscriptWord] {
        var t = 0.0
        var out: [TranscriptWord] = []
        for token in text.split(separator: " ") {
            if token == "|" { t += 2; continue }
            out.append(TranscriptWord(text: String(token), startTime: t, endTime: t + 0.25))
            t += 0.3
        }
        return out
    }

    func testSentencesSplitAtPunctuationPausesAndCuts() {
        let w = words("Grace is free. It costs us nothing | but it cost him everything. Amen.")
        let all = TranscriptSentences.split(w, spans: [KeptSpan(start: 0, end: 100)])
        XCTAssertEqual(all.map(\.text), ["Grace is free.", "It costs us nothing", "but it cost him everything.", "Amen."])
        XCTAssertEqual(all.map(\.id), [1, 2, 3, 4])

        // A cut section between "free." and "It" puts them in different spans.
        let cut = TranscriptSentences.split(w, spans: [KeptSpan(start: 0, end: 0.86), KeptSpan(start: 0.9, end: 100)])
        XCTAssertEqual(cut[0].span, 0)
        XCTAssertEqual(cut[1].span, 1)
    }

    func testCaptionsBreakAtClausesWithoutOrphans() {
        let w = words("Because they had worked hard for Jesus. To love and serve one another, to make Jesus known.")
        let phrases = CaptionBuilder.phrases(words: w[...], clipStart: 0, clipEnd: 30, maxWords: 4, fits: { _ in true })
        XCTAssertEqual(phrases.map(\.text), ["Because they had", "worked hard for Jesus.",
                                             "To love and", "serve one another,", "to make Jesus known."])
        // Back-to-back phrases hand over without a gap.
        for (a, b) in zip(phrases, phrases.dropFirst()) { XCTAssertEqual(a.end, b.start, accuracy: 0.001) }
    }

    func testCaptionsRespectFit() {
        let w = words("one two three four five six")
        let phrases = CaptionBuilder.phrases(words: w[...], clipStart: 0, clipEnd: 10, maxWords: 8,
                                             fits: { $0.split(separator: " ").count <= 2 })
        XCTAssertEqual(phrases.map(\.text), ["one two", "three four", "five six"])
    }

    func testParsesClaudeReplyAndDropsBadChoices() throws {
        let w = words("First point here. Second point here. Third point here. Fourth point here.")
        let sentences = TranscriptSentences.split(w, spans: [KeptSpan(start: 0, end: 100)])
        let reply = """
        Sure! ```json
        {"clips": [
          {"first_sentence": 3, "last_sentence": 4, "theme": "Later", "mood": "Joyful"},
          {"first_sentence": 1, "last_sentence": 2, "theme": "Opening", "mood": "nonsense"},
          {"first_sentence": 2, "last_sentence": 3, "theme": "Overlaps", "mood": "warm"},
          {"first_sentence": 9, "last_sentence": 9, "theme": "Missing", "mood": "warm"}
        ]}
        ```
        """
        let choices = try ClipSuggestions.parse(reply)
        XCTAssertEqual(choices.count, 4)
        let clips = ClipSuggestions.clips(from: choices, sentences: sentences, words: w, audioURL: nil)
        XCTAssertEqual(clips.map(\.theme), ["Opening", "Later"])          // sermon order
        XCTAssertEqual(clips.map(\.mood), ["reverent", "joyful"])         // unknown → first mood
        XCTAssertEqual(clips[0].firstWord, 0)
        XCTAssertEqual(clips[0].lastWord, 5)
        XCTAssertEqual(clips[1].text, "Third point here. Fourth point here.")
    }

    func testFileNames() {
        let clip = SocialClip(theme: "Grace / eliminates: pride?", mood: "warm", firstWord: 0, lastWord: 0,
                              start: 0, end: 1, text: "")
        XCTAssertEqual(clip.fileName(number: 3), "03 Grace eliminates pride.mp4")
    }

    func testMoodColours() {
        XCTAssertEqual(ClipMood.defaults.count, 35)
        XCTAssertEqual(ClipMood.named("TRIUMPHANT").text, "#FFC71A")
        let c = ClipMood.color("#82334A").components!
        XCTAssertEqual(c[0], 0x82 / 255, accuracy: 0.001)
    }
}
