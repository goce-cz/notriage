import AppKit
import SwiftUI
import NotriageCore

/// A native editable combo box (NSComboBox) for the AI model: type any name, or pick from the drop-down.
/// The drop-down shows each choice's name; picking one puts its value in the field ("Default" has the empty value,
/// so the field shows its placeholder). A typed choice name is taken as that choice's value when editing ends.
struct ModelComboBox: NSViewRepresentable {
    @Binding var text: String
    var choices: [AIModelChoice]
    var placeholder: String

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSComboBox {
        let box = NSComboBox()
        box.usesDataSource = false
        box.completes = true
        box.isEditable = true
        box.numberOfVisibleItems = 10
        box.delegate = context.coordinator
        box.addItems(withObjectValues: choices.map(\.name))
        box.stringValue = text
        box.setAccessibilityLabel("Model")
        apply(enabled: context.environment.isEnabled, to: box)
        return box
    }

    func updateNSView(_ box: NSComboBox, context: Context) {
        context.coordinator.parent = self
        let names = choices.map(\.name)
        if box.objectValues.compactMap({ $0 as? String }) != names {
            box.removeAllItems()
            box.addItems(withObjectValues: names)
        }
        apply(enabled: context.environment.isEnabled, to: box)
        // Not while the user is typing in it: a reset would move the caret.
        if box.currentEditor() == nil, box.stringValue != text { box.stringValue = text }
    }

    private func apply(enabled: Bool, to box: NSComboBox) {
        if box.isEnabled != enabled { box.isEnabled = enabled }
        // A disabled combo box draws its placeholder twice, a little apart (seen offscreen); a disabled one shows none.
        let wanted = enabled ? placeholder : nil
        if box.placeholderString != wanted { box.placeholderString = wanted }
    }

    @MainActor
    final class Coordinator: NSObject, NSComboBoxDelegate {
        var parent: ModelComboBox
        init(_ parent: ModelComboBox) { self.parent = parent }

        func controlTextDidChange(_ note: Notification) {
            guard let box = note.object as? NSComboBox else { return }
            parent.text = box.stringValue
        }

        /// A choice's name typed (or completed) in full becomes its value.
        func controlTextDidEndEditing(_ note: Notification) {
            guard let box = note.object as? NSComboBox else { return }
            let value = SettingsUI.modelValue(box.stringValue, choices: parent.choices)
            if value != box.stringValue { box.stringValue = value }
            parent.text = value
        }

        func comboBoxSelectionDidChange(_ note: Notification) {
            guard let box = note.object as? NSComboBox else { return }
            let i = box.indexOfSelectedItem
            guard parent.choices.indices.contains(i) else { return }
            let value = parent.choices[i].value
            parent.text = value
            // The combo box writes the picked name into the field after this notification; put the value there instead.
            DispatchQueue.main.async {
                box.stringValue = value
                let j = box.indexOfSelectedItem
                if j >= 0 { box.deselectItem(at: j) }
            }
        }
    }
}
