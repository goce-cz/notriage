import AppKit
import SwiftUI

/// The "Notriage Settings" window: a normal titled window (not the floating panel).
///
/// The app is an accessory app (no Dock icon, no menu bar). While this window is open it becomes a regular app,
/// so the window can come to the front, take keyboard focus, show in Cmd+Tab and have an app menu (Cmd+W,
/// Cmd+Q, copy and paste in the text field); closing the window goes back to accessory without quitting.
@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    static let title = "Notriage Settings"
    private let controller: SettingsController
    /// The pane shown; set by `show(pane:)` whether or not the window is already open.
    let selection = SettingsSelection()
    private var window: NSWindow?

    init(controller: SettingsController) {
        self.controller = controller
        super.init()
    }

    /// Opens the window (or brings it to the front), on `pane` when given; otherwise on the pane last shown.
    func show(pane: SettingsPane? = nil) {
        if let pane { selection.pane = pane }
        let window = self.window ?? makeWindow()
        self.window = window
        if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
        NSApp.mainMenu = Self.mainMenu()
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
    }

    private func makeWindow() -> NSWindow {
        let host = NSHostingController(rootView: SettingsView(controller: controller, selection: selection))
        host.sizingOptions = []
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: SettingsView.windowSize.width, height: SettingsView.windowSize.height),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.contentViewController = host
        window.title = Self.title
        window.setContentSize(SettingsView.windowSize)
        window.contentMinSize = SettingsView.minSize
        window.isReleasedWhenClosed = false
        window.toolbarStyle = .unified
        window.center()
        window.setFrameAutosaveName("NotriageSettings")   // a saved frame, if any, replaces the centred one
        window.delegate = self
        return window
    }

    func windowWillClose(_ notification: Notification) {
        controller.flush()
        // Back to a menu bar app; the panel and hotkey keep working.
        NSApp.mainMenu = nil
        NSApp.setActivationPolicy(.accessory)
    }

    /// App, Edit and Window menus, shown only while the settings window is open.
    private static func mainMenu() -> NSMenu {
        let main = NSMenu()
        func submenu(_ title: String, _ items: [NSMenuItem]) {
            let holder = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let menu = NSMenu(title: title)
            items.forEach(menu.addItem)
            holder.submenu = menu
            main.addItem(holder)
        }
        func item(_ title: String, _ action: Selector?, _ key: String, _ mods: NSEvent.ModifierFlags = .command) -> NSMenuItem {
            let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
            i.keyEquivalentModifierMask = mods
            return i
        }
        submenu("Notriage", [
            item("Settings…", #selector(AppDelegate.openSettings), ","),
            .separator(),
            item("Hide Notriage", #selector(NSApplication.hide(_:)), "h"),
            .separator(),
            item("Quit Notriage", #selector(NSApplication.terminate(_:)), "q"),
        ])
        submenu("Edit", [
            item("Cut", #selector(NSText.cut(_:)), "x"),
            item("Copy", #selector(NSText.copy(_:)), "c"),
            item("Paste", #selector(NSText.paste(_:)), "v"),
            item("Select All", #selector(NSText.selectAll(_:)), "a"),
        ])
        submenu("Window", [
            item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
            item("Close", #selector(NSWindow.performClose(_:)), "w"),
        ])
        return main
    }
}
