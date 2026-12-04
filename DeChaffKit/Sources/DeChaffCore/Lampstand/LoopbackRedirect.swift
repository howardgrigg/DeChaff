import Foundation
import Network

/// Receives an OAuth redirect on http://127.0.0.1:{port}/connected (RFC 8252 §7.3).
/// The port is chosen by the system, so the browser's answer always reaches the copy of
/// DeChaff that asked — unlike a URL scheme, which Launch Services gives to one copy.
public final class LoopbackRedirect: @unchecked Sendable {
    public typealias Reply = @Sendable (_ title: String, _ message: String) -> Void

    private let listener: NWListener
    private let queue = DispatchQueue(label: "dechaff.loopback")
    private let lock = NSLock()
    private var waiter: CheckedContinuation<(url: URL, reply: Reply), Error>?
    private var finished = false
    public private(set) var port: UInt16 = 0

    public var redirectURI: String { "http://127.0.0.1:\(port)/connected" }

    private init(listener: NWListener) { self.listener = listener }

    /// Starts listening on a free port on the loopback interface only.
    public static func start() async throws -> LoopbackRedirect {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        parameters.acceptLocalOnly = true
        let listener = try NWListener(using: parameters)
        let redirect = LoopbackRedirect(listener: listener)
        listener.newConnectionHandler = { [weak redirect] in redirect?.accept($0) }
        redirect.port = try await withCheckedThrowingContinuation { (c: CheckedContinuation<UInt16, Error>) in
            let once = Once()
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    once.run { c.resume(returning: listener.port?.rawValue ?? 0) }
                case .failed(let error):
                    once.run { c.resume(throwing: error) }
                case .cancelled:
                    once.run { c.resume(throwing: CancellationError()) }
                default: break
                }
            }
            listener.start(queue: redirect.queue)
        }
        return redirect
    }

    /// Waits for the browser to arrive at /connected. Returns its address (with the query)
    /// and a function that answers the browser with a short page. Gives up after `timeout`.
    public func callback(timeout: TimeInterval = 300) async throws -> (url: URL, reply: Reply) {
        queue.asyncAfter(deadline: .now() + timeout) { [weak self] in
            self?.fail(with: URLError(.timedOut))
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { c in
                lock.withLock {
                    if finished { c.resume(throwing: CancellationError()) } else { waiter = c }
                }
            }
        } onCancel: { [weak self] in
            self?.fail(with: CancellationError())
        }
    }

    public func stop() { fail(with: CancellationError()) }

    private func fail(with error: Error) {
        let c: CheckedContinuation<(url: URL, reply: Reply), Error>? = lock.withLock {
            guard !finished else { return nil }
            finished = true
            defer { waiter = nil }
            return waiter
        }
        listener.cancel()
        c?.resume(throwing: error)
    }

    // MARK: HTTP

    private func accept(_ connection: NWConnection) {
        connection.start(queue: queue)
        read(connection, buffer: Data())
    }

    private func read(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, isComplete, error in
            guard let self else { connection.cancel(); return }
            var buffer = buffer
            if let data { buffer.append(data) }
            if let end = buffer.range(of: Data("\r\n\r\n".utf8)) {
                self.handle(connection, head: String(decoding: buffer[..<end.lowerBound], as: UTF8.self))
            } else if isComplete || error != nil || buffer.count > 65_536 {
                connection.cancel()
            } else {
                self.read(connection, buffer: buffer)
            }
        }
    }

    private func handle(_ connection: NWConnection, head: String) {
        let parts = head.split(separator: "\r\n").first?.split(separator: " ") ?? []
        guard parts.count >= 2, parts[0] == "GET",
              let url = URL(string: "http://127.0.0.1:\(port)\(parts[1])"), url.path == "/connected" else {
            Self.send(connection, status: "404 Not Found", body: "Not found")
            return
        }
        let reply: Reply = { title, message in
            Self.send(connection, status: "200 OK", body: Self.page(title: title, message: message))
        }
        let c: CheckedContinuation<(url: URL, reply: Reply), Error>? = lock.withLock {
            guard !finished else { return nil }
            finished = true
            defer { waiter = nil }
            return waiter
        }
        guard let c else {
            reply("Already finished", "DeChaff isn't waiting to connect any more. Try again from DeChaff.")
            return
        }
        listener.cancel()   // one answer only; this connection stays open for the reply
        c.resume(returning: (url: url, reply: reply))
    }

    private static func send(_ connection: NWConnection, status: String, body: String) {
        let bytes = Data(body.utf8)
        let head = "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(bytes.count)\r\n"
            + "Cache-Control: no-store\r\nConnection: close\r\n\r\n"
        connection.send(content: Data(head.utf8) + bytes, completion: .contentProcessed { _ in connection.cancel() })
    }

    static func page(title: String, message: String) -> String {
        func esc(_ s: String) -> String {
            s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;")
        }
        return """
        <!doctype html><html lang="en"><head><meta charset="utf-8"><title>\(esc(title)) – DeChaff</title>
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <style>body{font:16px -apple-system,system-ui,sans-serif;display:grid;place-items:center;min-height:90vh;margin:0;\
        background:#f5f5f7;color:#1d1d1f}main{max-width:26rem;padding:2rem;text-align:center}h1{font-size:1.4rem}\
        @media(prefers-color-scheme:dark){body{background:#1d1d1f;color:#f5f5f7}}</style></head>
        <body><main><h1>\(esc(title))</h1><p>\(esc(message))</p></main></body></html>
        """
    }
}

/// Runs a closure at most once, from any thread.
private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func run(_ body: () -> Void) {
        let first = lock.withLock { () -> Bool in
            if done { return false }
            done = true
            return true
        }
        if first { body() }
    }
}
