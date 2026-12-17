import AppKit
import SwiftUI
import NotriageCore

/// `--render-settings <file.png> [--section <name>] [--dark|--light] [--window] [--load-error] [--changed] [--codex] [--settings <path>]`
///
/// Draws settings panes offscreen to PNGs (2x), with in-memory settings (no file is read or written) and the demo clock
/// (today 13:10), so the look can be checked without a screen. The real views are drawn: each pane's grouped Form is
/// hosted in an offscreen window and captured with `cacheDisplay`, which (unlike ImageRenderer) draws AppKit-backed
/// controls and scroll containers. The pane is laid out tall and the empty space below its content is cropped off.
///
/// - `--section <name>`: one pane (reviews, prs, assigned, snooze, general, ai, agents; `--agents-off`: Address off) to `<file.png>`. Without it every pane is
///   drawn, to `<file>-<pane>.png`.
/// - `--window`: the whole window (sidebar and pane) at its default size instead of the pane alone.
/// - `--load-error`: with the "could not be read" notice. `--changed`: non-default values (dependent controls
///   disabled, a custom refresh interval, a passed and a duplicate snooze option, an AI provider, own activity hidden).
/// - Agents pane, MCP server: listening with one agent change by default; `--mcp-in-use`: the port is taken; `--mcp-off`: off.
/// - `--settings <path>`: read that settings file instead (read only), e.g. to show the file path line or a real load error.
/// - The General pane's shortcut field: `--recording` draws it recording; `--hotkey-rejected` adds the line for a refused
///   key press; `--hotkey-failed` registers through a fake that refuses (the "another app" line); `--hotkey-none` stores
///   no shortcut. Nothing global is ever registered by a render.
@MainActor
enum SettingsRenderer {
    static let paneWidth: CGFloat = 560

    static func run(_ args: [String]) -> Int32 {
        func value(_ name: String) -> String? {
            guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
            return args[i + 1]
        }
        guard let out = value("--render-settings") else {
            FileHandle.standardError.write(Data("usage: --render-settings <file.png> [--section name] [--dark|--light] [--window] [--load-error] [--changed] [--recording] [--hotkey-rejected] [--hotkey-failed] [--hotkey-none]\n".utf8))
            return 2
        }
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)

        var settings = Settings()
        if args.contains("--changed") {
            settings.rules.teamHideWhenPickedUp = false
            settings.rules.mineShowReadyToMerge = false
            settings.sync.intervalSeconds = 45
            settings.snooze.presets = [.init(dayOffset: 0, hour: 9), .init(dayOffset: 0, hour: 16, minute: 30),
                                       .init(dayOffset: 1, hour: 9), .init(dayOffset: 1, hour: 9), .init(dayOffset: 5, hour: 14, minute: 15)]
            settings.snooze.workingDaysOnly = false
            settings.ai.provider = .claudeCLI
            settings.ai.model = "sonnet"
            settings.timeline.ownActivity = .hidden
            settings.timeline.eventOrder = .oldestFirst
            settings.agents.codexEnabled = false
            settings.agents.fullTextSearch = true
            settings.agents.prompt = "Triage the following notification(s) and suggest actions.\nKeep it short; propose a fix when CI fails."
            settings.agents.terminalApp = "com.googlecode.iterm2"
            settings.agents.folders = [.init(repo: "acme/web", path: "/Users/you/code/acme/web"),
                                       .init(repo: "acme/api", path: "/Users/you/code/acme/api")]
        }
        if args.contains("--agents-off") { settings.agents.addressEnabled = false }
        // --settings <path>: read that file (never written: rendering changes nothing), to show the path line or its notice.
        // --codex: the Codex provider, with a fixed model list (as `codex debug models` gives it) and one picked.
        if args.contains("--codex") {
            settings.ai.provider = .codexCLI
            settings.ai.model = "gpt-6-luna"
        }
        if args.contains("--hotkey-none") { settings.shortcuts.togglePanel = nil }
        let controller = value("--settings").map { SettingsController(store: SettingsStore(url: URL(fileURLWithPath: $0))) }
            ?? SettingsController(inMemory: settings)
        // Renders never run a CLI: a fixed Codex list.
        controller.models = ModelLists(codex: [AIModelChoice(value: "gpt-6.3-astra", name: "GPT-6.3-Astra"),
                                               AIModelChoice(value: "gpt-6-luna", name: "GPT-6-Luna")])
        // Agents pane: fixed answers, nothing is looked up or shown (Claude installed, Codex not; Terminal and iTerm).
        controller.agentInstalled = { $0 == .claude }
        controller.terminalApps = [("com.apple.Terminal", "Terminal"), ("com.googlecode.iterm2", "iTerm")]
        controller.chooseFolder = { _ in nil }
        controller.hotKey = HotKeyController(registrar: InertHotKeyRegistrar(fails: args.contains("--hotkey-failed")))
        controller.hotKey.apply(controller.settings.shortcuts.togglePanel)
        controller.previewRecording = args.contains("--recording") || args.contains("--hotkey-rejected")
        if args.contains("--hotkey-rejected") { controller.previewRejection = KeyShortcut.Problem.needsModifier.message }
        // Agents pane, MCP server: listening on the default port with one change by an agent, unless
        // --mcp-in-use (the port is taken) or --mcp-off (switched off). Nothing is bound by a render.
        if args.contains("--mcp-off") { controller.update { $0.mcp.enabled = false } }
        let mcpPort = controller.settings.mcp.effectivePort
        controller.mcpStatus = args.contains("--mcp-in-use") ? .portInUse(port: mcpPort)
            : controller.settings.mcp.enabled ? .listening(port: mcpPort) : .off
        if !args.contains("--mcp-off") {
            let change = PanelModel.AgentChange(action: .done, count: 3, at: DemoData.at(0, "12:02"))
            controller.mcpLastChange = { change }
        }
        controller.pasteboard = RecordingPasteboard()
        if args.contains("--load-error") {
            controller.simulateLoadError("rules.hideOthersDrafts should be true or false")
        }
        let dark = !args.contains("--light")
        let now = { DemoData.now }

        let panes: [SettingsPane]
        if let name = value("--section") {
            guard let p = SettingsPane.allCases.first(where: { $0.rawValue == name.lowercased() || $0.title.lowercased() == name.lowercased() }) else {
                FileHandle.standardError.write(Data("unknown section \(name); use one of \(SettingsPane.allCases.map(\.rawValue).joined(separator: ", "))\n".utf8))
                return 2
            }
            panes = [p]
        } else {
            panes = SettingsPane.allCases
        }

        for pane in panes {
            let path = value("--section") != nil ? out : (out as NSString).deletingPathExtension + "-\(pane.rawValue).png"
            let png: Data?
            if args.contains("--window") {
                png = capture(SettingsView(controller: controller, now: now, selection: SettingsSelection(pane)), size: SettingsView.windowSize, dark: dark, crop: false)
            } else {
                png = capture(SettingsPaneView(pane: pane, controller: controller, now: now), size: NSSize(width: paneWidth, height: 1400),
                              dark: dark, crop: true)
            }
            guard let png else {
                FileHandle.standardError.write(Data("rendering \(pane.rawValue) failed\n".utf8))
                return 1
            }
            do { try png.write(to: URL(fileURLWithPath: path)) } catch {
                FileHandle.standardError.write(Data("could not write \(path): \(error)\n".utf8))
                return 1
            }
            print(path)
        }
        return 0
    }

    /// Hosts `view` in an offscreen window of `size` and captures it at 2x. `crop` trims the empty background
    /// below the content (keeping a margin).
    private static func capture<V: View>(_ view: V, size: NSSize, dark: Bool, crop: Bool) -> Data? {
        // Not .fullSizeContentView (as the real window has): offscreen, cacheDisplay then draws nothing.
        let window = ActiveLookingWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.title = SettingsWindowController.title
        window.toolbarStyle = .unified
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let host = NSHostingView(rootView: view)
        window.contentView = host
        window.setContentSize(size)
        host.layoutSubtreeIfNeeded()
        // Let SwiftUI and AppKit finish layout (lists and forms settle over a couple of passes).
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        host.layoutSubtreeIfNeeded()
        host.display()

        // The content view only: the title bar (window frame view) does not draw offscreen.
        let target: NSView = host
        let bounds = target.bounds
        let scale: CGFloat = 2
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(bounds.width * scale), pixelsHigh: Int(bounds.height * scale),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        rep.size = bounds.size
        target.cacheDisplay(in: bounds, to: rep)
        window.close()
        guard crop, let cropped = cropBottom(rep, margin: Int(20 * scale)) else {
            return rep.representation(using: .png, properties: [:])
        }
        return cropped.representation(using: .png, properties: [:])
    }

    /// Cuts the rows at the bottom that are all the colour of the bottom-left pixel, leaving `margin` pixels.
    private static func cropBottom(_ rep: NSBitmapImageRep, margin: Int) -> NSBitmapImageRep? {
        guard let cg = rep.cgImage else { return nil }
        let w = rep.pixelsWide, h = rep.pixelsHigh
        func px(_ x: Int, _ y: Int) -> [Int] {
            guard let c = rep.colorAt(x: x, y: y) else { return [] }
            return [c.redComponent, c.greenComponent, c.blueComponent].map { Int(($0 * 255).rounded()) }
        }
        let bg = px(0, h - 1)
        var last = h - 1
        outer: while last > 0 {
            for x in stride(from: 0, to: w, by: 2) where px(x, last) != bg { break outer }
            last -= 1
        }
        let height = min(h, last + 1 + margin)
        guard height < h, let part = cg.cropping(to: CGRect(x: 0, y: 0, width: w, height: height)) else { return rep }
        let out = NSBitmapImageRep(cgImage: part)
        out.size = NSSize(width: CGFloat(w) / 2, height: CGFloat(height) / 2)
        return out
    }
}

/// Offscreen windows are never key, so controls draw in their inactive look (switches grey, not accent coloured).
/// Claiming to be key and main makes them draw as they do in the front window.
private final class ActiveLookingWindow: NSWindow {
    override var isKeyWindow: Bool { true }
    override var isMainWindow: Bool { true }
}
