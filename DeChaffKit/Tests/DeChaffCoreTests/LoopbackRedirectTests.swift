import XCTest
@testable import DeChaffCore

final class LoopbackRedirectTests: XCTestCase {
    func testReceivesTheRedirectAndAnswersTheBrowser() async throws {
        let redirect = try await LoopbackRedirect.start()
        XCTAssertTrue(redirect.redirectURI.hasPrefix("http://127.0.0.1:"))
        XCTAssertNotEqual(redirect.port, 0)

        async let browser = URLSession.shared.data(from: URL(string: redirect.redirectURI + "?code=abc&state=xyz")!)
        let (url, reply) = try await redirect.callback(timeout: 10)
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!
        XCTAssertEqual(items.first { $0.name == "code" }?.value, "abc")
        reply("DeChaff is connected", "You can close this tab.")

        let (data, response) = try await browser
        XCTAssertEqual((response as! HTTPURLResponse).statusCode, 200)
        XCTAssertTrue(String(decoding: data, as: UTF8.self).contains("DeChaff is connected"))
    }

    func testTimesOut() async throws {
        let redirect = try await LoopbackRedirect.start()
        do {
            _ = try await redirect.callback(timeout: 0.2)
            XCTFail("didn't time out")
        } catch let e as URLError {
            XCTAssertEqual(e.code, .timedOut)
        }
    }
}
