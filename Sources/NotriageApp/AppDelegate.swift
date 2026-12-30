import AppKit
import SwiftUI
import NotriageCore

/// Borderless floating panel that can take key focus without activating the app.
/// Key presses are offered to `onKey` first, so Tab, arrows and Esc never reach SwiftUI's focus handling.
final class FloatingPanel: NSPanel {
    var onKey: ((NSEvent) -> Bool)?
    /// Scroll wheel events are offered here first: a horizontal trackpad swipe over an entry drives its card.
    var onScroll: ((NSEvent) -> Bool)?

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
        if event.type == .leftMouseDown { PointerPress.downAt = event.timestamp }
        if event.type == .keyDown, onKey?(event) == true { return }
        if event.type == .scrollWheel, onScroll?(event) == true { return }
        super.sendEvent(event)
    }
}

/// The pointer press in progress in the panel, so a long press and a drag can tell whether they belong to one press.
@MainActor
enum PointerPress {
    /// When the left button last went down in the panel (event time).
    static var downAt: Double?
    /// The press the left button is held in, nil when it is up.
    static var current: Double? { NSEvent.pressedMouseButtons & 1 != 0 ? downAt : nil }
}

/// Menu bar item, panel, settings window, hotkey and refresh timer.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let model: PanelModel
    let settings: SettingsController
    private let isDemo: Bool
    private let rules: RulesBox
    private lazy var settingsWindow = SettingsWindowController(controller: settings)
    private var timerInterval: Int?
    private var statusItem: NSStatusItem?
    private let panel = FloatingPanel()
    private var timer: Timer?
    private var clickMonitor: Any?
    private var lastClosed = Date.distantPast
    private var contentHeight: CGFloat = 300
    private var swipe = SwipeTracker()
    private var swipeKey: String?
    /// A dialog of ours is up (the folder chooser of "Address"): losing key focus to it does not close the panel.
    private var holdPanelOpen = false
    /// Banners for new review requests and direct mentions (never in demo mode; inert without an app bundle).
    let notifier: Notifier
    /// The notification centre, when running from the app bundle (live mode only).
    private let bannerCenter: LiveBannerCenter?
    /// One line about banners for the settings window: "Off", "On", "Not allowed: …", "Not available: …".
    var notificationStatus: String { notifier.status }
    /// Called when `notificationStatus` may have changed.
    var onNotificationStatusChange: (String) -> Void = { _ in }
    /// The MCP server for coding agents, over the live model (never in demo mode).
    private var mcp: MCPServerController?

    /// `settingsURL` is ignored in demo mode, which keeps its settings in memory.
    init(demo: Bool, settingsURL: URL) {
        isDemo = demo
        settings = SettingsController.forLaunch(demo: demo, url: settingsURL)
        rules = RulesBox(settings.settings.rules)
        if demo {
            model = DemoData.makeModel(settings: settings.settings)
        } else {
            let store: StateStore
            var storeError: String?
            do { store = try SQLiteStore(path: SQLiteStore.defaultPath()) } catch {
                store = InMemoryStore()
                storeError = "Could not open the state file, snoozes will not be kept: \(error)"
            }
            let overrules = DefaultsOverruleStore.forLaunch(arguments: CommandLine.arguments, environment: ProcessInfo.processInfo.environment)
            model = PanelModel(source: LiveDataSource(rules: rules), store: store, hide: liveHide,
                               settings: settings.settings, storeError: storeError,
                               insights: LiveInsightsSource(), overrules: overrules)
        }
        bannerCenter = demo ? nil : LiveBannerCenter.make()
        notifier = Notifier(center: bannerCenter, enabled: settings.settings.notifications.bannersEnabled, demo: demo,
                            aiBanners: settings.settings.aiWritesBanners)
        super.init()
        settings.onChange = { [weak self] old, new in self?.settingsChanged(from: old, to: new) }
        // Set before launch finishes, so a click on a banner that launched the app is delivered.
        bannerCenter?.onClick = { [weak self] key, tab in self?.notifier.clicked(key: key, tab: tab) }
        notifier.onOpen = { [weak self] key, tab in self?.showEntry(key, tab: tab) }
        notifier.onStatusChange = { [weak self] status in self?.onNotificationStatusChange(status) }
        settings.mcpLastChange = { [weak model] in model?.lastAgentChange }
        if demo {
            settings.mcpStatus = .demo
        } else {
            let controller = settings
            mcp = MCPServerController(inbox: PanelMCPInbox(model: model)) { [weak controller] status in controller?.mcpStatus = status }
        }
        if !demo {
            model.onLoaded = { [weak self] data, shown in self?.notifier.loaded(data, shown: shown) ?? [] }
            model.onInsightsAnswer = { [weak self] result, asked in self?.notifier.aiAnswered(result, asked: asked) }
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        setUpStatusItem()
        setUpPanel()
        startEscWatch()
        model.onOpenURL = { [weak self] url in
            guard let u = URL(string: url) else { return }
            NSWorkspace.shared.open(u)
            self?.closePanel()
        }
        model.onClose = { [weak self] in self?.closePanel() }
        model.onConfigureAI = { [weak self] in self?.showSettings(pane: .ai) }
        // "Dismiss" on the AI setup line goes through the settings controller, so it is saved like any other change.
        model.editSettings = { [weak self] mutate in self?.settings.update(mutate) }
        model.onCountChange = { [weak self] n in self?.updateStatus(count: n) }
        setUpAgents()
        setUpHotKey(registrar: CarbonHotKeyRegistrar())
        if let error = settings.loadError { NSLog("Notriage: settings.json could not be read: %@. Using defaults.", error) }
        model.refresh()
        scheduleRefreshTimer()
        mcp?.apply(settings.settings.mcp)
    }

    /// "Address": live services in the app (demo: its fixed threads and a recording launcher, but the real folder
    /// chooser). The folder chooser keeps the panel open while it is up and gives it the keyboard back after.
    private func setUpAgents() {
        var services = isDemo ? model.agents : AgentServices.live()
        // The demo copies for real when asked (Copy for agent is the person's own action).
        if isDemo { services.chooseFolder = AgentFolderPanel.choose; services.pasteboard = SystemPasteboard() }
        let choose = services.chooseFolder
        services.chooseFolder = { [weak self] repo in
            self?.holdPanelOpen = true
            defer {
                self?.holdPanelOpen = false
                if let panel = self?.panel, panel.isVisible { panel.makeKeyAndOrderFront(nil) }
            }
            return choose(repo)
        }
        model.agents = services
    }

    func applicationWillTerminate(_ notification: Notification) {
        mcp?.stop()
        settings.flush()
    }

    // MARK: - Settings

    /// Every change applies at once: tabs recomputed from the data in memory, the timer rescheduled.
    private func settingsChanged(from old: Settings, to new: Settings) {
        rules.rules = new.rules
        let appeared = model.updateSettings(new)
        // An entry shown only since this change may have no timeline yet: fetch in the background (live only).
        // Reviewed switched on: its search was not made so far.
        let reviewedOn = new.rules.showReviewed && !old.rules.showReviewed
        if !isDemo, reviewedOn || !model.keysWithoutTimeline(appeared).isEmpty { model.refresh() }
        if old.sync.clampedIntervalSeconds != new.sync.clampedIntervalSeconds { scheduleRefreshTimer() }
        if old.notifications.bannersEnabled != new.notifications.bannersEnabled { notifier.setEnabled(new.notifications.bannersEnabled) }
        notifier.setAIBanners(new.aiWritesBanners)
        // Switching on or off applies now; a port being typed applies a moment after the last digit.
        if old.mcp != new.mcp { mcp?.apply(new.mcp, debouncePort: old.mcp.enabled == new.mcp.enabled) }
        if old.shortcuts != new.shortcuts {
            // Unregisters the old shortcut and registers the new one now (or when recording ends, if the field is recording).
            settings.hotKey.apply(new.shortcuts.togglePanel)
            updateToolTip()
        }
    }

    /// The global shortcut, registered through `registrar` (Carbon in the app; a fake in the self check).
    func setUpHotKey(registrar: HotKeyRegistrar) {
        let controller = HotKeyController(registrar: registrar, action: { [weak self] in self?.togglePanel() })
        settings.hotKey = controller
        controller.apply(settings.settings.shortcuts.togglePanel)
        updateToolTip()
    }

    private func updateToolTip() {
        let shortcut = settings.settings.shortcuts.togglePanel
        statusItem?.button?.toolTip = shortcut == nil ? "Notriage" : "Notriage (\(ShortcutKeys.display(shortcut)))"
    }

    /// The refresh timer at `settings.sync.clampedIntervalSeconds` (demo mode has none).
    private func scheduleRefreshTimer() {
        guard !isDemo else { return }
        let seconds = settings.settings.sync.clampedIntervalSeconds
        guard seconds != timerInterval || timer == nil else { return }
        timer?.invalidate()
        timerInterval = seconds
        timer = Timer.scheduledTimer(withTimeInterval: TimeInterval(seconds), repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.model.refresh() }
        }
        timer?.tolerance = min(10, TimeInterval(seconds) / 10)
    }

    @objc func openSettings() { showSettings(pane: nil) }

    /// The settings window, on `pane` when given ("Configure" in the panel's AI line opens the AI pane).
    func showSettings(pane: SettingsPane?) {
        closePanel()
        settingsWindow.show(pane: pane)
    }

    // MARK: - Menu bar item

    private func setUpStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.imagePosition = .imageLeading
            button.target = self
            button.action = #selector(statusItemClicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        statusItem = item
        updateToolTip()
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
        allDone.isEnabled = model.totalCount + model.allSetAside.count > 0
        menu.addItem(allDone)
        menu.addItem(.separator())
        let prefs = NSMenuItem(title: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
        prefs.target = self
        menu.addItem(prefs)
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
        panel.onScroll = { [weak self] event in self?.handleScroll(event) ?? false }
    }

    // MARK: - Trackpad swipe

    /// Two-finger horizontal swipes (phased scroll events with precise deltas) over an entry move its card like a drag;
    /// anything else, and any swipe that starts over a sideways-scrolling code block or table, goes on to the scroll views.
    private func handleScroll(_ event: NSEvent) -> Bool {
        // Plain mouse wheels (no phases, no precise deltas) are never ours.
        guard event.hasPreciseScrollingDeltas, !(event.phase.isEmpty && event.momentumPhase.isEmpty) else { return false }
        // The thread picker covers the list: its own list scrolls, no card moves.
        if model.picker != nil && swipeKey == nil { return false }
        let phase: SwipeTracker.Phase
        switch event.phase {
        case .began: phase = .began
        case .changed: phase = .changed
        case .ended: phase = .ended
        case .cancelled: phase = .cancelled
        default: phase = .other
        }
        var canStart = false
        if phase == .began {
            swipeKey = entryKey(at: event)
            canStart = swipeKey != nil
        }
        // Card follows the fingers: with natural scrolling the deltas already point the way the fingers move.
        let sign: CGFloat = event.isDirectionInvertedFromDevice ? 1 : -1
        let out = swipe.feed(phase: phase, momentum: !event.momentumPhase.isEmpty, dx: event.scrollingDeltaX * sign,
                             dy: event.scrollingDeltaY, canStart: canStart)
        guard let key = swipeKey else { return out != .pass }
        switch out {
        case .pass: return false
        case .consume: return true
        case .begin(let x):
            model.dragBegan(key)
            model.dragChanged(key, translation: x)
        case .move(let x):
            // Esc (or another key) during the swipe cancelled the model's drag: swallow the rest of the gesture.
            if model.drag?.key != key || model.drag?.cancelled == true { swipe.abandon(); return true }
            model.dragChanged(key, translation: x)
        case .end(let x):
            model.dragEnded(key, translation: x)
            swipeKey = nil
        case .cancel:
            model.dragAbandoned(key)
            swipeKey = nil
        }
        return true
    }

    /// The entry under the pointer, if the swipe may start there: inside the list's scroll view, not inside a
    /// scroll view that can scroll sideways (a wide code block or table), and over an entry of the active tab, an
    /// expanded set-aside entry or the set-aside row.
    private func entryKey(at event: NSEvent) -> String? {
        guard let content = panel.contentView else { return nil }
        let inSuper = content.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow
        var view = content.hitTest(inSuper)
        var inList = false
        while let v = view, v !== content {
            if let scroll = v as? NSScrollView {
                let docWidth = scroll.documentView?.frame.width ?? 0
                if docWidth > scroll.contentView.bounds.width + 1 { return nil }
                inList = true
            }
            view = v.superview
        }
        guard inList else { return nil }
        let p = content.convert(event.locationInWindow, from: nil)
        let point = CGPoint(x: p.x, y: content.isFlipped ? p.y : content.bounds.height - p.y)
        var keys = Set(model.entries(model.ui.tab).map(\.key))
        if model.ui.setAsideOpen { keys.formUnion(model.setAside.map(\.key)) }
        // The set-aside row swipes too (snooze or done for every set-aside entry), expanded or not.
        if !model.setAside.isEmpty { keys.insert(UIState.setAsideHeaderKey) }
        return model.entryFrames.first { keys.contains($0.key) && $0.value.contains(point) }?.key
    }

    private var maxPanelHeight: CGFloat {
        let screen = NSScreen.main?.visibleFrame.height ?? 800
        return min(720, screen - 40)
    }

    // MARK: - Esc during a pointer drag

    /// While the mouse button is held, key presses are queued behind the drag and only arrive after release, so Esc
    /// cannot cancel a drag through the normal key path. This timer reads the Esc key's state directly instead.
    private var escWatch: Timer?
    /// When a drag was cancelled by the watcher: the Esc press that did it is still queued and must not close the panel.
    private var escCancelledDragAt: TimeInterval?

    private func startEscWatch() {
        let t = Timer(timeInterval: 0.04, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let d = self.model.drag, !d.cancelled else { return }
                guard CGEventSource.keyState(.combinedSessionState, key: 53) else { return }
                self.model.cancelDrag()
                self.escCancelledDragAt = ProcessInfo.processInfo.systemUptime
            }
        }
        RunLoop.main.add(t, forMode: .common)
        escWatch = t
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        // Swallow the queued Esc (pressed before the watcher saw it) that already cancelled a drag, and its repeats.
        if event.keyCode == 53, let at = escCancelledDragAt {
            if event.timestamp <= at + 0.1 || event.isARepeat { return true }
            escCancelledDragAt = nil
        }
        let flags = event.modifierFlags
        if flags.contains(.command), !flags.contains(.shift), !flags.contains(.option), !flags.contains(.control),
           event.charactersIgnoringModifiers == "," {
            openSettings()
            return true
        }
        if model.picker != nil { return handlePickerKey(event) }
        guard let action = KeyAction.from(keyCode: event.keyCode, characters: event.charactersIgnoringModifiers,
                                          command: flags.contains(.command), control: flags.contains(.control),
                                          option: flags.contains(.option), shift: flags.contains(.shift)) else {
            if flags.contains(.command), event.charactersIgnoringModifiers == "w" { closePanel(); return true }
            return false
        }
        model.handle(action)
        return true
    }

    /// While the thread picker is open: the arrows, Enter and Esc drive it; editing shortcuts go to its search field
    /// (an accessory app has no Edit menu to route them); everything else is typed into the field.
    private func handlePickerKey(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags
        let cmd = flags.contains(.command)
        if cmd, !flags.contains(.option), !flags.contains(.control) {
            let edits: [String: Selector] = ["v": #selector(NSText.paste(_:)), "c": #selector(NSText.copy(_:)),
                                             "x": #selector(NSText.cut(_:)), "a": #selector(NSText.selectAll(_:)),
                                             "z": Selector(("undo:"))]
            if let ch = event.charactersIgnoringModifiers?.lowercased() {
                if ch == "w" { closePanel(); return true }
                if let action = edits[ch] { return NSApp.sendAction(action, to: nil, from: nil) }
            }
        }
        guard let action = PickerKeys.from(keyCode: event.keyCode, command: cmd, control: flags.contains(.control),
                                           option: flags.contains(.option)) else { return false }
        model.handle(action)
        return true
    }

    func togglePanel() {
        if panel.isVisible { closePanel(); return }
        // A click on the menu bar item right after the panel closed itself (because of that click) must not reopen it.
        if Date().timeIntervalSince(lastClosed) < 0.3 { return }
        openPanel()
    }

    /// A click on a banner: the panel opens on that entry (or on `tab` for the count banner).
    func showEntry(_ key: String?, tab: TriageTab) {
        if !panel.isVisible { openPanel() }
        model.focusEntry(key, tab: tab)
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
        swipe = SwipeTracker()
        swipeKey = nil
        panel.orderOut(nil)
        lastClosed = Date()
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        clickMonitor = nil
        model.panelDidClose()
    }

    func windowDidResignKey(_ notification: Notification) {
        if holdPanelOpen { return }
        closePanel()
    }

    private func fit(height: CGFloat) {
        guard height > 0, abs(height - contentHeight) > 0.5 else { return }
        contentHeight = height
        // Deferred: opening lays the content out inside `position` (before the panel counts as visible), and a height
        // reported there, for content that changed while the panel was closed, would otherwise never be applied.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.panel.isVisible else { return }
            self.position(height: self.contentHeight)
        }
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
