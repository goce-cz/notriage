import Foundation
import NotriageCore

// Usage: notriage [--snapshot file.json] [--save file.json] [--json]
//   --snapshot  read a saved snapshot instead of calling GitHub
//   --save      write the fetched snapshot to a file
//   --json      print the tabs as JSON instead of text
var args = Array(CommandLine.arguments.dropFirst())
func option(_ name: String) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    let v = args[i + 1]; args.removeSubrange(i...i + 1); return v
}
func flag(_ name: String) -> Bool {
    guard let i = args.firstIndex(of: name) else { return false }
    args.remove(at: i); return true
}

do {
    let snapshotPath = option("--snapshot"), savePath = option("--save"), asJSON = flag("--json")
    let snapshot: Snapshot
    if let snapshotPath {
        snapshot = try JSONDecoder.triage.decode(Snapshot.self, from: Data(contentsOf: URL(fileURLWithPath: snapshotPath)))
    } else {
        snapshot = try fetchSnapshot()
    }
    if let savePath { try JSONEncoder.triage.encode(snapshot).write(to: URL(fileURLWithPath: savePath)) }
    let tabs = triage(snapshot)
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
