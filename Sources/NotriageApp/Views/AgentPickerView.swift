import AppKit
import SwiftUI
import NotriageCore

/// The thread picker of "Address", drawn over the list: what is handed off, a search field (focused at once), then
/// the rows. Keys come through the model (arrows, Enter, Esc); typing goes to the field; a click on a row picks it.
struct AgentPickerView: View {
    let picker: AgentPicker
    let now: Date
    /// false for offscreen rendering: no AppKit field or spinner (they cannot be drawn there), no ScrollView.
    var interactive = true
    @Environment(\.palette) private var p

    static let listHeight: CGFloat = 340

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Address with agent").font(.system(size: 11, weight: .semibold)).foregroundStyle(p.t2)
                Text(picker.subject).font(.system(size: 14, weight: .medium)).foregroundStyle(p.t1)
                    .lineLimit(1).truncationMode(.tail)
            }
            .padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 10)
            searchRow
                .padding(.horizontal, 10).padding(.bottom, 8)
            Rectangle().fill(p.line).frame(height: 1)
            if interactive {
                ScrollViewReader { proxy in
                    ScrollView(.vertical) { rows.padding(.vertical, 6) }
                        .frame(height: Self.listHeight)
                        .onChange(of: picker.selection) { _, _ in
                            if let row = picker.selectedRow { proxy.scrollTo(row.id) }
                        }
                }
            } else {
                rows.padding(.vertical, 6).frame(height: Self.listHeight, alignment: .top).clipped()
            }
        }
        .background(p.bg)
    }

    private var searchRow: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").font(.system(size: 12)).foregroundStyle(p.t2)
            if interactive {
                PickerSearchField(text: picker.query, onChange: { picker.setQuery($0) })
                    .frame(height: 20)
            } else {
                // Offscreen: the field drawn as text (an AppKit field cannot be rendered there).
                Text(picker.query.isEmpty ? "Search threads" : picker.query)
                    .font(.system(size: 14)).foregroundStyle(picker.query.isEmpty ? p.t2 : p.t1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if picker.isBusy {
                if interactive { ProgressView().controlSize(.small) } else { Text("…").foregroundStyle(p.t2) }
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 8).fill(p.sel))
    }

    private var rows: some View {
        let selected = picker.selectedRow
        return VStack(alignment: .leading, spacing: 1) {
            ForEach(picker.rows) { row in
                rowView(row, isSelected: row == selected).id(row.id)
            }
            if picker.isLoading {
                Text("Listing threads…").font(.system(size: 12)).foregroundStyle(p.t2)
                    .padding(.horizontal, 16).padding(.vertical, 10)
            } else if picker.showsNoMatches {
                Text("No threads match").font(.system(size: 12)).foregroundStyle(p.t2)
                    .padding(.horizontal, 16).padding(.vertical, 10)
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    @ViewBuilder private func rowView(_ row: AgentPicker.Row, isSelected: Bool) -> some View {
        switch row {
        case .header(let title):
            Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(p.t2)
                .padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 3)
        case .new(let provider):
            line(isSelected: isSelected, row: row) {
                ProviderMark(provider: provider)
                Image(systemName: "plus").font(.system(size: 10, weight: .bold)).foregroundStyle(p.t2)
                Text(provider.newThreadTitle).font(.system(size: 13, weight: .medium)).foregroundStyle(p.t1)
                Spacer(minLength: 8)
                Text(picker.matchFolders.first.map { "in " + shortFolder($0) } ?? "choose a folder")
                    .font(.system(size: 12)).foregroundStyle(p.t2).lineLimit(1).truncationMode(.middle)
            }
        case .thread(let t):
            line(isSelected: isSelected, row: row) {
                ProviderMark(provider: t.provider)
                Text(t.title).font(.system(size: 13)).foregroundStyle(p.t1).lineLimit(1).truncationMode(.tail)
                    .help(t.title)
                if picker.route(for: row) == .desktopApp { DesktopAppNote() }
                Spacer(minLength: 8)
                Text(shortFolder(t.cwd)).font(.system(size: 12)).foregroundStyle(p.t2)
                    .lineLimit(1).truncationMode(.middle).frame(maxWidth: 170, alignment: .trailing)
                    .help(t.cwd)
                Text(relativeAge(t.updatedAt, now: now)).font(.system(size: 12)).monospacedDigit().foregroundStyle(p.t2)
                    .frame(width: 70, alignment: .trailing)
            }
        }
    }

    private func line<C: View>(isSelected: Bool, row: AgentPicker.Row, @ViewBuilder _ content: () -> C) -> some View {
        HStack(spacing: 8) { content() }
            .padding(.vertical, 6).padding(.horizontal, 10)
            .background(RoundedRectangle(cornerRadius: 7).fill(isSelected ? p.sel : Color.clear))
            .padding(.horizontal, 6)
            .contentShape(Rectangle())
            .onTapGesture { picker.pick(row) }
    }
}

/// A thread that opens in the Claude app (it was created there): a quiet window glyph and "app", in the row's
/// muted metadata.
struct DesktopAppNote: View {
    static let text = "app"
    @Environment(\.palette) private var p

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: "macwindow").font(.system(size: 9, weight: .medium))
            Text(Self.text).font(.system(size: 11))
        }
        .foregroundStyle(p.t2)
        .fixedSize()
        .help("Created in the Claude app: opens there, with the message copied to paste")
    }
}

/// The provider's small mark: the icon of its desktop app when that is installed (read from the app at run time,
/// nothing is bundled), else a glyph: Claude a warm asterisk, Codex a code glyph.
struct ProviderMark: View {
    let provider: AgentProvider
    @Environment(\.palette) private var p

    var body: some View {
        Group {
            if let icon = ProviderAppIcon.icon(for: provider) {
                Image(nsImage: icon).resizable().interpolation(.high).frame(width: 18, height: 18)
            } else {
                Image(systemName: provider == .claude ? "asterisk" : "chevron.left.forwardslash.chevron.right")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(provider == .claude ? Color(hex: 0xd97757) : p.t1)
                    .frame(width: 18, height: 18)
                    .background(RoundedRectangle(cornerRadius: 5).fill(p.chip))
            }
        }
        .help(provider.displayName)
    }
}

/// The installed desktop app's icon per provider, looked up once.
@MainActor
enum ProviderAppIcon {
    private static var cache: [AgentProvider: NSImage?] = [:]
    private static let bundleIDs: [AgentProvider: [String]] = [
        .claude: ["com.anthropic.claudefordesktop"],
        .codex: ["com.openai.codex", "com.openai.chat"],
    ]

    static func icon(for provider: AgentProvider) -> NSImage? {
        if let hit = cache[provider] { return hit }
        var found: NSImage?
        for id in bundleIDs[provider] ?? [] {
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
                found = NSWorkspace.shared.icon(forFile: url.path)
                break
            }
        }
        cache[provider] = found
        return found
    }
}

/// A borderless AppKit text field that takes the keyboard as soon as it is in a window. The panel's key handler sees
/// keys first and keeps the arrows, Enter and Esc; everything else is typed here.
struct PickerSearchField: NSViewRepresentable {
    let text: String
    var onChange: (String) -> Void

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var onChange: (String) -> Void
        init(onChange: @escaping (String) -> Void) { self.onChange = onChange }
        func controlTextDidChange(_ note: Notification) {
            guard let field = note.object as? NSTextField else { return }
            onChange(field.stringValue)
        }
    }

    final class Field: NSTextField {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.window === window else { return }
                window.makeFirstResponder(self)
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(onChange: onChange) }

    func makeNSView(context: Context) -> NSTextField {
        let field = Field()
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 14)
        field.placeholderString = "Search threads"
        field.lineBreakMode = .byTruncatingTail
        field.cell?.usesSingleLineMode = true
        field.delegate = context.coordinator
        field.stringValue = text
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.onChange = onChange
        if field.stringValue != text && field.currentEditor() == nil { field.stringValue = text }
    }
}
