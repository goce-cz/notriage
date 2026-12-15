import AppKit
import SwiftUI
import NotriageCore

/// Borderless floating panel that can take key focus without activating the app.
/// Key presses are offered to `onKey` first, so Tab, arrows and Esc never reach SwiftUI's focus handling.
final class FloatingPanel: NSPanel {
    var onKey: ((NSEvent) -> Bool)?

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: Metrics.panelWidth, height: 300),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isFloatingPanel = true
        level = .floating
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        hidesOnDeactivate = false
        isMovable = false
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, onKey?(event) == true { return }
        super.sendEvent(event)
    }
}

/// Menu bar item, panel, hotkey and refresh timer.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    static let refreshInterval: TimeInterval = 120

    let model: PanelModel
    private let isDemo: Bool
    private var statusItem: NSStatusItem?
    private let panel = FloatingPanel()
    private var hotKey: HotKey?
    private var timer: Timer?
    private var clickMonitor: Any?
    private var lastClosed = Date.distantPast
    private var contentHeight: CGFloat = 300

    init(demo: Bool) {
        isDemo = demo
        if demo {
            model = DemoData.makeModel()
        } else {
            let store: StateStore
            var storeError: String?
            do { store = try SQLiteStore(path: SQLiteStore.defaultPath()) } catch {
                store = InMemoryStore()
                storeError = "Could not open the state file, snoozes will not be kept: \(error)"
            }
            model = PanelModel(source: LiveDataSource(), store: store,
                               hide: { applyState($0, snapshot: $1, states: $2, now: $3) },
                               options: { snoozeOptions(now: $0) }, storeError: storeError)
        }
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        setUpStatusItem()
        setUpPanel()
        model.onOpenURL = { [weak self] url in
            guard let u = URL(string: url) else { return }
            NSWorkspace.shared.open(u)
            self?.closePanel()
        }
        model.onClose = { [weak self] in self?.closePanel() }
        model.onCountChange = { [weak self] n in self?.updateStatus(count: n) }
        hotKey = HotKey { [weak self] in self?.togglePanel() }
        if hotKey == nil { NSLog("Notriage: could not register the hotkey \(HotKeyConfig.display)") }
        model.refresh()
        if !isDemo {
            timer = Timer.scheduledTimer(withTimeInterval: Self.refreshInterval, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.model.refresh() }
            }
        }
    }

    // MARK: - Menu bar item

    private func setUpStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.imagePosition = .imageLeading
            button.target = self
            button.action = #selector(statusItemClicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.toolTip = "Notriage (\(HotKeyConfig.display))"
        }
        statusItem = item
        updateStatus(count: 0)
    }

    private func updateStatus(count: Int) {
        guard let button = statusItem?.button else { return }
        let image = NSImage(systemSymbolName: count > 0 ? "tray.full" : "tray", accessibilityDescription: "Notriage")
        image?.isTemplate = true
        button.image = image
        button.title = count > 0 ? "\(count)" : ""
    }

    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
            showMenu()
        } else {
            togglePanel()
        }
    }

    private func showMenu() {
        let menu = NSMenu()
        let refresh = NSMenuItem(title: "Refresh", action: #selector(refreshClicked), keyEquivalent: "r")
        refresh.target = self
        menu.addItem(refresh)
        menu.addItem(.separator())
        menu.autoenablesItems = false
        let tabDone = NSMenuItem(title: "Mark Tab Done", action: #selector(markTabDoneClicked), keyEquivalent: "")
        tabDone.target = self
        tabDone.isEnabled = model.totalCount > 0
        menu.addItem(tabDone)
        let allDone = NSMenuItem(title: "Mark Everything Done", action: #selector(markAllDoneClicked), keyEquivalent: "")
        allDone.target = self
        allDone.isEnabled = model.totalCount > 0
        menu.addItem(allDone)
        menu.addItem(.separator())
        let quit = NSMenuItem(title: "Quit Notriage", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quit)
        statusItem?.menu = menu
        statusItem?.button?.performClick(nil)
        statusItem?.menu = nil
    }

    @objc private func refreshClicked() { model.refresh() }
    @objc private func markTabDoneClicked() { model.markDone(allTabs: false) }
    @objc private func markAllDoneClicked() { model.markDone(allTabs: true) }

    // MARK: - Panel

    private func setUpPanel() {
        let root = PanelView(model: model, maxHeight: maxPanelHeight) { [weak self] h in self?.fit(height: h) }
            .frame(maxHeight: .infinity, alignment: .top)
        let host = NSHostingView(rootView: root)
        host.sizingOptions = []
        panel.contentView = host
        panel.delegate = self
        panel.onKey = { [weak self] event in self?.handleKey(event) ?? false }
    }

    private var maxPanelHeight: CGFloat {
        let screen = NSScreen.main?.visibleFrame.height ?? 800
        return min(720, screen - 40)
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags
        guard let action = KeyAction.from(keyCode: event.keyCode, characters: event.charactersIgnoringModifiers,
                                          command: flags.contains(.command), control: flags.contains(.control),
                                          option: flags.contains(.option), shift: flags.contains(.shift)) else {
            if flags.contains(.command), event.charactersIgnoringModifiers == "w" { closePanel(); return true }
            return false
        }
        model.handle(action)
        return true
    }

    func togglePanel() {
        if panel.isVisible { closePanel(); return }
        // A click on the menu bar item right after the panel closed itself (because of that click) must not reopen it.
        if Date().timeIntervalSince(lastClosed) < 0.3 { return }
        openPanel()
    }

    private func openPanel() {
        model.panelDidOpen()
        position(height: contentHeight)
        panel.makeKeyAndOrderFront(nil)
        clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated { self?.closePanel() }
        }
    }

    func closePanel() {
        guard panel.isVisible else { return }
        panel.orderOut(nil)
        lastClosed = Date()
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        clickMonitor = nil
        model.panelDidClose()
    }

    func windowDidResignKey(_ notification: Notification) { closePanel() }

    private func fit(height: CGFloat) {
        guard height > 0, abs(height - contentHeight) > 0.5 else { return }
        contentHeight = height
        if panel.isVisible { position(height: height) }
    }

    /// Under the menu bar item, top edge fixed, kept on screen.
    private func position(height: CGFloat) {
        let width = Metrics.panelWidth
        var anchor: NSRect?
        if let button = statusItem?.button, let window = button.window {
            anchor = window.convertToScreen(button.convert(button.bounds, to: nil))
        }
        let screen = NSScreen.screens.first { s in anchor.map { s.frame.intersects($0) } ?? false } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let top = visible.maxY - 6
        var x = (anchor?.midX ?? visible.midX) - width / 2
        x = min(max(x, visible.minX + 8), visible.maxX - width - 8)
        let h = min(height, visible.height - 12)
        panel.setFrame(NSRect(x: x, y: top - h, width: width, height: h), display: true)
        panel.invalidateShadow()
    }
}
