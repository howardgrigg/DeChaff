import XCTest
@testable import DeChaffCore

final class LampstandTests: XCTestCase {
    /// An episode trimmed to 10–40 s with 20–25 s cut out, and 2 s of a 3 s silence at
    /// kept 5–8 s removed (1 s kept).
    private func episode() -> ProcessedEpisode {
        ProcessedEpisode(
            outputPath: "/tmp/x.mp3", sourcePath: "/tmp/x.m4a",
            kept: [KeptSpan(start: 10, end: 20), KeptSpan(start: 25, end: 40)],
            silences: [SilenceSegment(startSeconds: 5, endSeconds: 8, keptSeconds: 1)],
            chapters: [Chapter(timeSeconds: 0, title: "Bible Reading: Romans 16"),
                       Chapter(timeSeconds: 12.25, title: "Sermon")],
            durationSeconds: 23,
            tags: SermonTags(title: "Birthday Sunday", reading: "Romans 16", preacher: "A", series: "S",
                             date: Date(timeIntervalSince1970: 1_763_164_800)))   // 2025-11-15
    }

    func testOutputTimeFollowsTrimCutsAndSilences() {
        let e = episode()
        XCTAssertEqual(e.outputTime(10), 0, accuracy: 1e-9)     // trim start
        XCTAssertEqual(e.outputTime(14), 4, accuracy: 1e-9)     // before the silence
        XCTAssertEqual(e.outputTime(19), 7, accuracy: 1e-9)     // kept 9, minus 2 s removed
        XCTAssertEqual(e.outputTime(22), 8, accuracy: 1e-9)     // in the cut: snaps to it
        XCTAssertEqual(e.outputTime(26), 9, accuracy: 1e-9)     // kept 11 − 2
    }

    func testTranscriptIsOneSegmentPerSentenceOnTheEpisodeTimeline() throws {
        let words = [
            TranscriptWord(text: "Before", startTime: 2, endTime: 2.5),          // before the trim
            TranscriptWord(text: "Grace", startTime: 11, endTime: 11.5),
            TranscriptWord(text: "is", startTime: 11.6, endTime: 11.8),
            TranscriptWord(text: "free.", startTime: 11.9, endTime: 12.3),
            TranscriptWord(text: "Cut", startTime: 21, endTime: 21.5),           // in the cut
            TranscriptWord(text: "Amen.", startTime: 26, endTime: 26.5),
        ]
        let e = episode()
        let segments = e.transcriptSegments(words)
        XCTAssertEqual(segments.map(\.text), ["Grace is free.", "Amen."])
        XCTAssertEqual(segments[0].start, 1, accuracy: 1e-9)
        XCTAssertEqual(segments[0].end, 2.3, accuracy: 1e-9)
        XCTAssertEqual(segments[1].start, 9, accuracy: 1e-9)

        let json = try JSONSerialization.jsonObject(with: Data(e.transcriptJSON(words).utf8)) as! [String: Any]
        XCTAssertEqual(json["version"] as? String, "1.0.0")
        let first = (json["segments"] as! [[String: Any]])[0]
        XCTAssertEqual(first["body"] as? String, "Grace is free.")
        XCTAssertEqual(first["startTime"] as? Double, 1)

        let chapters = try JSONSerialization.jsonObject(with: Data(e.chaptersJSON.utf8)) as! [String: Any]
        XCTAssertEqual(chapters["version"] as? String, "1.2.0")
        XCTAssertEqual((chapters["chapters"] as! [[String: Any]])[1]["startTime"] as? Double, 12.25)
    }

    func testUploadFields() {
        var upload = LampstandUpload(episode: episode(), words: nil, publish: true)
        upload.summary = "About grace."
        let fields = Dictionary(uniqueKeysWithValues: upload.fields)
        XCTAssertEqual(fields["publish"], "1")
        XCTAssertEqual(fields["title"], "Birthday Sunday, Romans 16")
        XCTAssertEqual(fields["passage"], "Romans 16")
        XCTAssertEqual(fields["duration_seconds"], "23.0")
        XCTAssertNil(fields["transcript"])
        XCTAssertNotNil(fields["chapters"])
        XCTAssertEqual(fields["preached_on"]?.count, 10)
    }

    func testPKCEChallengeMatchesRFC7636() {
        // RFC 7636 appendix B.
        let verifier = "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"
        let challenge = Data(SHA256Hash.digest(Data(verifier.utf8))).base64URL
        XCTAssertEqual(challenge, "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
    }

    func testConnectRequestAndCallback() throws {
        let r = LampstandConnectRequest(base: URL(string: "http://localhost:8080")!, device: "Howard’s Mac", redirectURI: "http://127.0.0.1:5555/connected")
        let items = URLComponents(url: r.url, resolvingAgainstBaseURL: false)!.queryItems!
        func q(_ n: String) -> String? { items.first { $0.name == n }?.value }
        XCTAssertEqual(r.url.path, "/connect")
        XCTAssertEqual(q("redirect_uri"), "http://127.0.0.1:5555/connected")
        XCTAssertEqual(q("code_challenge_method"), "S256")
        XCTAssertFalse(q("code_challenge")!.contains("="))
        XCTAssertGreaterThanOrEqual(r.verifier.count, 43)

        XCTAssertEqual(r.callback(URL(string: "dechaff://connected?code=abc&state=\(r.state)")!), .code("abc"))
        XCTAssertEqual(r.callback(URL(string: "dechaff://connected?error=access_denied&state=\(r.state)")!), .denied)
        XCTAssertEqual(r.callback(URL(string: "dechaff://connected?code=abc&state=nope")!), .wrongState)
    }

    func testDecodesSeriesArtwork() throws {
        let json = #"{"date":"2026-11-15","title":"The Time is Now","passage":null,"series":"Romans","preacher":null,"series_artwork":{"url":"http://localhost:8080/media/1/a.png","width":900,"height":900},"sermons":[]}"#
        let sunday = try JSONDecoder().decode(LampstandSunday.self, from: Data(json.utf8))
        XCTAssertEqual(sunday.series_artwork?.sizeText, "900×900")
        XCTAssertEqual(sunday.series_artwork?.isPodcastSize, false)
        let series = try JSONDecoder().decode(LampstandSeries.self, from: Data(#"{"id":"1","name":"Romans","book":"Romans","artwork":null}"#.utf8))
        XCTAssertNil(series.artwork)
    }

    func testNormalisedURL() {
        XCTAssertEqual(LampstandAccount.normalisedURL("lampstand.example.org/")?.absoluteString, "https://lampstand.example.org")
        XCTAssertEqual(LampstandAccount.normalisedURL("localhost:8080")?.absoluteString, "http://localhost:8080")
        XCTAssertNil(LampstandAccount.normalisedURL("ftp://x"))
    }

    func testMultipartBody() throws {
        let dir = FileManager.default.temporaryDirectory
        let audio = dir.appendingPathComponent("lampstand-test.mp3")
        try Data("MP3DATA".utf8).write(to: audio)
        var upload = LampstandUpload(preachedOn: "2026-11-15", publish: false)
        upload.audio = audio
        let body = dir.appendingPathComponent("lampstand-test.multipart")
        try LampstandClient.writeMultipart(upload, boundary: "B", to: body)
        let text = try String(contentsOf: body, encoding: .utf8)
        XCTAssertTrue(text.hasPrefix("--B\r\nContent-Disposition: form-data; name=\"preached_on\"\r\n\r\n2026-11-15\r\n"))
        XCTAssertTrue(text.contains("name=\"audio\"; filename=\"lampstand-test.mp3\"\r\nContent-Type: audio/mpeg\r\n\r\nMP3DATA\r\n"))
        XCTAssertTrue(text.hasSuffix("--B--\r\n"))
    }
}

import CryptoKit
private enum SHA256Hash { static func digest(_ d: Data) -> SHA256.Digest { SHA256.hash(data: d) } }
