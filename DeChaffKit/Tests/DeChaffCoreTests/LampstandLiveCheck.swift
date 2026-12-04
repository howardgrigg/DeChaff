import XCTest
@testable import DeChaffCore

/// Talks to a local Lampstand (docker, :8080) when LAMPSTAND_LIVE is set: checks the
/// connect page accepts DeChaff's request, and that a bad key reads as "connect again".
final class LampstandLiveCheck: XCTestCase {
    func testLocalLampstand() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["LAMPSTAND_LIVE"] != nil)
        let base = URL(string: "http://localhost:8080")!
        let connect = LampstandConnectRequest(base: base, device: "Test Mac", redirectURI: "http://127.0.0.1:5555/connected")
        let (_, response) = try await URLSession.shared.data(from: connect.url)
        let http = response as! HTTPURLResponse
        print("connect page:", http.statusCode, http.url?.path ?? "")
        XCTAssertLessThan(http.statusCode, 400)

        do {
            _ = try await LampstandClient(base: base, token: "lamp_wrong").me()
            XCTFail("a wrong key worked")
        } catch let e as LampstandError {
            XCTAssertTrue(e.needsReconnect, "\(e)")
        }
        do {
            _ = try await LampstandClient(base: base, token: nil).connect(code: "nope", request: connect)
            XCTFail("a wrong code worked")
        } catch let e as LampstandError {
            print("bad code:", e.localizedDescription)
            XCTAssertTrue(e.needsReconnect, "\(e)")
        }
    }
}
