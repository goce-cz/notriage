import Foundation
import Network

// MCP over Streamable HTTP (revision 2026-07-28), on Network.framework, for a server inside the app.
//
// One endpoint, `POST /mcp`, answering every request with one `application/json` body (no SSE: nothing here streams).
// `GET` and `DELETE /mcp` get 405, as the spec asks of a server without the old GET stream and sessions. No session
// ids are minted. Listens on the IPv4 loopback address only (127.0.0.1). No authentication; the browser
// protections the spec requires are kept: a request with an `Origin` that is not a localhost origin gets 403, and so
// does one whose `Host` is not localhost / 127.0.0.1 / [::1] with this server's port (DNS rebinding).

public enum MCPHTTPServerError: Error, CustomStringConvertible, Equatable {
    /// The port could not be bound (typically taken by another process).
    case bindFailed(port: UInt16, detail: String)

    public var description: String {
        switch self {
        case .bindFailed(let port, let detail): return "Could not listen on port \(port): \(detail)"
        }
    }
}

public final class MCPHTTPServer: @unchecked Sendable {
    /// The port the app listens on unless configured otherwise.
    public static let defaultPort: UInt16 = 47613
    /// The MCP endpoint path.
    public static let endpointPath = "/mcp"
    /// Largest request body accepted (413 above it).
    public static let maxBodyBytes = 1 << 20
    /// Largest request line plus headers accepted (431 above it).
    static let maxHeaderBytes = 16 * 1024
    /// Open connections at most; further ones are closed at once.
    static let maxConnections = 32
    /// A connection with no complete request for this long is closed.
    static let idleTimeout: TimeInterval = 30

    private let requestedPort: UInt16
    private let dispatcher: MCPDispatcher
    private let log: @Sendable (String) -> Void
    private let queue = DispatchQueue(label: "notriage.mcp.http")
    private var listeners: [NWListener] = []
    private var connections: [ObjectIdentifier: HTTPConnection] = [:]
    private var boundPort: UInt16?

    /// Called on a private queue when a listener fails after `start` succeeded (e.g. the network stack went away).
    public var onFailure: (@Sendable (Error) -> Void)?

    /// `port` 0 picks a free one (see `port` after `start`).
    public init(port: UInt16 = MCPHTTPServer.defaultPort, inbox: any MCPInbox, log: @escaping @Sendable (String) -> Void = { _ in }) {
        self.requestedPort = port
        self.dispatcher = MCPDispatcher(tools: MCPTools(inbox: inbox, log: log))
        self.log = log
    }

    /// The port listened on, after a successful `start`.
    public var port: UInt16? { queue.sync { boundPort } }

    /// "http://127.0.0.1:<port>/mcp", after a successful `start`.
    public var url: URL? { port.map { URL(string: "http://127.0.0.1:\($0)\(Self.endpointPath)")! } }

    /// Starts listening on 127.0.0.1. Throws `MCPHTTPServerError.bindFailed` when the port cannot be bound (taken).
    /// Calling it again while running does nothing.
    ///
    /// Only the IPv4 loopback address is bound: Network.framework cannot bind ::1 to the same port next to it
    /// without address reuse, which would let another process share the port. Clients use http://127.0.0.1:<port>/mcp.
    public func start() async throws {
        if port != nil { return }
        let listener = try await listen(host: .ipv4(.loopback), port: requestedPort)
        let actual = listener.port?.rawValue ?? requestedPort
        queue.sync {
            listeners = [listener]
            boundPort = actual
        }
        listener.stateUpdateHandler = { [weak self] state in
            if case .failed(let e) = state { self?.log("MCP server: listener failed: \(e)"); self?.onFailure?(e) }
        }
        log("MCP server listening on http://127.0.0.1:\(actual)\(Self.endpointPath)")
    }

    /// Stops listening and closes every connection.
    public func stop() {
        queue.sync {
            for l in listeners { l.stateUpdateHandler = nil; l.cancel() }
            listeners = []
            for c in connections.values { c.close() }
            connections = [:]
            boundPort = nil
        }
    }

    deinit { for l in listeners { l.cancel() } }

    private func listen(host: NWEndpoint.Host, port: UInt16) async throws -> NWListener {
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = false
        if let ip = params.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options { ip.version = .v4 }
        params.requiredLocalEndpoint = .hostPort(host: host, port: NWEndpoint.Port(rawValue: port) ?? .any)
        let listener: NWListener
        do { listener = try NWListener(using: params) } catch {
            throw MCPHTTPServerError.bindFailed(port: port, detail: "\(error)")
        }
        listener.newConnectionHandler = { [weak self] c in self?.accept(c) }
        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<NWListener, Error>) in
            let once = OnceFlag()
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if once.fire() { cont.resume(returning: listener) }
                case .failed(let e), .waiting(let e):
                    guard once.fire() else { return }
                    listener.stateUpdateHandler = nil
                    listener.cancel()
                    cont.resume(throwing: MCPHTTPServerError.bindFailed(port: port, detail: "\(e)"))
                case .cancelled:
                    if once.fire() { cont.resume(throwing: MCPHTTPServerError.bindFailed(port: port, detail: "cancelled")) }
                default: break
                }
            }
            listener.start(queue: queue)
        }
    }

    // MARK: - Connections (all on `queue`)

    private func accept(_ nw: NWConnection) {
        guard connections.count < Self.maxConnections, let port = boundPort else { nw.cancel(); return }
        let c = HTTPConnection(nw, port: port, queue: queue, dispatcher: dispatcher, log: log)
        let id = ObjectIdentifier(c)
        connections[id] = c
        c.onClose = { [weak self] in self?.connections[id] = nil }
        c.start()
    }
}

/// True the first time only. Thread-safe.
private final class OnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var fired = false
    func fire() -> Bool { lock.withLock { if fired { return false }; fired = true; return true } }
}

// MARK: - Request checks (pure, tested directly)

enum MCPHTTPCheck {
    /// The `Origin` header is absent or names a localhost origin (any port, http or https).
    static func originAllowed(_ origin: String?) -> Bool {
        guard let origin else { return true }
        guard let url = URL(string: origin), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host?.lowercased() else { return false }
        return ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host)
    }

    /// The `Host` header names a loopback host with exactly this server's port.
    static func hostAllowed(_ host: String?, port: UInt16) -> Bool {
        guard let host = host?.trimmingCharacters(in: .whitespaces).lowercased(), !host.isEmpty else { return false }
        let name: Substring, portText: Substring
        if host.hasPrefix("[") {
            guard let close = host.firstIndex(of: "]") else { return false }
            name = host[...close]
            let rest = host[host.index(after: close)...]
            guard rest.hasPrefix(":") else { return false }
            portText = rest.dropFirst()
        } else {
            let parts = host.split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count == 2 else { return false }
            name = parts[0]; portText = parts[1]
        }
        return ["localhost", "127.0.0.1", "[::1]"].contains(String(name)) && UInt16(portText) == port
    }
}

// MARK: - One connection

/// HTTP/1.1 on one TCP connection: requests one at a time, keep-alive unless asked to close.
private final class HTTPConnection: @unchecked Sendable {
    private let nw: NWConnection
    private let port: UInt16
    private let queue: DispatchQueue
    private let dispatcher: MCPDispatcher
    private let log: @Sendable (String) -> Void
    private var buffer = Data()
    private var busy = false
    private var receiving = false
    private var closed = false
    private var idle: DispatchWorkItem?
    var onClose: (() -> Void)?

    init(_ nw: NWConnection, port: UInt16, queue: DispatchQueue, dispatcher: MCPDispatcher, log: @escaping @Sendable (String) -> Void) {
        self.nw = nw; self.port = port; self.queue = queue; self.dispatcher = dispatcher; self.log = log
    }

    func start() {
        nw.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled: self?.close()
            default: break
            }
        }
        nw.start(queue: queue)
        armIdle()
        receive()
    }

    func close() {
        guard !closed else { return }
        closed = true
        idle?.cancel()
        nw.cancel()
        onClose?()
        onClose = nil
    }

    private func armIdle() {
        idle?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self, !self.busy else { return }
            self.close()
        }
        idle = item
        queue.asyncAfter(deadline: .now() + MCPHTTPServer.idleTimeout, execute: item)
    }

    private func receive() {
        guard !closed, !receiving else { return }
        receiving = true
        nw.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self, !self.closed else { return }
            self.receiving = false
            if let data, !data.isEmpty { self.buffer.append(data) }
            if error != nil { self.close(); return }
            self.process()
            if isComplete {
                // The client sent all it will; answer what is complete (process did), then close once idle.
                if !self.busy { self.close() }
                return
            }
            if !self.busy { self.receive() }
        }
    }

    private struct Request {
        var method: String
        var path: String
        var version: String
        var headers: [String: String]
        var body: Data
    }

    /// Parses one request from the buffer if it is complete and handles it.
    private func process() {
        guard !busy, !closed else { return }
        let separator = Data("\r\n\r\n".utf8)
        guard let end = buffer.range(of: separator) else {
            if buffer.count > MCPHTTPServer.maxHeaderBytes { respond(431, error: "Request header fields too large", close: true) }
            return
        }
        if end.lowerBound > MCPHTTPServer.maxHeaderBytes { respond(431, error: "Request header fields too large", close: true); return }
        guard let head = String(data: buffer[buffer.startIndex..<end.lowerBound], encoding: .utf8) else {
            respond(400, error: "Bad request", close: true); return
        }
        var lines = head.components(separatedBy: "\r\n")
        let requestLine = lines.removeFirst().split(separator: " ", omittingEmptySubsequences: false)
        guard requestLine.count == 3, requestLine[2].hasPrefix("HTTP/1.") else { respond(400, error: "Bad request line", close: true); return }
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":"), colon != line.startIndex,
                  !line[..<colon].contains(where: { $0 == " " || $0 == "\t" }) else { respond(400, error: "Bad header", close: true); return }
            let name = line[..<colon].lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if let old = headers[name] {
                // Repeated framing or identity headers are refused; other repeats are joined as HTTP allows.
                if ["content-length", "host", "origin", "transfer-encoding"].contains(name) {
                    if old != value || name != "content-length" { respond(400, error: "Repeated \(name) header", close: true); return }
                } else { headers[name] = old + ", " + value }
            } else { headers[name] = value }
        }
        if headers["transfer-encoding"] != nil { respond(501, error: "Transfer-Encoding is not supported; send Content-Length", close: true); return }
        var length = 0
        if let cl = headers["content-length"] {
            guard let n = Int(cl), n >= 0, cl.allSatisfy(\.isNumber) else { respond(400, error: "Bad Content-Length", close: true); return }
            length = n
        }
        if length > MCPHTTPServer.maxBodyBytes { respond(413, error: "Body larger than \(MCPHTTPServer.maxBodyBytes) bytes", close: true); return }
        let bodyStart = end.upperBound
        guard buffer.count - (bodyStart - buffer.startIndex) >= length else { return }  // wait for the rest
        let body = buffer[bodyStart..<(bodyStart + length)]
        buffer = Data(buffer[(bodyStart + length)...])
        let version = String(requestLine[2])
        let connectionHeader = headers["connection"]?.lowercased() ?? ""
        let keepAlive = version == "HTTP/1.1" ? !connectionHeader.contains("close") : connectionHeader.contains("keep-alive")
        let request = Request(method: String(requestLine[0]), path: String(requestLine[1]), version: version, headers: headers, body: Data(body))
        handle(request, keepAlive: keepAlive, hasLength: headers["content-length"] != nil)
    }

    private func handle(_ r: Request, keepAlive: Bool, hasLength: Bool) {
        armIdle()
        // Browser protections first, whatever the path or method.
        guard MCPHTTPCheck.originAllowed(r.headers["origin"]) else { respond(403, error: "Forbidden origin", close: true); return }
        guard MCPHTTPCheck.hostAllowed(r.headers["host"], port: port) else { respond(403, error: "Forbidden host", close: true); return }
        let path = r.path.split(separator: "?", maxSplits: 1).first.map(String.init) ?? r.path
        guard path == MCPHTTPServer.endpointPath else { respond(404, error: "Not found; the MCP endpoint is \(MCPHTTPServer.endpointPath)", close: !keepAlive); return }
        guard r.method == "POST" else {
            respond(405, error: "Method not allowed; use POST", extra: ["Allow": "POST"], close: !keepAlive); return
        }
        guard hasLength else { respond(411, error: "Content-Length required", close: true); return }
        if let type = r.headers["content-type"], !type.lowercased().hasPrefix("application/json") {
            respond(415, error: "Content-Type must be application/json", close: !keepAlive); return
        }
        busy = true
        let dispatcher = self.dispatcher
        let headers = r.headers
        let body = r.body
        Task {
            let reply = await dispatcher.handle(body: body, headers: headers)
            self.queue.async {
                self.busy = false
                if let data = reply.data {
                    self.send(status: reply.httpStatus, body: data, type: "application/json", extra: [:], close: !keepAlive)
                } else {
                    self.send(status: reply.httpStatus, body: Data(), type: nil, extra: [:], close: !keepAlive)
                }
            }
        }
    }

    /// An error answer with a JSON-RPC error body that has no id.
    private func respond(_ status: Int, error message: String, extra: [String: String] = [:], close: Bool) {
        let body = (try? JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "error": ["code": -32600, "message": message]] as [String: Any],
                                                options: [.sortedKeys])) ?? Data()
        if close { buffer = Data() }
        send(status: status, body: body, type: "application/json", extra: extra, close: close)
    }

    private func send(status: Int, body: Data, type: String?, extra: [String: String], close: Bool) {
        guard !closed else { return }
        var head = "HTTP/1.1 \(status) \(Self.reason(status))\r\n"
        if let type { head += "Content-Type: \(type)\r\n" }
        head += "Content-Length: \(body.count)\r\n"
        head += "Cache-Control: no-store\r\n"
        for (k, v) in extra.sorted(by: { $0.key < $1.key }) { head += "\(k): \(v)\r\n" }
        head += close ? "Connection: close\r\n" : "Connection: keep-alive\r\n"
        head += "\r\n"
        var out = Data(head.utf8)
        out.append(body)
        nw.send(content: out, completion: .contentProcessed { [weak self] _ in
            guard let self else { return }
            if close { self.close(); return }
            self.armIdle()
            // A request may already be waiting in the buffer (pipelining), else read on.
            self.process()
            if !self.busy { self.receive() }
        })
    }

    private static func reason(_ status: Int) -> String {
        switch status {
        case 200: return "OK"
        case 202: return "Accepted"
        case 400: return "Bad Request"
        case 403: return "Forbidden"
        case 404: return "Not Found"
        case 405: return "Method Not Allowed"
        case 411: return "Length Required"
        case 413: return "Content Too Large"
        case 415: return "Unsupported Media Type"
        case 431: return "Request Header Fields Too Large"
        case 500: return "Internal Server Error"
        case 501: return "Not Implemented"
        default: return "Status"
        }
    }
}
