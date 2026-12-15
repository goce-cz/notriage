import AppKit
import Carbon.HIToolbox
import NotriageCore

/// `--selfcheck`, global shortcut part: the modifier mappings, what a key press does while recording, and the
/// re-registration decisions, through a fake registrar so no real global hotkey is registered.
extension SelfCheck {
    /// Records what would have been registered; refuses the shortcuts in `taken`.
    @MainActor final class FakeRegistrar: HotKeyRegistrar {
        final class Handle: HotKeyHandle {
            let shortcut: KeyShortcut
            weak var owner: FakeRegistrar?
            let action: @MainActor () -> Void
            init(_ s: KeyShortcut, _ owner: FakeRegistrar, _ action: @escaping @MainActor () -> Void) {
                shortcut = s; self.owner = owner; self.action = action
            }
            func unregister() { owner?.unregistered.append(shortcut); owner?.live.removeAll { $0 === self } }
        }
        var taken: Set<KeyShortcut> = []
        private(set) var registered: [KeyShortcut] = []
        private(set) var unregistered: [KeyShortcut] = []
        private(set) var live: [Handle] = []
        var active: [KeyShortcut] { live.map(\.shortcut) }

        func register(_ shortcut: KeyShortcut, action: @escaping @MainActor () -> Void) -> HotKeyHandle? {
            guard !taken.contains(shortcut) else { return nil }
            registered.append(shortcut)
            let h = Handle(shortcut, self, action)
            live.append(h)
            return h
        }
        /// The user pressing the registered combination.
        func press() { live.last?.action() }
    }

    static func hotKeyChecks() {
        hotKeyMappings()
        recordingOutcomes()
        hotKeyRegistration()
        hotKeyInApp()
    }

    private static func hotKeyMappings() {
        let all = Set(KeyShortcut.Modifier.allCases)
        check(ShortcutKeys.carbonModifiers([.control, .option]) == UInt32(controlKey | optionKey), "default modifiers in Carbon terms")
        check(ShortcutKeys.carbonModifiers([.command, .shift]) == UInt32(cmdKey | shiftKey) && ShortcutKeys.carbonModifiers([]) == 0,
              "command+shift and none in Carbon terms")
        var roundTrips = true
        for bits in 0..<16 {
            let set = Set(KeyShortcut.Modifier.allCases.enumerated().filter { bits & (1 << $0.offset) != 0 }.map(\.element))
            roundTrips = roundTrips && ShortcutKeys.modifiers(carbon: ShortcutKeys.carbonModifiers(set)) == set
                && ShortcutKeys.modifiers(ShortcutKeys.flags(set)) == set
        }
        check(roundTrips, "modifiers round-trip through Carbon and NSEvent flags (all 16 sets)")
        check(ShortcutKeys.modifiers([.command, .shift, .capsLock, .function, .numericPad]) == [.command, .shift],
              "caps lock, fn and keypad flags are not shortcut modifiers")
        check(ShortcutKeys.flags(all) == [.control, .option, .shift, .command], "all four as NSEvent flags")
        check(ShortcutKeys.display(nil) == "None" && KeyShortcut.defaultTogglePanel.display() == "⌃⌥N", "display: none and the default")
        check(ShortcutKeys.display(KeyShortcut(key: 96, modifiers: [.command])) == "⌘F5", "display: function key with the layout lookup")
    }

    private static func recordingOutcomes() {
        typealias R = ShortcutRecording
        let us: (UInt16) -> String? = { _ in nil }
        check(R.outcome(keyCode: 53, modifiers: [], character: us) == .cancel, "recording: Esc cancels")
        check(R.outcome(keyCode: 53, modifiers: [.shift], character: us) == .cancel, "recording: Shift+Esc cancels too")
        check(R.outcome(keyCode: 51, modifiers: [], character: us) == .clear && R.outcome(keyCode: 117, modifiers: [], character: us) == .clear,
              "recording: Delete and Forward Delete clear the shortcut")
        check(R.outcome(keyCode: 45, modifiers: [.control, .option], character: us) == .record(.defaultTogglePanel), "recording: ⌃⌥N is recorded")
        check(R.outcome(keyCode: 53, modifiers: [.control], character: us) == .record(KeyShortcut(key: 53, modifiers: [.control])),
              "recording: ⌃Esc is a shortcut, not a cancel")
        check(R.outcome(keyCode: 51, modifiers: [.command], character: us) == .record(KeyShortcut(key: 51, modifiers: [.command])),
              "recording: ⌘Delete is a shortcut, not a clear")
        check(R.outcome(keyCode: 45, modifiers: [], character: us) == .reject(.needsModifier)
              && R.outcome(keyCode: 45, modifiers: [.shift], character: us) == .reject(.needsModifier), "recording: N and ⇧N are refused")
        check(R.outcome(keyCode: 96, modifiers: [], character: us) == .record(KeyShortcut(key: 96, modifiers: [])), "recording: F5 alone is fine")
        check(R.outcome(keyCode: 6, modifiers: [.command], character: us) == .reject(.usedByPanel("Undo")), "recording: ⌘Z is refused (panel Undo)")
        check(R.outcome(keyCode: 58, modifiers: [.option], character: us) == .ignore && R.outcome(keyCode: 55, modifiers: [.command], character: us) == .ignore,
              "recording: a modifier key alone keeps waiting")
        check(R.prompt(held: []) == "Type shortcut…" && R.prompt(held: [.option, .control]) == "⌃⌥…", "recording prompt")
        check(KeyShortcut.Problem.needsModifier.message == "Add Control, Option or Command.", "refusal line")
    }

    private static func hotKeyRegistration() {
        let fake = FakeRegistrar()
        var toggles = 0
        let hk = HotKeyController(registrar: fake, character: { _ in nil }, action: { toggles += 1 })
        let a = KeyShortcut.defaultTogglePanel
        let b = KeyShortcut(key: 49, modifiers: [.control, .command])
        let taken = KeyShortcut(key: 3, modifiers: [.command, .option])

        hk.apply(a)
        check(fake.registered == [a] && fake.active == [a] && hk.status == .active && hk.warning == nil, "the default is registered")
        fake.press()
        check(toggles == 1, "pressing it runs the action")
        hk.apply(a)
        check(fake.registered == [a] && fake.unregistered.isEmpty, "the same shortcut again: nothing re-registered")
        hk.apply(b)
        check(fake.unregistered == [a] && fake.registered == [a, b] && fake.active == [b] && hk.status == .active,
              "a change: old unregistered, new registered")

        fake.taken = [taken]
        hk.apply(taken)
        check(fake.unregistered == [a, b] && fake.active.isEmpty && hk.status == .failed && hk.shortcut == taken,
              "taken by another app: old unregistered, failure kept with the shortcut")
        check(hk.warning == "Another app already uses this shortcut.", "the failure line")
        fake.taken = []
        hk.apply(taken)
        check(fake.active == [taken] && hk.status == .active, "the same shortcut after a failure is tried again")

        hk.apply(nil)
        check(fake.active.isEmpty && hk.status == .none && hk.warning == nil, "none: nothing registered, no warning")
        hk.apply(a)
        check(fake.active == [a], "back to the default")

        // Recording: suspended, so pressing the old combination records instead of toggling the panel.
        hk.suspend()
        check(fake.active.isEmpty && hk.status == .suspended && hk.warning == nil, "recording suspends the shortcut")
        hk.apply(b)
        check(fake.active.isEmpty && hk.shortcut == b, "a change while suspended is not registered yet")
        hk.resume()
        check(fake.active == [b] && hk.status == .active, "resume registers the new shortcut")
        hk.suspend()
        hk.resume()
        check(fake.active == [b], "cancelled recording: the same shortcut back")

        // A hand-edited plain letter is not registered.
        hk.apply(KeyShortcut(key: 45, modifiers: []))
        check(fake.active.isEmpty && hk.status == .invalid(.needsModifier) && hk.warning == "Add Control, Option or Command.",
              "an invalid stored shortcut is not registered and says why")
    }

    /// Through the app: a settings change re-registers at once (demo mode, nothing written).
    private static func hotKeyInApp() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("notriage-hotkey-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let app = AppDelegate(demo: true, settingsURL: dir.appendingPathComponent("s.json"))
        let fake = FakeRegistrar()
        app.setUpHotKey(registrar: fake)
        check(fake.active == [.defaultTogglePanel] && app.settings.hotKey.status == .active, "app: the setting's shortcut is registered at launch")
        let b = KeyShortcut(key: 17, modifiers: [.option, .command])
        app.settings.update { $0.shortcuts.togglePanel = b }
        check(fake.unregistered == [.defaultTogglePanel] && fake.active == [b], "app: changing the setting re-registers without a restart")
        fake.taken = [KeyShortcut(key: 1, modifiers: [.control])]
        app.settings.update { $0.shortcuts.togglePanel = KeyShortcut(key: 1, modifiers: [.control]) }
        check(fake.active.isEmpty && app.settings.hotKey.warning != nil && app.settings.settings.shortcuts.togglePanel?.key == 1,
              "app: a refused shortcut shows the warning and stays set")
        app.settings.update { $0.shortcuts.togglePanel = nil }
        check(fake.active.isEmpty && app.settings.hotKey.status == .none, "app: no shortcut")
        check(!FileManager.default.fileExists(atPath: dir.path), "app: demo writes nothing")
    }
}
