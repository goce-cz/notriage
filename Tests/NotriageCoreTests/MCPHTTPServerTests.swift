import Foundation
import Network
import Testing
@testable import NotriageCore

// The real listener on an ephemeral loopback port, spoken to with URLSession and with raw bytes.

private func startServer() async throws -> (MCPHTTPServer, URL, UInt16) {
    let server = MCPHTTPServer(port: 0, inbox: MCPMemoryInbox.demo())
    try await server.start()
    let port = try #require(server.port)
    return (server, try #require(server.url), port)
}

private let session: URLSession = {
    let c = URLSessionConfiguration.ephemeral
    c.timeoutIntervalForRequest = 10
    return URLSession(configuration: c)
}()

private func post(_ url: URL, _ message: Any, headers: [String: String] = [:]) async throws -> (Int, [String: Any]?, HTTPURLResponse) {
    var req = URLRequest(url: url)
    req.httpMethod = "POST"
    req.httpBody = try JSONSerialization.data(withJSONObject: message)
    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
    req.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
    for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
    let (data, response) = try await session.data(for: req)
    let http = response as! HTTPURLResponse
    return (http.statusCode, (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], http)
}

private func toolText(_ m: [String: Any]?) -> String {
    (((m?["result"] as? [String: Any])?["content"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
}

/// Sends raw bytes on a fresh TCP connection and returns what comes back until the server closes or 3 s pass.
private func raw(_ port: UInt16, _ bytes: Data) async -> String {
    await withCheckedContinuation { (cont: CheckedContinuation<String, Never>) in
        let c = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
        let q = DispatchQueue(label: "raw")
        var received = Data()
        var finished = false
        func finish() { guard !finished else { return }; finished = true; c.cancel(); cont.resume(returning: String(decoding: received, as: UTF8.self)) }
        func read() {
            c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, done, error in
                q.async {
                    if let data { received.append(data) }
                    if done || error != nil { finish() } else { read() }
                }
            }
        }
        c.stateUpdateHandler = { state in
            if case .ready = state {
                c.send(content: bytes, completion: .contentProcessed { _ in })
                read()
            }
            if case .failed = state { q.async { finish() } }
        }
        c.start(queue: q)
        q.asyncAfter(deadline: .now() + 3) { finish() }
    }
}

@Test func mcpHTTPRoundTrip() async throws {
    let (server, url, _) = try await startServer()
    defer { server.stop() }
    #expect(url.absoluteString.hasPrefix("http://127.0.0.1:") && url.path == "/mcp")

    let (s1, m1, h1) = try await post(url, ["jsonrpc": "2.0", "id": 1, "method": "initialize",
                                            "params": ["protocolVersion": "2025-11-25", "capabilities": [String: Any](), "clientInfo": ["name": "t", "version": "1"]]])
    #expect(s1 == 200)
    #expect(h1.value(forHTTPHeaderField: "Content-Type") == "application/json")
    #expect(h1.value(forHTTPHeaderField: "Mcp-Session-Id") == nil)
    #expect((m1?["result"] as? [String: Any])?["protocolVersion"] as? String == "2025-11-25")

    var req = URLRequest(url: url)
    req.httpMethod = "POST"
    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
    req.httpBody = Data(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#.utf8)
    let (data, response) = try await session.data(for: req)
    #expect((response as? HTTPURLResponse)?.statusCode == 202 && data.isEmpty)

    let (_, list, _) = try await post(url, ["jsonrpc": "2.0", "id": 2, "method": "tools/list"])
    #expect(((list?["result"] as? [String: Any])?["tools"] as? [[String: Any]])?.count == 5)

    // Modern request with the required headers.
    let meta: [String: Any] = ["io.modelcontextprotocol/protocolVersion": "2026-07-28", "io.modelcontextprotocol/clientCapabilities": [String: Any]()]
    let (s3, m3, _) = try await post(url, ["jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": ["name": "list_inbox", "arguments": [String: Any](), "_meta": meta]],
                                     headers: ["MCP-Protocol-Version": "2026-07-28", "Mcp-Method": "tools/call", "Mcp-Name": "list_inbox"])
    #expect(s3 == 200)
    #expect(toolText(m3).hasPrefix("5 entries."))

    let (_, entry, _) = try await post(url, ["jsonrpc": "2.0", "id": 4, "method": "tools/call", "params": ["name": "get_entry", "arguments": ["key": "acme/api#412"]]])
    #expect(toolText(entry).contains("dana comment"))
    let (_, done, _) = try await post(url, ["jsonrpc": "2.0", "id": 5, "method": "tools/call", "params": ["name": "mark_done", "arguments": ["keys": ["acme/api#412"]]]])
    #expect(toolText(done).hasPrefix("Marked done"))
    let (_, snoozed, _) = try await post(url, ["jsonrpc": "2.0", "id": 6, "method": "tools/call",
                                               "params": ["name": "snooze", "arguments": ["keys": ["acme/web#88"], "until": "2099-01-01T00:00:00Z"]]])
    #expect(toolText(snoozed).hasPrefix("Snoozed"))
    let (_, after, _) = try await post(url, ["jsonrpc": "2.0", "id": 7, "method": "tools/call", "params": ["name": "list_inbox"]])
    #expect(toolText(after).hasPrefix("3 entries."))
    let (_, undo, _) = try await post(url, ["jsonrpc": "2.0", "id": 8, "method": "tools/call", "params": ["name": "undo"]])
    #expect(toolText(undo).hasPrefix("Undid snooze"))

    let (s9, m9, _) = try await post(url, ["jsonrpc": "2.0", "id": 9, "method": "tools/call", "params": ["name": "drop_tables"]])
    #expect(s9 == 200 && (m9?["error"] as? [String: Any])?["code"] as? Int == -32602)
}

@Test func mcpHTTPRejects() async throws {
    let (server, url, port) = try await startServer()
    defer { server.stop() }
    let ping: [String: Any] = ["jsonrpc": "2.0", "id": 1, "method": "ping"]

    // Origin: only localhost origins.
    let (bad, _, _) = try await post(url, ping, headers: ["Origin": "https://evil.example"])
    #expect(bad == 403)
    let (nullOrigin, _, _) = try await post(url, ping, headers: ["Origin": "null"])
    #expect(nullOrigin == 403)
    let (local, _, _) = try await post(url, ping, headers: ["Origin": "http://localhost:5173"])
    #expect(local == 200)

    // GET and DELETE: 405.
    for method in ["GET", "DELETE"] {
        var req = URLRequest(url: url)
        req.httpMethod = method
        let (_, r) = try await session.data(for: req)
        #expect((r as? HTTPURLResponse)?.statusCode == 405)
        #expect((r as? HTTPURLResponse)?.value(forHTTPHeaderField: "Allow") == "POST")
    }
    // Another path: 404.
    var other = URLRequest(url: url.deletingLastPathComponent().appendingPathComponent("other"))
    other.httpMethod = "POST"
    other.httpBody = Data("{}".utf8)
    #expect(((try await session.data(for: other)).1 as? HTTPURLResponse)?.statusCode == 404)

    // Malformed JSON: 400 with a parse error.
    var malformed = URLRequest(url: url)
    malformed.httpMethod = "POST"
    malformed.setValue("application/json", forHTTPHeaderField: "Content-Type")
    malformed.httpBody = Data("{oops".utf8)
    let (md, mr) = try await session.data(for: malformed)
    #expect((mr as? HTTPURLResponse)?.statusCode == 400)
    #expect(((try? JSONSerialization.jsonObject(with: md)) as? [String: Any]).flatMap { $0["error"] as? [String: Any] }?["code"] as? Int == -32700)

    // Wrong Host (DNS rebinding) and a Host with another port.
    let body = #"{"jsonrpc":"2.0","id":1,"method":"ping"}"#
    func request(host: String) -> Data {
        Data("POST /mcp HTTP/1.1\r\nHost: \(host)\r\nContent-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)".utf8)
    }
    #expect(await raw(port, request(host: "evil.example:\(port)")).hasPrefix("HTTP/1.1 403"))
    #expect(await raw(port, request(host: "localhost:\(port &+ 1)")).hasPrefix("HTTP/1.1 403"))
    #expect(await raw(port, request(host: "127.0.0.1")).hasPrefix("HTTP/1.1 403"))
    let ok = await raw(port, request(host: "localhost:\(port)"))
    #expect(ok.hasPrefix("HTTP/1.1 200") && ok.contains(#""result":{}"#))
    let missingHost = "POST /mcp HTTP/1.1\r\nContent-Length: 2\r\n\r\n{}"
    #expect(await raw(port, Data(missingHost.utf8)).hasPrefix("HTTP/1.1 403"))

    // Oversized body, announced: 413 without reading it.
    let big = "POST /mcp HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\nContent-Type: application/json\r\nContent-Length: \(MCPHTTPServer.maxBodyBytes + 1)\r\n\r\n"
    #expect(await raw(port, Data(big.utf8)).hasPrefix("HTTP/1.1 413"))
    // Oversized body through URLSession as well.
    var huge = URLRequest(url: url)
    huge.httpMethod = "POST"
    huge.setValue("application/json", forHTTPHeaderField: "Content-Type")
    huge.httpBody = Data(repeating: 0x20, count: MCPHTTPServer.maxBodyBytes + 10)
    if let (_, r) = try? await session.data(for: huge) { #expect((r as? HTTPURLResponse)?.statusCode == 413) }

    // Garbage, chunked, missing length, oversized header: an error status, and the server keeps working.
    #expect(await raw(port, Data("NONSENSE\r\n\r\n".utf8)).hasPrefix("HTTP/1.1 400"))
    #expect(await raw(port, Data((0..<40_000).map { _ in UInt8.random(in: 0...255) })).hasPrefix("HTTP/1.1 4"))
    let chunked = "POST /mcp HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\nTransfer-Encoding: chunked\r\n\r\n2\r\n{}\r\n0\r\n\r\n"
    #expect(await raw(port, Data(chunked.utf8)).hasPrefix("HTTP/1.1 501"))
    let noLength = "POST /mcp HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\nConnection: close\r\n\r\n"
    #expect(await raw(port, Data(noLength.utf8)).hasPrefix("HTTP/1.1 411"))
    let badLength = "POST /mcp HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\nContent-Length: -5\r\n\r\n"
    #expect(await raw(port, Data(badLength.utf8)).hasPrefix("HTTP/1.1 400"))
    let wrongType = "POST /mcp HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\nContent-Type: text/plain\r\nContent-Length: 2\r\nConnection: close\r\n\r\n{}"
    #expect(await raw(port, Data(wrongType.utf8)).hasPrefix("HTTP/1.1 415"))
    let (alive, _, _) = try await post(url, ping)
    #expect(alive == 200)
}

@Test func mcpHTTPKeepAliveAndPipelining() async throws {
    let (server, _, port) = try await startServer()
    defer { server.stop() }
    let body = #"{"jsonrpc":"2.0","id":1,"method":"ping"}"#
    let one = "POST /mcp HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\nContent-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)"
    let last = one.replacingOccurrences(of: "\r\n\r\n", with: "\r\nConnection: close\r\n\r\n")
    let answer = await raw(port, Data((one + one + last).utf8))
    #expect(answer.components(separatedBy: "HTTP/1.1 200 OK").count == 4)
}

@Test func mcpHTTPBindFailureAndStop() async throws {
    let (server, _, port) = try await startServer()
    let second = MCPHTTPServer(port: port, inbox: MCPMemoryInbox.demo())
    await #expect(throws: MCPHTTPServerError.self) { try await second.start() }
    #expect(second.port == nil)
    server.stop()
    #expect(server.port == nil)
    // The port is free again once stopped.
    try await Task.sleep(nanoseconds: 200_000_000)
    let third = MCPHTTPServer(port: port, inbox: MCPMemoryInbox.demo())
    try await third.start()
    #expect(third.port == port)
    third.stop()
}

@Test func mcpHTTPChecks() {
    #expect(MCPHTTPCheck.originAllowed(nil))
    for o in ["http://localhost", "http://localhost:3000", "https://127.0.0.1:8443", "http://[::1]:1234"] { #expect(MCPHTTPCheck.originAllowed(o), "\(o)") }
    for o in ["null", "https://evil.example", "http://localhost.evil.example", "file://", "chrome-extension://abc", ""] { #expect(!MCPHTTPCheck.originAllowed(o), "\(o)") }
    for h in ["127.0.0.1:47613", "localhost:47613", "LOCALHOST:47613", "[::1]:47613"] { #expect(MCPHTTPCheck.hostAllowed(h, port: 47613), "\(h)") }
    for h in [nil, "", "127.0.0.1", "127.0.0.1:1", "evil.example:47613", "127.0.0.1.nip.io:47613", "[::1]", "::1:47613", "localhost:47613:1"] {
        #expect(!MCPHTTPCheck.hostAllowed(h, port: 47613), "\(h ?? "nil")")
    }
}
