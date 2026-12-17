import Foundation

/// A keyboard shortcut: a macOS virtual key code (as in Carbon's `kVK_*`, layout independent) and a set of modifiers.
///
/// Stored as `{"key": 45, "modifiers": ["control", "option"]}`; modifiers are written in the order the symbols are
/// shown (control, option, shift, command). Pure: no AppKit or Carbon, so it can be tested on its own.
public struct KeyShortcut: Codable, Hashable, Sendable {
    public enum Modifier: String, Codable, CaseIterable, Sendable, Comparable {
        case control, option, shift, command

        public var symbol: String {
            switch self {
            case .control: return "⌃"
            case .option: return "⌥"
            case .shift: return "⇧"
            case .command: return "⌘"
            }
        }

        public static func < (a: Modifier, b: Modifier) -> Bool {
            allCases.firstIndex(of: a)! < allCases.firstIndex(of: b)!
        }
    }

    /// Virtual key code, 0...127.
    public var key: UInt16
    public var modifiers: Set<Modifier>

    public init(key: UInt16, modifiers: Set<Modifier>) {
        self.key = key
        self.modifiers = modifiers
    }

    /// Control+Option+N.
    public static let defaultTogglePanel = KeyShortcut(key: KeyCode.n, modifiers: [.control, .option])

    /// Modifiers in display order.
    public var orderedModifiers: [Modifier] { modifiers.sorted() }

    private enum CodingKeys: String, CodingKey { case key, modifiers }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let raw = try c.decode(Int.self, forKey: .key)
        guard (0...127).contains(raw) else {
            throw DecodingError.dataCorruptedError(forKey: .key, in: c, debugDescription: "key should be a key code from 0 to 127")
        }
        key = UInt16(raw)
        modifiers = Set(try c.decodeIfPresent([Modifier].self, forKey: .modifiers) ?? [])
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(Int(key), forKey: .key)
        try c.encode(orderedModifiers, forKey: .modifiers)
    }

    // MARK: - Display

    /// "⌃⌥N", "⇧⌘Space", "F5". `character` gives what the key types in the current keyboard layout (without
    /// modifiers); when it gives nothing printable, a US layout name is used. Special keys always use fixed names.
    public func display(character: (UInt16) -> String? = { _ in nil }) -> String {
        orderedModifiers.map(\.symbol).joined() + KeyShortcut.keyName(key, character: character)
    }

    /// The name shown for a key: fixed for special keys, else the layout's character (upper-cased), else US ANSI.
    public static func keyName(_ key: UInt16, character: (UInt16) -> String? = { _ in nil }) -> String {
        if let name = specialKeyNames[key] { return name }
        if let ch = character(key)?.trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters)), !ch.isEmpty {
            return ch.uppercased()
        }
        return usANSINames[key] ?? "Key \(key)"
    }

    /// The key's character, lower-cased, for matching the panel's own shortcuts.
    private static func baseCharacter(_ key: UInt16, _ character: (UInt16) -> String?) -> String? {
        if specialKeyNames[key] != nil { return nil }
        if let ch = character(key), !ch.isEmpty { return ch.lowercased() }
        return usANSINames[key]?.lowercased()
    }

    // MARK: - Validation

    /// Why a key press cannot be the global shortcut.
    public enum Problem: Equatable, Sendable {
        /// Only Shift, or no modifier at all, with a key that is not a function key.
        case needsModifier
        /// The panel uses this combination itself (`name` like "Undo").
        case usedByPanel(String)

        public var message: String {
            switch self {
            case .needsModifier: return "Add Control, Option or Command."
            case .usedByPanel(let what): return "The panel uses this for \(what)."
            }
        }
    }

    /// Nil when the shortcut can be the global one. `character` as in `display`, so a layout where Z sits elsewhere
    /// still finds the panel's ⌘Z.
    public static func problem(_ s: KeyShortcut, character: (UInt16) -> String? = { _ in nil }) -> Problem? {
        let strong: Set<Modifier> = [.control, .option, .command]
        if s.modifiers.isDisjoint(with: strong), !KeyCode.functionKeys.contains(s.key) { return .needsModifier }
        // The panel's own Command shortcuts (see KeyAction.from and AppDelegate.handleKey): as a global key they
        // would close the panel instead of doing their job (and be taken from every other app too).
        let ch = baseCharacter(s.key, character)
        let m = s.modifiers
        if m == [.command] || m == [.command, .shift] {
            if ch == "z" { return .usedByPanel("Undo") }
        }
        if m == [.command] {
            if ch == "w" { return .usedByPanel("Close") }
            if ch == "," { return .usedByPanel("Settings") }
            if ch == "a" { return .usedByPanel("Select All") }
        }
        if m == [.command, .shift], s.key == KeyCode.delete || s.key == KeyCode.forwardDelete {
            return .usedByPanel("Done All")
        }
        return nil
    }

    /// Modifier-only keys never make a shortcut on their own (they arrive as flag changes, not key presses).
    public static func isModifierKey(_ key: UInt16) -> Bool { (54...63).contains(key) }

    // MARK: - Key tables

    private static let specialKeyNames: [UInt16: String] = {
        var t: [UInt16: String] = [
            KeyCode.space: "Space", KeyCode.returnKey: "↩", KeyCode.keypadEnter: "⌤", KeyCode.tab: "⇥",
            KeyCode.delete: "⌫", KeyCode.forwardDelete: "⌦", KeyCode.escape: "⎋",
            KeyCode.left: "←", KeyCode.right: "→", KeyCode.up: "↑", KeyCode.down: "↓",
            KeyCode.home: "↖", KeyCode.end: "↘", KeyCode.pageUp: "⇞", KeyCode.pageDown: "⇟",
            KeyCode.help: "Help", 71: "⌧",
        ]
        for (i, code) in KeyCode.fKeys.enumerated() { t[code] = "F\(i + 1)" }
        return t
    }()

    private static let usANSINames: [UInt16: String] = [
        0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X", 8: "C", 9: "V", 10: "§", 11: "B", 12: "Q", 13: "W",
        14: "E", 15: "R", 16: "Y", 17: "T", 18: "1", 19: "2", 20: "3", 21: "4", 22: "6", 23: "5", 24: "=", 25: "9", 26: "7",
        27: "-", 28: "8", 29: "0", 30: "]", 31: "O", 32: "U", 33: "[", 34: "I", 35: "P", 37: "L", 38: "J", 39: "'", 40: "K",
        41: ";", 42: "\\", 43: ",", 44: "/", 45: "N", 46: "M", 47: ".", 50: "`",
        65: "Keypad .", 67: "Keypad *", 69: "Keypad +", 75: "Keypad /", 78: "Keypad -", 81: "Keypad =",
        82: "Keypad 0", 83: "Keypad 1", 84: "Keypad 2", 85: "Keypad 3", 86: "Keypad 4", 87: "Keypad 5", 88: "Keypad 6",
        89: "Keypad 7", 91: "Keypad 8", 92: "Keypad 9",
    ]
}

/// macOS virtual key codes used by name (Carbon's `kVK_*`, which NotriageCore does not import).
public enum KeyCode {
    public static let n: UInt16 = 45
    public static let returnKey: UInt16 = 36
    public static let tab: UInt16 = 48
    public static let space: UInt16 = 49
    public static let delete: UInt16 = 51
    public static let escape: UInt16 = 53
    public static let keypadEnter: UInt16 = 76
    public static let help: UInt16 = 114
    public static let home: UInt16 = 115
    public static let pageUp: UInt16 = 116
    public static let forwardDelete: UInt16 = 117
    public static let end: UInt16 = 119
    public static let pageDown: UInt16 = 121
    public static let left: UInt16 = 123
    public static let right: UInt16 = 124
    public static let down: UInt16 = 125
    public static let up: UInt16 = 126
    /// F1 ... F20, in order.
    public static let fKeys: [UInt16] = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111, 105, 107, 113, 106, 64, 79, 80, 90]
    public static let functionKeys = Set(fKeys)
}
