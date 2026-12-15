import AppKit
import SwiftUI
import NotriageCore

/// What a key press does while the shortcut field records. Pure, so the self check can exercise it.
enum ShortcutRecording {
    enum Outcome: Equatable {
        /// Plain Esc: stop recording, keep the shortcut.
        case cancel
        /// Plain Delete or Forward Delete: no shortcut.
        case clear
        /// This becomes the shortcut.
        case record(KeyShortcut)
        /// Not allowed; keep recording and show why.
        case reject(KeyShortcut.Problem)
        /// A modifier key on its own: keep waiting.
        case ignore
    }

    static func outcome(keyCode: UInt16, modifiers: Set<KeyShortcut.Modifier>,
                        character: (UInt16) -> String? = { _ in nil }) -> Outcome {
        if KeyShortcut.isModifierKey(keyCode) { return .ignore }
        let strong = !modifiers.isDisjoint(with: [.control, .option, .command])
        if !strong, keyCode == KeyCode.escape { return .cancel }
        if !strong, keyCode == KeyCode.delete || keyCode == KeyCode.forwardDelete { return .clear }
        let candidate = KeyShortcut(key: keyCode, modifiers: modifiers)
        if let problem = KeyShortcut.problem(candidate, character: character) { return .reject(problem) }
        return .record(candidate)
    }

    /// The field's text while recording: the modifiers held so far, or the prompt.
    static func prompt(held: Set<KeyShortcut.Modifier>) -> String {
        held.isEmpty ? "Type shortcut…" : held.sorted().map(\.symbol).joined() + "…"
    }
}

/// The shortcut field: shows the shortcut; a click (or Space / Return while focused) starts recording.
struct ShortcutRecorder: NSViewRepresentable {
    var text: String
    var isPlaceholder: Bool
    /// Draw as recording without taking focus (renders only).
    var previewRecording = false
    var onRecordingChange: (Bool) -> Void
    var onOutcome: (ShortcutRecording.Outcome) -> Void

    func makeNSView(context: Context) -> ShortcutRecorderView {
        let v = ShortcutRecorderView()
        updateNSView(v, context: context)
        return v
    }

    func updateNSView(_ v: ShortcutRecorderView, context: Context) {
        v.text = text
        v.isPlaceholder = isPlaceholder
        v.previewRecording = previewRecording
        v.onRecordingChange = onRecordingChange
        v.onOutcome = onOutcome
        v.needsDisplay = true
    }
}

/// A focusable view that records the next key combination. It takes key presses through `keyDown` and, so Command
/// combinations reach it before the menu, `performKeyEquivalent`; `flagsChanged` shows the modifiers held so far.
/// Recording ends on a recorded shortcut, Esc, Delete, a click on the field, losing focus, the window losing key
/// status or the view leaving its window.
final class ShortcutRecorderView: NSView {
    var text = "" { didSet { if text != oldValue { needsDisplay = true } } }
    var isPlaceholder = false
    var previewRecording = false
    var onRecordingChange: (Bool) -> Void = { _ in }
    var onOutcome: (ShortcutRecording.Outcome) -> Void = { _ in }

    private(set) var isRecording = false
    private var held: Set<KeyShortcut.Modifier> = []
    private var resignObserver: NSObjectProtocol?

    override var intrinsicContentSize: NSSize { NSSize(width: 130, height: 22) }
    override var acceptsFirstResponder: Bool { true }
    override var canBecomeKeyView: Bool { true }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 5, yRadius: 5).fill() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel("Global shortcut")
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    // MARK: Recording

    private func start() {
        guard !isRecording else { return }
        window?.makeFirstResponder(self)
        isRecording = true
        held = []
        onRecordingChange(true)
        needsDisplay = true
    }

    private func stop() {
        guard isRecording else { return }
        isRecording = false
        held = []
        onRecordingChange(false)
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        if isRecording { stop() } else { start() }
    }

    override func keyDown(with event: NSEvent) {
        guard isRecording else {
            // Space or Return on the focused field starts recording, like pressing a button.
            if event.keyCode == KeyCode.space || event.keyCode == KeyCode.returnKey,
               event.modifierFlags.intersection([.command, .control, .option]).isEmpty {
                start()
            } else {
                super.keyDown(with: event)
            }
            return
        }
        handle(event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard isRecording, window?.firstResponder === self, event.type == .keyDown else { return super.performKeyEquivalent(with: event) }
        handle(event)
        return true
    }

    override func flagsChanged(with event: NSEvent) {
        guard isRecording else { return super.flagsChanged(with: event) }
        held = ShortcutKeys.modifiers(event.modifierFlags.intersection(.deviceIndependentFlagsMask))
        needsDisplay = true
    }

    private func handle(_ event: NSEvent) {
        if event.isARepeat { return }
        let mods = ShortcutKeys.modifiers(event.modifierFlags.intersection(.deviceIndependentFlagsMask))
        let outcome = ShortcutRecording.outcome(keyCode: event.keyCode, modifiers: mods, character: ShortcutKeys.layoutCharacter)
        switch outcome {
        case .ignore: return
        case .reject:
            onOutcome(outcome)
        case .cancel, .clear, .record:
            // Report first, so the setting changes while the hotkey is still suspended; stop() then resumes it.
            onOutcome(outcome)
            stop()
        }
    }

    override func resignFirstResponder() -> Bool {
        stop()
        needsDisplay = true
        return super.resignFirstResponder()
    }

    override func becomeFirstResponder() -> Bool {
        needsDisplay = true
        return super.becomeFirstResponder()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { stop() }
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        resignObserver = nil
        if let newWindow {
            resignObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: newWindow,
                                                                    queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.stop() }
            }
        }
        super.viewWillMove(toWindow: newWindow)
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        let recording = isRecording || previewRecording
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let path = NSBezierPath(roundedRect: rect, xRadius: 5, yRadius: 5)
        NSColor.controlBackgroundColor.setFill()
        path.fill()
        if recording {
            NSColor.controlAccentColor.withAlphaComponent(0.12).setFill()
            path.fill()
            let ring = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 4.5, yRadius: 4.5)
            ring.lineWidth = 2
            NSColor.controlAccentColor.setStroke()
            ring.stroke()
        } else {
            NSColor.separatorColor.setStroke()
            path.lineWidth = 1
            path.stroke()
        }
        let label: String
        let color: NSColor
        if recording {
            label = ShortcutRecording.prompt(held: held)
            color = held.isEmpty ? .secondaryLabelColor : .labelColor
        } else {
            label = text
            color = isPlaceholder ? .tertiaryLabelColor : .labelColor
        }
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.lineBreakMode = .byTruncatingTail
        let font = recording || isPlaceholder ? NSFont.systemFont(ofSize: NSFont.systemFontSize)
            : NSFont.systemFont(ofSize: NSFont.systemFontSize, weight: .medium)
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .paragraphStyle: style]
        let size = (label as NSString).size(withAttributes: attrs)
        let textRect = NSRect(x: 4, y: (bounds.height - size.height) / 2, width: bounds.width - 8, height: size.height)
        (label as NSString).draw(in: textRect, withAttributes: attrs)
    }

    override var isFlipped: Bool { true }
}
