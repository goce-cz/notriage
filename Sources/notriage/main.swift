import Foundation
import NotriageCore

// Usage: notriage [--snapshot file.json] [--save file.json] [--json]
//        notriage --cost [--syncs N] [--save file.json]
//   --snapshot  read a saved snapshot instead of calling GitHub (Reviewed stays empty: it needs the timelines)
//   --save      write the fetched snapshot to a file
//   --json      print the tabs as JSON instead of text
//   --cost      run what one app sync runs (the snapshot, then the timelines of the entries in tabs) and print
//               the GraphQL points each part used and the allowance left; --syncs N runs N syncs in a row with
//               the timeline cache kept between them, as the app does
//        notriage mcp --demo [--port N]
//   mcp --demo  serve the MCP endpoint (http://127.0.0.1:N/mcp) in the foreground over a small made-up inbox, to try
//               an agent's connection without the app; the real inbox is served by the running app
var args = Array(CommandLine.arguments.dropFirst())
func option(_ name: String) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    let v = args[i + 1]; args.removeSubrange(i...i + 1); return v
}
func flag(_ name: String) -> Bool {
    guard let i = args.firstIndex(of: name) else { return false }
    args.remove(at: i); return true
}

/// `--cost`: one or more syncs with the GraphQL points they used.
func runCost(syncs: Int, savePath: String?) throws {
    let meter = GitHubCostMeter.shared
    let cache = TimelineCache()
    let resets = DateFormatter(); resets.dateFormat = "HH:mm:ss"
    for sync in 1...max(syncs, 1) {
        let (snapshot, snapshotCost, snapshotRequests) = try meter.measure { try fetchSnapshot() }
        if sync == 1, let savePath { try JSONEncoder.triage.encode(snapshot).write(to: URL(fileURLWithPath: savePath)) }
        let requests = timelineRequests(for: snapshot, shown: timelineKeys(for: snapshot))
        let stale = cache.stale(requests, viewer: snapshot.viewer)
        let (_, timelineCost, timelineRequests) = try meter.measure {
            try cache.timelines(for: requests, viewer: snapshot.viewer) {
            try fetchTimelines($0, viewer: snapshot.viewer, reviewCounts: timelineReviewCounts(snapshot))
        }
        }
        print("sync \(sync): \(snapshot.items.count) items, \(requests.count) entries in tabs or possibly in Reviewed")
        print("  snapshot:  \(snapshotCost) points in \(snapshotRequests) GraphQL requests")
        print("  timelines: \(timelineCost) points in \(timelineRequests) GraphQL requests (\(stale.count) of \(requests.count) fetched, the rest cached)")
        print("  total:     \(snapshotCost + timelineCost) points")
        if let last = meter.last {
            print("  remaining: \(last.remaining) points, window resets at \(resets.string(from: last.resetAt))")
        }
    }
}

/// `mcp --demo [--port N]`: the HTTP MCP server over the demo inbox, until interrupted.
func runMCPDemo() -> Never {
    func fail(_ text: String) -> Never { FileHandle.standardError.write(Data("notriage: \(text)\n".utf8)); exit(2) }
    var rest = Array(args.dropFirst())
    guard let demo = rest.firstIndex(of: "--demo") else {
        fail("the MCP server runs inside the Notriage app; `notriage mcp --demo [--port N]` serves a made-up inbox for trying a connection")
    }
    rest.remove(at: demo)
    var port = MCPHTTPServer.defaultPort
    if let i = rest.firstIndex(of: "--port") {
        guard i + 1 < rest.count, let p = UInt16(rest[i + 1]) else { fail("--port wants a number from 0 to 65535") }
        port = p
        rest.removeSubrange(i...i + 1)
    }
    if !rest.isEmpty { fail("unknown arguments: \(rest.joined(separator: " "))") }
    let log: @Sendable (String) -> Void = { FileHandle.standardError.write(Data("\($0)\n".utf8)) }
    let server = MCPHTTPServer(port: port, inbox: MCPMemoryInbox.demo(), log: log)
    Task {
        do {
            try await server.start()
            log("Serving a made-up demo inbox (changes are kept in memory only). Ctrl+C stops.")
        } catch {
            fail("\(error)")
        }
    }
    signal(SIGINT, SIG_IGN)
    let stop = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
    stop.setEventHandler { server.stop(); exit(0) }
    stop.resume()
    dispatchMain()
}

if args.first == "mcp" { runMCPDemo() }

do {
    // --timeline owner/repo#N [--reviews K]: the events the app would show for one pull request, without their text.
    if let target = option("--timeline") {
        let parts = target.split(separator: "#")
        guard parts.count == 2, let number = Int(parts[1]) else { throw GitHubError.badResponse(command: "--timeline", detail: "wants owner/repo#number") }
        let ref = TimelineRef(repo: String(parts[0]), number: number, isPullRequest: true)
        let counts = option("--reviews").flatMap(Int.init).map { [ref.key: $0] } ?? [:]
        let events = try fetchTimelines([ref], viewer: "", reviewCounts: counts)[ref.key]
        guard let events else { print("no timeline returned"); exit(1) }
        for e in events { print("\(ISO8601DateFormatter().string(from: e.at))  \(e.kind)  \(e.actor)  \(e.body?.count ?? 0) chars"
            + (e.place.map { "  \($0)" } ?? "") + (e.thread.map { " in a thread by \($0.startedBy)" } ?? "") + (e.isBot == true ? "  bot" : "")) }
        print("\(events.count) events")
        exit(0)
    }
    if flag("--cost") {
        let syncs = option("--syncs").flatMap(Int.init) ?? 1
        try runCost(syncs: syncs, savePath: option("--save"))
        exit(0)
    }
    let snapshotPath = option("--snapshot"), savePath = option("--save"), asJSON = flag("--json")
    let snapshot: Snapshot
    var timelines: [String: [TimelineEvent]] = [:]
    if let snapshotPath {
        snapshot = try JSONDecoder.triage.decode(Snapshot.self, from: Data(contentsOf: URL(fileURLWithPath: snapshotPath)))
    } else {
        snapshot = try fetchSnapshot()
        // Only the timeline tells what belongs in Reviewed.
        let maybe = timelineKeys(for: snapshot).subtracting(triage(snapshot).values.flatMap { $0.map(\.key) })
        timelines = try fetchTimelines(timelineRequests(for: snapshot, shown: maybe).map(\.ref), viewer: snapshot.viewer,
                                       reviewCounts: timelineReviewCounts(snapshot))
    }
    if let savePath { try JSONEncoder.triage.encode(snapshot).write(to: URL(fileURLWithPath: savePath)) }
    let tabs = triage(snapshot, timelines: timelines)
    if asJSON {
        let out = Dictionary(uniqueKeysWithValues: tabs.map { ($0.key.rawValue, $0.value) })
        print(String(decoding: try JSONEncoder.triage.encode(out), as: UTF8.self))
    } else {
        let ages = RelativeDateTimeFormatter(); ages.unitsStyle = .abbreviated
        print("Signed in as \(snapshot.viewer) · \(snapshot.items.count) open items fetched\n")
        for tab in Tab.allCases {
            let entries = tabs[tab] ?? []
            print("\(tab.title) (\(entries.count))")
            for e in entries {
                let dot: String = { switch e.tone { case .review: return "●"; case .blocked: return "✖"; case .ready: return "✔"; case .neutral: return "○" } }()
                print("  \(dot) \(e.title)")
                print("    \(e.reason) · \(e.ref) · \(ages.localizedString(for: e.updatedAt, relativeTo: snapshot.fetchedAt))")
            }
            print("")
        }
    }
} catch {
    FileHandle.standardError.write(Data("notriage: \(error)\n".utf8))
    exit(1)
}
