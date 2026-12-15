import AppKit
import Carbon.HIToolbox
import Observation
import NotriageCore

/// One registered Carbon hotkey. RegisterEventHotKey needs no accessibility permission.
@MainActor
final class HotKey: HotKeyHandle {
    private var hotKeyRef: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?
    private let action: @MainActor () -> Void

    /// Returns nil when the combination is taken by another app or cannot be registered.
    init?(keyCode: UInt32, modifiers: UInt32, action: @escaping @MainActor () -> Void) {
        self.action = action
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let me = Unmanaged.passUnretained(self).toOpaque()
        let installed = InstallEventHandler(GetApplicationEventTarget(), { _, _, userData in
            guard let userData else { return OSStatus(eventNotHandledErr) }
            let hotKey = Unmanaged<HotKey>.fromOpaque(userData).takeUnretainedValue()
            // Carbon delivers application events on the main thread.
            MainActor.assumeIsolated { hotKey.action() }
            return noErr
        }, 1, &spec, me, &handlerRef)
        guard installed == noErr else { return nil }
        let id = EventHotKeyID(signature: OSType(0x4e54_5247), id: 1)   // "NTRG"
        let registered = RegisterEventHotKey(keyCode, modifiers, id, GetApplicationEventTarget(), 0, &hotKeyRef)
        guard registered == noErr else {
            if let handlerRef { RemoveEventHandler(handlerRef) }
            handlerRef = nil
            return nil
        }
    }

    func unregister() {
        if let hotKeyRef { UnregisterEventHotKey(hotKeyRef) }
        if let handlerRef { RemoveEventHandler(handlerRef) }
        hotKeyRef = nil
        handlerRef = nil
    }
}

// MARK: - Registration

/// A registered global shortcut, until `unregister()`.
@MainActor protocol HotKeyHandle: AnyObject {
    func unregister()
}

/// Registers global shortcuts. The app uses Carbon; the self check and renders use a fake, so nothing global is registered.
@MainActor protocol HotKeyRegistrar: AnyObject {
    /// Nil when the shortcut could not be registered (typically: another app owns it).
    func register(_ shortcut: KeyShortcut, action: @escaping @MainActor () -> Void) -> HotKeyHandle?
}

@MainActor final class CarbonHotKeyRegistrar: HotKeyRegistrar {
    func register(_ shortcut: KeyShortcut, action: @escaping @MainActor () -> Void) -> HotKeyHandle? {
        HotKey(keyCode: UInt32(shortcut.key), modifiers: ShortcutKeys.carbonModifiers(shortcut.modifiers), action: action)
    }
}

/// Registers nothing and always succeeds (renders, and the settings controller before the app sets the real one up).
@MainActor final class InertHotKeyRegistrar: HotKeyRegistrar {
    private final class Handle: HotKeyHandle { func unregister() {} }
    var fails = false
    init(fails: Bool = false) { self.fails = fails }
    func register(_ shortcut: KeyShortcut, action: @escaping @MainActor () -> Void) -> HotKeyHandle? { fails ? nil : Handle() }
}

/// The panel's global shortcut, kept in line with the setting: a change unregisters the old one and registers the new
/// one at once. While the shortcut field records, the shortcut is suspended (unregistered) so pressing it records
/// instead of toggling the panel; `resume()` registers whatever the setting is then.
@MainActor @Observable
final class HotKeyController {
    enum Status: Equatable {
        /// No shortcut is set.
        case none
        /// Registered and working.
        case active
        /// Not registered while the shortcut field records.
        case suspended
        /// RegisterEventHotKey refused it: another app (or the system) uses it.
        case failed
        /// The stored shortcut is not allowed (e.g. hand-edited to a plain letter): not registered.
        case invalid(KeyShortcut.Problem)
    }

    private(set) var shortcut: KeyShortcut?
    private(set) var status: Status = .none
    private(set) var isSuspended = false

    @ObservationIgnored private let registrar: HotKeyRegistrar
    @ObservationIgnored private let action: @MainActor () -> Void
    @ObservationIgnored private var handle: HotKeyHandle?
    @ObservationIgnored private let character: (UInt16) -> String?

    init(registrar: HotKeyRegistrar, character: @escaping (UInt16) -> String? = ShortcutKeys.layoutCharacter,
         action: @escaping @MainActor () -> Void = {}) {
        self.registrar = registrar
        self.character = character
        self.action = action
    }

    /// One line for under the shortcut field, when something is wrong.
    var warning: String? {
        switch status {
        case .failed: return "Another app already uses this shortcut."
        case .invalid(let p): return p.message
        case .none, .active, .suspended: return nil
        }
    }

    var isRegistered: Bool { handle != nil }

    /// Makes `shortcut` the global shortcut: the old one is unregistered and the new one registered (unless suspended).
    /// The same shortcut again changes nothing, except that a failed registration is tried again.
    func apply(_ new: KeyShortcut?) {
        if new == shortcut, status != .failed { return }
        shortcut = new
        reregister()
    }

    func suspend() {
        guard !isSuspended else { return }
        isSuspended = true
        reregister()
    }

    func resume() {
        guard isSuspended else { return }
        isSuspended = false
        reregister()
    }

    private func reregister() {
        handle?.unregister()
        handle = nil
        guard let shortcut else { status = .none; return }
        if let problem = KeyShortcut.problem(shortcut, character: character) { status = .invalid(problem); return }
        if isSuspended { status = .suspended; return }
        let action = action
        handle = registrar.register(shortcut) { action() }
        status = handle == nil ? .failed : .active
        if handle == nil { NSLog("Notriage: could not register the global shortcut %@", ShortcutKeys.display(shortcut)) }
    }
}

// MARK: - Keys

/// Mapping between AppKit's modifier flags, the stored modifiers and Carbon's, and the key names shown.
enum ShortcutKeys {
    static func modifiers(_ flags: NSEvent.ModifierFlags) -> Set<KeyShortcut.Modifier> {
        var out: Set<KeyShortcut.Modifier> = []
        if flags.contains(.control) { out.insert(.control) }
        if flags.contains(.option) { out.insert(.option) }
        if flags.contains(.shift) { out.insert(.shift) }
        if flags.contains(.command) { out.insert(.command) }
        return out
    }

    static func flags(_ modifiers: Set<KeyShortcut.Modifier>) -> NSEvent.ModifierFlags {
        var out: NSEvent.ModifierFlags = []
        if modifiers.contains(.control) { out.insert(.control) }
        if modifiers.contains(.option) { out.insert(.option) }
        if modifiers.contains(.shift) { out.insert(.shift) }
        if modifiers.contains(.command) { out.insert(.command) }
        return out
    }

    static func carbonModifiers(_ modifiers: Set<KeyShortcut.Modifier>) -> UInt32 {
        var out = 0
        if modifiers.contains(.control) { out |= controlKey }
        if modifiers.contains(.option) { out |= optionKey }
        if modifiers.contains(.shift) { out |= shiftKey }
        if modifiers.contains(.command) { out |= cmdKey }
        return UInt32(out)
    }

    static func modifiers(carbon: UInt32) -> Set<KeyShortcut.Modifier> {
        var out: Set<KeyShortcut.Modifier> = []
        let c = Int(carbon)
        if c & controlKey != 0 { out.insert(.control) }
        if c & optionKey != 0 { out.insert(.option) }
        if c & shiftKey != 0 { out.insert(.shift) }
        if c & cmdKey != 0 { out.insert(.command) }
        return out
    }

    /// "⌃⌥N" with the current keyboard layout's character for the key; "None" for no shortcut.
    static func display(_ shortcut: KeyShortcut?) -> String {
        shortcut?.display(character: layoutCharacter) ?? "None"
    }

    /// What `keyCode` types in the current keyboard layout without modifiers (UCKeyTranslate), or nil.
    static func layoutCharacter(_ keyCode: UInt16) -> String? {
        let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue()
        var data = source.flatMap { TISGetInputSourceProperty($0, kTISPropertyUnicodeKeyLayoutData) }
        if data == nil {
            // Input methods (e.g. Japanese) have no layout data; the ASCII-capable layout behind them does.
            let ascii = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue()
            data = ascii.flatMap { TISGetInputSourceProperty($0, kTISPropertyUnicodeKeyLayoutData) }
        }
        guard let data else { return nil }
        let layoutData = Unmanaged<CFData>.fromOpaque(data).takeUnretainedValue() as Data
        return layoutData.withUnsafeBytes { raw -> String? in
            guard let layout = raw.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return nil }
            var deadKeys: UInt32 = 0
            var chars = [UniChar](repeating: 0, count: 4)
            var length = 0
            let status = UCKeyTranslate(layout, keyCode, UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                                        OptionBits(kUCKeyTranslateNoDeadKeysBit), &deadKeys, chars.count, &length, &chars)
            guard status == noErr, length > 0 else { return nil }
            let s = String(utf16CodeUnits: chars, count: length)
            return s.unicodeScalars.allSatisfy({ CharacterSet.controlCharacters.contains($0) }) ? nil : s
        }
    }
}
