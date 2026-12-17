import Foundation
import Observation
import NotriageCore

/// The thread picker that "Address" opens over the list: a search field, one "New … thread" row per provider, then
/// the existing threads newest first, those in the entries' repository folders first under a small header.
/// Threads are listed (and searched) through `AgentServices`, off the main thread unless the services say otherwise.
@MainActor @Observable
final class AgentPicker {
    enum Row: Equatable, Identifiable {
        case new(AgentProvider)
        case header(String)
        case thread(AgentThread)
        var id: String {
            switch self {
            case .new(let p): return "new:" + p.rawValue
            case .header(let t): return "header:" + t
            case .thread(let t): return t.id
            }
        }
        var isSelectable: Bool { if case .header = self { return false }; return true }
    }

    /// The entries handed off (one card, or every set-aside entry), in display order.
    let keys: [String]
    /// What is being handed off, for the picker's title: the entry's title, or "3 updates".
    let subject: String
    let providers: [AgentProvider]
    /// Folders mapped to the entries' repositories: threads running in one of them come first.
    let matchFolders: [String]
    /// The header over those threads ("acme/web").
    let matchLabel: String
    private let fullText: Bool
    /// Existing threads resume where they were created (settings), so a Claude-app thread opens in the app.
    let resumeWhereCreated: Bool
    @ObservationIgnored private let services: AgentServices

    /// nil while the first listing runs.
    private(set) var threads: [AgentThread]?
    private(set) var query = ""
    /// The search results for `query` (empty query: unused).
    private(set) var results: [AgentThread] = []
    /// The query `results` belong to.
    private(set) var resultsQuery = ""
    private(set) var isSearching = false
    /// Index into `selectableRows`.
    private(set) var selection = 0
    /// Called with the row picked (Enter or a click).
    @ObservationIgnored var onPick: (Row) -> Void = { _ in }
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    @ObservationIgnored private var listTask: Task<Void, Never>?

    init(keys: [String], subject: String, providers: [AgentProvider], matchFolders: [String], matchLabel: String,
         fullText: Bool, resumeWhereCreated: Bool = true, services: AgentServices) {
        self.keys = keys
        self.subject = subject
        self.providers = providers
        self.matchFolders = matchFolders.map(Self.trimmed)
        self.matchLabel = matchLabel
        self.fullText = fullText
        self.resumeWhereCreated = resumeWhereCreated
        self.services = services
    }

    var isLoading: Bool { threads == nil }
    /// A spinner: the listing or a search is running.
    var isBusy: Bool { threads == nil || isSearching || (!query.isEmpty && resultsQuery != query) }

    // MARK: Rows

    /// What the list shows, top to bottom.
    var rows: [Row] {
        // Browsing: "New thread" rows first. Searching: the matches first and the "New" rows last, so Enter takes
        // the best match; while the results for the typed text are still pending, nothing is listed.
        let searching = !query.trimmingCharacters(in: .whitespaces).isEmpty
        if searching && resultsQuery != query { return [] }
        var out = searching ? [] : providers.map(Row.new)
        let list = searching ? results : (threads ?? [])
        let matched = list.filter(isInMatchFolder)
        let rest = list.filter { !isInMatchFolder($0) }
        if !matched.isEmpty {
            out.append(.header(matchLabel))
            out += matched.map(Row.thread)
            if !rest.isEmpty { out.append(.header("Other threads")) }
        }
        out += rest.map(Row.thread)
        if searching { out += providers.map(Row.new) }
        return out
    }

    var selectableRows: [Row] { rows.filter(\.isSelectable) }

    /// Where picking `row` sends the hand-off: a terminal, or (a Claude thread made in the Claude app) that app.
    func route(for row: Row) -> AgentRoute {
        switch row {
        case .thread(let t): return agentRoute(target: .existing(t), resumeWhereCreated: resumeWhereCreated)
        case .new, .header: return .terminal
        }
    }
    var selectedRow: Row? {
        let r = selectableRows
        return r.indices.contains(selection) ? r[selection] : nil
    }

    /// A search with no thread found (only the "New" rows are listed).
    var showsNoMatches: Bool { !query.isEmpty && resultsQuery == query && results.isEmpty && !isSearching }

    func isInMatchFolder(_ t: AgentThread) -> Bool {
        let cwd = Self.trimmed(t.cwd)
        return matchFolders.contains { cwd == $0 || cwd.hasPrefix($0 + "/") }
    }

    private static func trimmed(_ path: String) -> String {
        var p = path
        while p.count > 1 && p.hasSuffix("/") { p.removeLast() }
        return p
    }

    // MARK: Loading and searching

    /// Lists the threads (off the main thread unless the services are synchronous).
    func start() {
        let source = services.threads, providers = self.providers
        guard services.background else {
            take(source.list(providers: providers))
            return
        }
        listTask = Task { [weak self] in
            let list = await Task.detached(priority: .userInitiated) { source.list(providers: providers) }.value
            guard !Task.isCancelled else { return }
            self?.take(list)
        }
    }

    private func take(_ list: [AgentThread]) {
        threads = list.sorted { $0.updatedAt > $1.updatedAt }
        if !query.isEmpty { search(query, after: 0) }
        clampSelection()
    }

    /// Typing: the selection goes back to the top, the search runs after a short pause.
    func setQuery(_ text: String) {
        guard text != query else { return }
        query = text
        selection = 0
        searchTask?.cancel()
        searchTask = nil
        isSearching = false
        if text.trimmingCharacters(in: .whitespaces).isEmpty { results = []; resultsQuery = text; return }
        guard threads != nil else { return }   // searched when the listing arrives
        search(text, after: services.searchDebounce)
    }

    private func search(_ text: String, after delay: Double) {
        guard let threads else { return }
        let source = services.threads, fullText = self.fullText
        guard services.background else {
            results = source.search(threads, query: text, fullText: fullText)
            resultsQuery = text
            clampSelection()
            return
        }
        searchTask?.cancel()
        searchTask = Task { [weak self] in
            if delay > 0 { try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
            guard !Task.isCancelled, let self, self.query == text else { return }
            self.isSearching = true
            let found = await Task.detached(priority: .userInitiated) { source.search(threads, query: text, fullText: fullText) }.value
            guard !Task.isCancelled, self.query == text else { return }
            self.results = found
            self.resultsQuery = text
            self.isSearching = false
            self.clampSelection()
        }
    }

    /// The picker closed: nothing more arrives.
    func cancel() {
        listTask?.cancel()
        searchTask?.cancel()
    }

    // MARK: Keys and clicks

    func move(_ delta: Int) {
        let n = selectableRows.count
        guard n > 0 else { return }
        selection = max(0, min(n - 1, selection + delta))
    }

    func select(_ row: Row) {
        if let i = selectableRows.firstIndex(of: row) { selection = i }
    }

    func pickSelected() {
        if let row = selectedRow { onPick(row) }
    }

    func pick(_ row: Row) {
        guard row.isSelectable else { return }
        select(row)
        onPick(row)
    }

    private func clampSelection() {
        let n = selectableRows.count
        selection = n == 0 ? 0 : min(selection, n - 1)
    }
}

/// The keys the picker takes while it is open; everything else goes to its search field.
enum PickerKeys {
    static func from(keyCode: UInt16, command: Bool, control: Bool, option: Bool) -> KeyAction? {
        if command || option { return nil }
        if control {
            // Control-N / Control-P move, as in many pickers.
            switch keyCode {
            case 45: return .down
            case 35: return .up
            default: return nil
            }
        }
        switch keyCode {
        case 126: return .up
        case 125: return .down
        case 36, 76: return .enter
        case 53: return .escape
        default: return nil
        }
    }
}
