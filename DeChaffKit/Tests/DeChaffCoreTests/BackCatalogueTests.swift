import XCTest
@testable import DeChaffCore

final class BackCatalogueTests: XCTestCase {
    func testWholeFileTranscriptIsOneSegmentASentenceOnTheFilesTimeline() throws {
        let words = [
            TranscriptWord(text: "Our", startTime: 0.5, endTime: 0.7),
            TranscriptWord(text: "reading.", startTime: 0.8, endTime: 1.2345),
            TranscriptWord(text: "Amen.", startTime: 3600.1, endTime: 3600.6),
        ]
        let object = PodcastTranscript.object(words)
        XCTAssertEqual(object["version"] as? String, "1.0.0")
        let segments = try XCTUnwrap(object["segments"] as? [[String: Any]])
        XCTAssertEqual(segments.count, 2)
        XCTAssertEqual(segments[0]["body"] as? String, "Our reading.")
        XCTAssertEqual(segments[0]["startTime"] as? Double, 0.5)
        XCTAssertEqual(segments[0]["endTime"] as? Double, 1.235)
        XCTAssertEqual(segments[1]["startTime"] as? Double, 3600.1)
    }

    func testMissingListAndTranscriptRequests() throws {
        let client = LampstandClient(base: URL(string: "https://example.org")!, token: "lamp_x")
        var r = client.makeRequest("sermons/01ab/transcript", method: "PUT")
        XCTAssertEqual(r.url?.absoluteString, "https://example.org/api/v1/sermons/01ab/transcript")
        XCTAssertEqual(r.value(forHTTPHeaderField: "Authorization"), "Bearer lamp_x")
        r = client.makeRequest("sermons")
        XCTAssertEqual(r.httpMethod, "GET")
    }

    func testOnlyOneRunAtATime() {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("dechaff-lock-\(UUID().uuidString)")
        let first = RunLock(url)
        XCTAssertNotNil(first)
        XCTAssertNil(RunLock(url))
        first?.release()
        let again = RunLock(url)
        XCTAssertNotNil(again)
        again?.release()
    }
}
