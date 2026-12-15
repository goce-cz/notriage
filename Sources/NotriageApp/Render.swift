import AppKit
import SwiftUI
import NotriageCore

/// `--render <file.png> [--live] [--tab <name>] [--dark|--light] [--snoozing N] [--done-pending] [--drag DX] [--select N] [--expand] [--toast <text>] [--delete N] [--done-tab] [--all-done] [--syncing] [--sync-failed]`
/// Renders the panel with demo data (or live data with --live) offscreen to a PNG (2x), so the look can be checked without a screen.
@MainActor
enum Renderer {
    static func run(_ args: [String]) -> Int32 {
        func value(_ name: String) -> String? {
            guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
            return args[i + 1]
        }
        guard let out = value("--render") else {
            FileHandle.standardError.write(Data("usage: --render <file.png> [--tab name] [--dark|--light] [--snoozing N] [--done-pending] [--drag DX] [--select N] [--expand] [--toast text] [--delete N] [--done-tab] [--all-done] [--syncing] [--sync-failed]\n".utf8))
            return 2
        }
        let model: PanelModel
        if args.contains("--live") {
            // Real data and the saved state (read only: rendering writes nothing).
            do {
                let store = try SQLiteStore(path: SQLiteStore.defaultPath())
                model = PanelModel(source: LiveDataSource(), store: store, hide: { applyState($0, snapshot: $1, states: $2, now: $3) },
                                   options: { snoozeOptions(now: $0) })
                model.apply(try LiveDataSource().load())
            } catch {
                FileHandle.standardError.write(Data("live load failed: \(error)\n".utf8))
                return 1
            }
        } else {
            model = DemoData.makeModel()
            // --syncing: before the first load; --sync-failed: the first load failed.
            if args.contains("--sync-failed") {
                model.finishLoad(.failure(LoadFailure(message: "gh: could not reach api.github.com")))
            } else if !args.contains("--syncing") {
                model.apply(DemoData.panelData)
            }
        }
        model.panelDidOpen()
        if let name = value("--tab") {
            let wanted = name.lowercased()
            guard let tab = TriageTab.allCases.first(where: { $0.rawValue == wanted || $0.title.lowercased() == wanted }) else {
                FileHandle.standardError.write(Data("unknown tab \(name); use one of \(TriageTab.allCases.map(\.rawValue).joined(separator: ", "))\n".utf8))
                return 2
            }
            model.selectTab(tab)
        }
        if let n = value("--select").flatMap(Int.init) {
            for _ in 0..<max(0, n - 1) { model.handle(.down) }
        }
        if args.contains("--expand") { model.handle(.space) }
        // --snoozing N: N times Right; a negative N is Left instead (--snoozing -1: done pending). --done-pending: the same as -1.
        if let n = value("--snoozing").flatMap(Int.init) {
            for _ in 0..<abs(n) { model.handle(n < 0 ? .left : .right) }
        }
        if args.contains("--done-pending") { model.handle(.left) }
        // --drag DX: the selected entry mid-drag, the pointer DX points from where it started (negative: left).
        if let dx = value("--drag").flatMap(Double.init), let key = model.ui.selected {
            model.dragBegan(key)
            model.dragChanged(key, translation: CGFloat(dx))
        }
        // --done-tab: Shift+Backspace on the active tab. --all-done: snooze the selected entry to the second option, then
        // Cmd+Shift+Backspace, so the global state with its "Next:" line shows. Both leave their toast up.
        if let n = value("--delete").flatMap(Int.init) {
            for _ in 0..<max(0, n) { model.handle(.delete) }
        }
        if args.contains("--done-tab") { model.handle(.doneTab) }
        if args.contains("--all-done") {
            model.handle(.right); model.handle(.right); model.handle(.enter)
            model.handle(.doneAll)
        }
        if let text = value("--toast") { model.show(text, canUndo: true) }

        let scheme: ColorScheme = args.contains("--light") ? .light : .dark
        let view = PanelView(model: model, scrolls: false)
            .padding(24)
            .background(scheme == .dark ? Color(hex: 0x14171c) : Color(hex: 0xf2f4f7))
            .environment(\.colorScheme, scheme)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        guard let cg = renderer.cgImage else {
            FileHandle.standardError.write(Data("rendering failed\n".utf8))
            return 1
        }
        let rep = NSBitmapImageRep(cgImage: cg)
        guard let png = rep.representation(using: .png, properties: [:]) else { return 1 }
        do { try png.write(to: URL(fileURLWithPath: out)) } catch {
            FileHandle.standardError.write(Data("could not write \(out): \(error)\n".utf8))
            return 1
        }
        print(out)
        return 0
    }
}

extension DemoData {
    /// Demo mode: in-memory state seeded with the demo's earlier dones, the local hide rule and option list, a fixed clock.
    @MainActor static func makeModel() -> PanelModel {
        let store = InMemoryStore()
        for s in states { try? store.put(s) }
        return PanelModel(source: DemoDataSource(), store: store, hide: demoHide, options: { demoSnoozeOptions(now: $0) }, clock: { now })
    }
}
