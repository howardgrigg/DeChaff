import Foundation
import CryptoKit
import Security

// Lampstand is the church's management system. DeChaff sends it the finished sermon —
// the MP3, its details, chapters and transcript — for the website and podcast.
// The API is described in Lampstand's docs/api.md.

// MARK: - Settings and the key

public enum LampstandAccount {
    /// UserDefaults key for Lampstand's address, in the app's defaults domain.
    public static let urlKey = "dechaff.lampstand.url"
    static let keychainService = "com.dechaff.app"
    static let keychainAccount = "lampstand-token"

    /// Lampstand's address from `defaults`, or nil when none is set.
    public static func baseURL(_ defaults: UserDefaults = .standard) -> URL? {
        guard let text = defaults.string(forKey: urlKey)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else { return nil }
        return normalisedURL(text)
    }

    /// "lampstand.example.org" → "https://lampstand.example.org", without a trailing slash.
    public static func normalisedURL(_ text: String) -> URL? {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while t.hasSuffix("/") { t.removeLast() }
        if !t.contains("://") { t = (t.hasPrefix("localhost") || t.hasPrefix("127.") ? "http://" : "https://") + t }
        guard let url = URL(string: t), let scheme = url.scheme, ["http", "https"].contains(scheme),
              url.host != nil else { return nil }
        return url
    }

    /// The key Lampstand gave this Mac, from the Keychain.
    public static var token: String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Whether a key is saved, without reading it (which could ask the user's permission).
    public static var hasToken: Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount,
            kSecReturnAttributes as String: true,
        ]
        var result: AnyObject?
        return SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess
    }

    /// Saves the key. The app also lets its own MCP server (beside it in the bundle) read
    /// it without asking, so the assistant can publish too.
    public static func saveToken(_ token: String, trustingExecutablesIn bundle: Bundle = .main) {
        deleteToken()
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount,
            kSecAttrLabel as String: "DeChaff – Lampstand",
            kSecValueData as String: Data(token.utf8),
        ]
        if let access = sharedAccess(bundle) { query[kSecAttrAccess as String] = access }
        if SecItemAdd(query as CFDictionary, nil) != errSecSuccess {
            query.removeValue(forKey: kSecAttrAccess as String)
            SecItemAdd(query as CFDictionary, nil)
        }
    }

    public static func deleteToken() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount,
        ]
        SecItemDelete(query as CFDictionary)
    }

    /// An access list trusting this app and the dechaff-mcp tool inside it.
    private static func sharedAccess(_ bundle: Bundle) -> SecAccess? {
        var apps: [SecTrustedApplication] = []
        var me: SecTrustedApplication?
        if SecTrustedApplicationCreateFromPath(nil, &me) == errSecSuccess, let me { apps.append(me) }
        if let mcp = bundle.executableURL?.deletingLastPathComponent().appendingPathComponent("dechaff-mcp"),
           FileManager.default.isExecutableFile(atPath: mcp.path) {
            var tool: SecTrustedApplication?
            if SecTrustedApplicationCreateFromPath(mcp.path, &tool) == errSecSuccess, let tool { apps.append(tool) }
        }
        guard apps.count > 1 else { return nil }
        var access: SecAccess?
        guard SecAccessCreate("DeChaff – Lampstand" as CFString, apps as CFArray, &access) == errSecSuccess else { return nil }
        return access
    }
}

// MARK: - Connecting (OAuth for native apps, with PKCE)

/// One attempt at connecting: open `url` in the browser, then finish with the code
/// Lampstand sends back to `redirectURI` (DeChaff's `LoopbackRedirect`).
public struct LampstandConnectRequest: Sendable {
    public let base: URL
    public let redirectURI: String
    public let verifier: String
    public let state: String
    public let url: URL

    public init(base: URL, device: String, redirectURI: String) {
        self.base = base
        self.redirectURI = redirectURI
        verifier = Self.random(48)
        state = Self.random(24)
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64URL
        var c = URLComponents(url: base.appendingPathComponent("connect"), resolvingAgainstBaseURL: false)!
        c.queryItems = [
            URLQueryItem(name: "app", value: "DeChaff"),
            URLQueryItem(name: "device", value: device),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
        ]
        url = c.url!
    }

    public enum Callback: Equatable, Sendable {
        case code(String)
        case denied
        /// Not for this request (a stale or forged link).
        case wrongState
        case invalid
    }

    /// Reads the address the browser was sent back to.
    public func callback(_ url: URL) -> Callback {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        guard value("state") == state else { return .wrongState }
        if value("error") != nil { return .denied }
        guard let code = value("code"), !code.isEmpty else { return .invalid }
        return .code(code)
    }

    static func random(_ bytes: Int) -> String {
        var data = Data(count: bytes)
        _ = data.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, bytes, $0.baseAddress!) }
        return data.base64URL
    }
}

extension Data {
    /// base64url without padding (RFC 7636).
    var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}

// MARK: - Replies

public struct LampstandSermon: Decodable, Sendable, Identifiable {
    public struct Audio: Decodable, Sendable {
        public var url: String?
        public var bytes: Int?
        public var duration_seconds: Double?
    }
    public var id: String
    public var preached_on: String?
    public var title: String?
    public var passage: String?
    public var series: String?
    public var preacher: String?
    public var youtube: String?
    public var published: Bool?
    public var audio: Audio?
    public var website_url: String?
    public var lampstand_url: String?
}

/// A series' square picture, as uploaded (PNG or JPEG). Its address is public.
public struct LampstandArtwork: Decodable, Sendable, Hashable {
    public var url: String
    public var width: Int?
    public var height: Int?

    /// Podcast directories want 1400–3000 px square.
    public var isPodcastSize: Bool {
        guard let width, let height else { return true }
        return min(width, height) >= 1400
    }
    public var sizeText: String { width.map { "\($0)×\(height ?? $0)" } ?? "unknown size" }
}

public struct LampstandSunday: Decodable, Sendable {
    public var date: String
    public var title: String?
    public var passage: String?
    public var series: String?
    public var preacher: String?
    public var series_artwork: LampstandArtwork?
    public var sermons: [LampstandSermon]
}

public struct LampstandSeries: Decodable, Sendable, Identifiable, Hashable {
    public var id: String
    public var name: String
    public var book: String?
    public var artwork: LampstandArtwork?
}

public struct LampstandMe: Decodable, Sendable {
    public struct Can: Decodable, Sendable { public var sermons: Bool }
    public var name: String
    public var app: String?
    public var device: String?
    public var can: Can
}

public enum LampstandError: LocalizedError, Sendable {
    /// The key is gone or was disconnected: forget it and connect again.
    case reconnect(String)
    /// 422: `errors` has messages per field.
    case invalid(String, [String: [String]])
    /// 409: the Sunday has more than one sermon; send again with one's id.
    case choose(String, [LampstandSermon])
    case forbidden(String)
    case tooLarge(String)
    case other(String)

    public var errorDescription: String? {
        switch self {
        case .reconnect(let m), .forbidden(let m), .tooLarge(let m), .other(let m), .choose(let m, _): return m
        case .invalid(let m, let errors):
            let lines = errors.keys.sorted().flatMap { errors[$0] ?? [] }
            return lines.isEmpty ? m : lines.joined(separator: "\n")
        }
    }

    public var needsReconnect: Bool { if case .reconnect = self { return true } else { return false } }
}

// MARK: - The sermon to send

/// A sermon for `POST /api/v1/sermons`. Nil fields are left out, so Lampstand keeps
/// what it already has; an empty string clears the field.
public struct LampstandUpload: Sendable {
    public var preachedOn: String
    public var publish: Bool
    public var audio: URL?
    public var durationSeconds: Double?
    public var title: String?
    public var passage: String?
    public var series: String?
    public var preacher: String?
    public var youtube: String?
    public var summary: String?
    public var chapters: String?
    public var transcript: String?
    public var sermonID: String?

    public init(preachedOn: String, publish: Bool) {
        self.preachedOn = preachedOn
        self.publish = publish
    }

    /// Everything DeChaff knows about `episode`, with `words` as its transcript.
    public init(episode: ProcessedEpisode, words: [TranscriptWord]?, publish: Bool) {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; f.locale = Locale(identifier: "en_US_POSIX")
        self.init(preachedOn: f.string(from: episode.date), publish: publish)
        audio = URL(fileURLWithPath: episode.outputPath)
        durationSeconds = episode.durationSeconds > 0 ? (episode.durationSeconds * 10).rounded() / 10 : nil
        title = episode.joinedTitle.nilIfEmpty
        passage = episode.reading.nilIfEmpty
        series = episode.series.nilIfEmpty
        preacher = episode.preacher.nilIfEmpty
        youtube = episode.youtube ?? SourceVideoIndex.webURL(for: URL(fileURLWithPath: episode.sourcePath))
        if !episode.chapters.isEmpty { chapters = episode.chaptersJSON }
        if let words, !words.isEmpty { transcript = episode.transcriptJSON(words) }
    }

    var fields: [(String, String)] {
        var f: [(String, String)] = [("preached_on", preachedOn), ("publish", publish ? "1" : "0")]
        func add(_ name: String, _ value: String?) { if let value { f.append((name, value)) } }
        add("duration_seconds", durationSeconds.map { String(format: "%.1f", $0) })
        add("title", title); add("passage", passage); add("series", series); add("preacher", preacher)
        add("youtube", youtube); add("summary", summary); add("chapters", chapters)
        add("transcript", transcript); add("sermon_id", sermonID)
        return f
    }
}

extension String {
    var nilIfEmpty: String? {
        let t = trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }
}

// MARK: - Client

public struct LampstandClient: Sendable {
    public var base: URL
    public var token: String?

    public init(base: URL, token: String?) {
        self.base = base
        self.token = token
    }

    /// The client for the saved address and key, or nil if either is missing.
    public static func saved(_ defaults: UserDefaults = .standard) -> LampstandClient? {
        guard let base = LampstandAccount.baseURL(defaults), let token = LampstandAccount.token else { return nil }
        return LampstandClient(base: base, token: token)
    }

    public struct Connection: Decodable, Sendable {
        public var token: String
        public var name: String
    }

    /// Swaps the code from the browser for a key.
    public func connect(code: String, request: LampstandConnectRequest) async throws -> Connection {
        let body = try JSONSerialization.data(withJSONObject: [
            "code": code, "code_verifier": request.verifier, "redirect_uri": request.redirectURI,
        ])
        var r = makeRequest("connect/token", method: "POST")
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = body
        return try decode(Connection.self, try await send(r))
    }

    public func me() async throws -> LampstandMe {
        try decode(LampstandMe.self, try await send(makeRequest("me")))
    }

    public func sunday(_ date: String) async throws -> LampstandSunday {
        try decode(LampstandSunday.self, try await send(makeRequest("sermons/sunday/\(date)")))
    }

    public func series() async throws -> [LampstandSeries] {
        struct Reply: Decodable { var series: [LampstandSeries] }
        return try decode(Reply.self, try await send(makeRequest("series"))).series
    }

    /// Sends the sermon. Returns it as Lampstand now has it, and whether it was new.
    public func publish(_ upload: LampstandUpload,
                        progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> (sermon: LampstandSermon, created: Bool) {
        let boundary = "DeChaff-\(UUID().uuidString)"
        let body = FileManager.default.temporaryDirectory.appendingPathComponent("dechaff-lampstand-\(UUID().uuidString).multipart")
        defer { try? FileManager.default.removeItem(at: body) }
        try Self.writeMultipart(upload, boundary: boundary, to: body)

        var r = makeRequest("sermons", method: "POST")
        r.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        r.timeoutInterval = 600
        let delegate = UploadProgress(progress)
        let (data, response) = try await URLSession.shared.upload(for: r, fromFile: body, delegate: delegate)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        try check(status: status, data: data)
        progress(1)
        return (try decode(LampstandSermon.self, data), status == 201)
    }

    // MARK: Plumbing

    func makeRequest(_ path: String, method: String = "GET") -> URLRequest {
        var r = URLRequest(url: base.appendingPathComponent("api/v1").appendingPathComponent(path))
        r.httpMethod = method
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token { r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        r.timeoutInterval = 30
        return r
    }

    func send(_ request: URLRequest) async throws -> Data {
        let data: Data, response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch let error as URLError {
            throw LampstandError.other("Couldn't reach Lampstand at \(base.absoluteString): \(error.localizedDescription)")
        }
        try check(status: (response as? HTTPURLResponse)?.statusCode ?? 0, data: data)
        return data
    }

    func check(status: Int, data: Data) throws {
        guard !(200..<300).contains(status) else { return }
        struct Problem: Decodable {
            var message: String?
            var errors: [String: [String]]?
            var reconnect: Bool?
            var sermons: [LampstandSermon]?
        }
        let p = try? JSONDecoder().decode(Problem.self, from: data)
        let message = p?.message ?? HTTPURLResponse.localizedString(forStatusCode: status).capitalized
        if status == 401 || p?.reconnect == true {
            throw LampstandError.reconnect(p?.message ?? "Lampstand has disconnected DeChaff. Connect again.")
        }
        switch status {
        case 422: throw LampstandError.invalid(message, p?.errors ?? [:])
        case 409: throw LampstandError.choose(message, p?.sermons ?? [])
        case 403: throw LampstandError.forbidden(p?.message ?? "Your Lampstand account can't add sermons.")
        case 413: throw LampstandError.tooLarge(p?.message ?? "The recording is too big for Lampstand (the limit is 300 MB).")
        default:  throw LampstandError.other("Lampstand: \(message) (\(status))")
        }
    }

    func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
        do { return try JSONDecoder().decode(type, from: data) }
        catch { throw LampstandError.other("Lampstand sent a reply DeChaff doesn't understand.") }
    }

    /// Writes the multipart body to a file, streaming the recording rather than loading it.
    static func writeMultipart(_ upload: LampstandUpload, boundary: String, to url: URL) throws {
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let out = try FileHandle(forWritingTo: url)
        defer { try? out.close() }
        func write(_ s: String) throws { try out.write(contentsOf: Data(s.utf8)) }
        for (name, value) in upload.fields {
            try write("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n")
        }
        if let audio = upload.audio {
            let type = audio.pathExtension.lowercased() == "m4a" ? "audio/mp4" : "audio/mpeg"
            let filename = audio.lastPathComponent.replacingOccurrences(of: "\"", with: "'")
            try write("--\(boundary)\r\nContent-Disposition: form-data; name=\"audio\"; filename=\"\(filename)\"\r\n"
                      + "Content-Type: \(type)\r\n\r\n")
            let input = try FileHandle(forReadingFrom: audio)
            defer { try? input.close() }
            while let chunk = try input.read(upToCount: 1 << 20), !chunk.isEmpty {
                try out.write(contentsOf: chunk)
            }
            try write("\r\n")
        }
        try write("--\(boundary)--\r\n")
    }
}

private final class UploadProgress: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    let report: @Sendable (Double) -> Void
    init(_ report: @escaping @Sendable (Double) -> Void) { self.report = report }

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
                    totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        guard totalBytesExpectedToSend > 0 else { return }
        report(min(0.99, Double(totalBytesSent) / Double(totalBytesExpectedToSend)))
    }
}
