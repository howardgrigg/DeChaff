import XCTest
@testable import DeChaffCore

final class EpisodeDescriptionsTests: XCTestCase {
    func testParsesJSONEvenInAFence() {
        let reply = "```json\n{\"descriptions\": [\"What does a <b>list</b> of names tell us?\", \"  Second one.  \"]}\n```"
        XCTAssertEqual(EpisodeDescriptions.parse(reply), ["What does a list of names tell us?", "Second one."])
    }

    func testParsesTheOldSquarespaceLayout() {
        let reply = """
        Post Title: Israel and the promise, Romans 9:1-29
        Summary:
        <h2>Israel and the promise</h2>
        <p>Preacher: Tom Mackay</p>
        <p>Reading: Romans 9:1-29</p>
        <p>Romans 16 reads like movie credits — a long list of names. But what if that list reveals the real power of the gospel?</p>
        Episode Duration: 26:21

        Alternative 2: Ever wonder why Paul ends his most epic letter with a list of names?
        Alternative 3: What does a list of names tell us about the gospel? Quite a lot.
        """
        let options = EpisodeDescriptions.parse(reply)
        XCTAssertEqual(options.count, 3)
        XCTAssertTrue(options[0].hasPrefix("Romans 16 reads like movie credits"))
        XCTAssertTrue(options[1].hasPrefix("Ever wonder"))
    }

    func testSquarespaceBlock() {
        let tags = SermonTags(title: "Israel and the promise", reading: "Romans 9:1-29", preacher: "Tom Mackay",
                              series: "Romans", date: Date(timeIntervalSince1970: 1_795_000_000))
        let block = EpisodeDescriptions.squarespaceBlock(tags: tags, description: "Grace & truth.", durationSeconds: 1581)
        XCTAssertTrue(block.hasPrefix("Post Title: Israel and the promise, Romans 9:1-29\nEpisode Title: Israel and the promise, Romans 9:1-29 | Tom Mackay\nSubtitle: Romans\nSummary:\n<h2>Israel and the promise</h2>\n<p>Preacher: Tom Mackay</p>"))
        XCTAssertTrue(block.contains("<p>Grace &amp; truth.</p>\nEpisode Duration: 26:21"))
    }

    func testSystemPromptOverridesTheGuidanceFormat() {
        let p = EpisodeDescriptions.systemPrompt(guidance: "OUTPUT FORMAT\nPost Title: …", count: 3)
        XCTAssertTrue(p.contains("Write 3 different description options"))
        XCTAssertTrue(p.contains("Ignore any output format"))
    }
}
