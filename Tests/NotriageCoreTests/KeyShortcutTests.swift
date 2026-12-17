import Foundation
import Testing
@testable import NotriageCore

// Uses decodeSettings from SettingsTests.swift.

// MARK: - Settings: decode / encode

@Test func shortcutDefaultIsControlOptionN() {
    #expect(Settings().shortcuts.togglePanel == KeyShortcut(key: 45, modifiers: [.control, .option]))
    #expect(KeyShortcut.defaultTogglePanel.display() == "⌃⌥N")
}

@Test func shortcutMissingOrNullTakesDefault() throws {
    #expect(try decodeSettings("{}").shortcuts.togglePanel == .defaultTogglePanel)
    #expect(try decodeSettings(#"{"shortcuts": {}}"#).shortcuts.togglePanel == .defaultTogglePanel)
    #expect(try decodeSettings(#"{"shortcuts": null}"#).shortcuts.togglePanel == .defaultTogglePanel)
    #expect(try decodeSettings(#"{"shortcuts": {"togglePanel": null}}"#).shortcuts.togglePanel == .defaultTogglePanel)
}

@Test func shortcutDecodesKeyAndModifiers() throws {
    let s = try decodeSettings(#"{"shortcuts": {"togglePanel": {"key": 49, "modifiers": ["command", "shift"]}}}"#)
    #expect(s.shortcuts.togglePanel == KeyShortcut(key: 49, modifiers: [.shift, .command]))
    // Modifiers may be missing (a function key alone) and repeated.
    #expect(try decodeSettings(#"{"shortcuts": {"togglePanel": {"key": 96}}}"#).shortcuts.togglePanel == KeyShortcut(key: 96, modifiers: []))
    #expect(try decodeSettings(#"{"shortcuts": {"togglePanel": {"key": 45, "modifiers": ["option", "option"]}}}"#).shortcuts.togglePanel
            == KeyShortcut(key: 45, modifiers: [.option]))
}

@Test func shortcutNone() throws {
    #expect(try decodeSettings(#"{"shortcuts": {"togglePanel": "none"}}"#).shortcuts.togglePanel == nil)
    var s = Settings()
    s.shortcuts.togglePanel = nil
    let text = String(decoding: try SettingsStore.encode(s), as: UTF8.self)
    #expect(text.contains(#""togglePanel" : "none""#))
    #expect(try SettingsStore.decode(SettingsStore.encode(s)) == s)
}

@Test func shortcutEncodesReadably() throws {
    var s = Settings()
    s.shortcuts.togglePanel = KeyShortcut(key: 45, modifiers: [.command, .option, .control, .shift])
    let text = String(decoding: try SettingsStore.encode(s), as: UTF8.self)
    // Modifiers in display order (⌃⌥⇧⌘), whatever order they were added in.
    #expect(text.contains(#""key" : 45"#))
    #expect(text.replacingOccurrences(of: "\\s", with: "", options: .regularExpression)
        .contains(#""modifiers":["control","option","shift","command"]"#))
    #expect(try SettingsStore.decode(SettingsStore.encode(s)) == s)
    #expect(try SettingsStore.decode(SettingsStore.encode(Settings())) == Settings())
}

@Test(arguments: [
    #"{"shortcuts": {"togglePanel": "ctrl+opt+n"}}"#,                              // a string other than "none"
    #"{"shortcuts": {"togglePanel": {"modifiers": ["control"]}}}"#,                // no key
    #"{"shortcuts": {"togglePanel": {"key": 200, "modifiers": ["control"]}}}"#,    // not a key code
    #"{"shortcuts": {"togglePanel": {"key": -1}}}"#,
    #"{"shortcuts": {"togglePanel": {"key": "N", "modifiers": ["control"]}}}"#,    // wrong type
    #"{"shortcuts": {"togglePanel": {"key": 45, "modifiers": ["hyper"]}}}"#,       // unknown modifier
    #"{"shortcuts": {"togglePanel": 45}}"#,
    #"{"shortcuts": "none"}"#,
])
func shortcutMalformedMakesFileInvalid(_ json: String) {
    #expect(throws: (any Error).self) { try decodeSettings(json) }
}

// MARK: - Display

@Test func shortcutDisplay() {
    #expect(KeyShortcut(key: 49, modifiers: [.command, .shift]).display() == "⇧⌘Space")
    #expect(KeyShortcut(key: 96, modifiers: []).display() == "F5")
    #expect(KeyShortcut(key: 122, modifiers: [.option]).display() == "⌥F1")
    #expect(KeyShortcut(key: 90, modifiers: []).display() == "F20")
    #expect(KeyShortcut(key: 36, modifiers: [.control]).display() == "⌃↩")
    #expect(KeyShortcut(key: 126, modifiers: [.control, .command]).display() == "⌃⌘↑")
    #expect(KeyShortcut(key: 43, modifiers: [.command]).display() == "⌘,")
    // The layout's character wins over the US name (a German layout types Y on key code 6); special keys keep their names.
    let german: (UInt16) -> String? = { [6: "y", 16: "z", 49: " "][$0] }
    #expect(KeyShortcut(key: 6, modifiers: [.control]).display(character: german) == "⌃Y")
    #expect(KeyShortcut(key: 49, modifiers: [.control]).display(character: german) == "⌃Space")
    // Nothing printable from the layout: the US name.
    #expect(KeyShortcut(key: 45, modifiers: [.option]).display(character: { _ in "\u{10}" }) == "⌥N")
}

// MARK: - Validation

@Test func shortcutNeedsAStrongModifier() {
    #expect(KeyShortcut.problem(KeyShortcut(key: 45, modifiers: [])) == .needsModifier)
    #expect(KeyShortcut.problem(KeyShortcut(key: 45, modifiers: [.shift])) == .needsModifier)
    #expect(KeyShortcut.problem(KeyShortcut(key: 49, modifiers: [.shift])) == .needsModifier)
    for m: KeyShortcut.Modifier in [.control, .option, .command] {
        #expect(KeyShortcut.problem(KeyShortcut(key: 45, modifiers: [m])) == nil)
        #expect(KeyShortcut.problem(KeyShortcut(key: 45, modifiers: [m, .shift])) == nil)
    }
    #expect(KeyShortcut.problem(.defaultTogglePanel) == nil)
}

@Test func functionKeysNeedNoModifier() {
    for code in KeyCode.fKeys {
        #expect(KeyShortcut.problem(KeyShortcut(key: code, modifiers: [])) == nil)
        #expect(KeyShortcut.problem(KeyShortcut(key: code, modifiers: [.shift])) == nil)
    }
}

@Test func panelShortcutsAreRefused() {
    #expect(KeyShortcut.problem(KeyShortcut(key: 6, modifiers: [.command])) == .usedByPanel("Undo"))
    #expect(KeyShortcut.problem(KeyShortcut(key: 6, modifiers: [.command, .shift])) == .usedByPanel("Undo"))
    #expect(KeyShortcut.problem(KeyShortcut(key: 13, modifiers: [.command])) == .usedByPanel("Close"))
    #expect(KeyShortcut.problem(KeyShortcut(key: 43, modifiers: [.command])) == .usedByPanel("Settings"))
    #expect(KeyShortcut.problem(KeyShortcut(key: 0, modifiers: [.command])) == .usedByPanel("Select All"))
    #expect(KeyShortcut.problem(KeyShortcut(key: 0, modifiers: [.command, .shift])) == nil)
    #expect(KeyShortcut.problem(KeyShortcut(key: 51, modifiers: [.command, .shift])) == .usedByPanel("Done All"))
    #expect(KeyShortcut.problem(KeyShortcut(key: 117, modifiers: [.command, .shift])) == .usedByPanel("Done All"))
    // With another modifier they are free.
    #expect(KeyShortcut.problem(KeyShortcut(key: 6, modifiers: [.command, .option])) == nil)
    #expect(KeyShortcut.problem(KeyShortcut(key: 13, modifiers: [.control])) == nil)
    #expect(KeyShortcut.problem(KeyShortcut(key: 51, modifiers: [.command])) == nil)
    // By the layout's character: on a German layout ⌘ plus key code 16 types ⌘Z, and key code 6 is Y.
    let german: (UInt16) -> String? = { [6: "y", 16: "z"][$0] }
    #expect(KeyShortcut.problem(KeyShortcut(key: 16, modifiers: [.command]), character: german) == .usedByPanel("Undo"))
    #expect(KeyShortcut.problem(KeyShortcut(key: 6, modifiers: [.command]), character: german) == nil)
}

@Test func modifierKeysAreNotShortcutKeys() {
    #expect((54...63).allSatisfy { KeyShortcut.isModifierKey(UInt16($0)) })
    #expect(!KeyShortcut.isModifierKey(45) && !KeyShortcut.isModifierKey(64))
}
