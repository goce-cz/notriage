import Foundation
import NotriageCore

/// "Back from snooze": the clock mark on a card whose snooze ran out on its own, through the model with a clock that
/// moves, a real SQLite store (in a temporary folder) and a restart.
extension SelfCheck {
    static func snoozeReturnChecks() {
        snoozeReturnModel()
        snoozeReturnWokenEarly()
    }

    private final class Clock { var now = DemoData.now }

    private static func snoozeModel(_ clock: Clock, store: StateStore, data: PanelData = DemoData.panelData) -> PanelModel {
        var settings = DemoData.aiSettings
        settings.ai.provider = .off
        let m = DemoData.makeModel(settings: settings, store: store, clock: { clock.now })
        m.apply(data)
        m.panelDidOpen()
        return m
    }

    /// The panel closed and opened again: what a snooze running out while it was closed looks like.
    private static func reopen(_ m: PanelModel) { m.panelDidClose(); m.panelDidOpen() }

    private static func snoozeReturnModel() {
        let key = "acme/infra#317"
        let snoozedAt = DemoData.at(1, "14:10"), until = DemoData.at(0, "09:00")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("notriage-selfcheck-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("state.sqlite").path
        guard let store = try? SQLiteStore(path: path) else { check(false, "back: a temporary store"); return }
        let clock = Clock()
        clock.now = snoozedAt
        let m = snoozeModel(clock, store: store)
        check(m.snoozeReturn(key) == nil, "back: nothing before any snooze")
        _ = try? m.agentSnooze([key], until: .until(until))
        check(!m.entries(.team).contains { $0.key == key } && m.snoozeReturn(key) == nil, "back: snoozed, hidden, no mark")
        clock.now = DemoData.at(0, "08:30"); reopen(m)
        check(!m.entries(.team).contains { $0.key == key } && m.snoozeReturn(key) == nil, "back: still snoozed before the wake time")
        clock.now = DemoData.now; reopen(m)
        let expected = SnoozeReturn(snoozedAt: snoozedAt, until: until)
        check(m.entries(.team).contains { $0.key == key } && m.snoozeReturn(key) == expected, "back: the snooze ran out, the mark shows")
        check(m.entries(.team).filter { $0.key != key }.allSatisfy { m.snoozeReturn($0.key) == nil }, "back: only on that card")
        let stored = (try? store.get(key)) ?? nil
        check(stored?.snoozedUntil == until && stored?.snoozedAt == snoozedAt, "back: the expired snooze stays in the store")
        reopen(m)
        check(m.snoozeReturn(key) == expected, "back: closing and opening the panel keeps it")
        // a restart: a new model over the same file
        guard let store2 = try? SQLiteStore(path: path) else { check(false, "back: the store reopens"); return }
        let r = snoozeModel(clock, store: store2)
        check(r.snoozeReturn(key) == expected, "back: kept across a restart")
        check((try? r.agentList(tab: .team, includeSnoozed: false))?.entries.first { $0.key == key }?.backFromSnooze == true
              && (try? r.agentList(tab: .team, includeSnoozed: false))?.entries.filter(\.backFromSnooze).count == 1,
              "back: MCP lists it as back_from_snooze")
        check((try? r.agentEntry(key))??.entry.backFromSnooze == true, "back: MCP get_entry too")
        // the viewer's own activity after the wake keeps it; someone else's removes it
        var data = DemoData.panelData
        data.timelines[key, default: []].append(TimelineEvent(id: "own", kind: .comment, actor: DemoData.viewer, at: DemoData.at(0, "12:00"), body: "on it"))
        r.apply(data)
        check(r.snoozeReturn(key) == expected, "back: the viewer's own comment keeps it")
        data.timelines[key, default: []].append(TimelineEvent(id: "other", kind: .comment, actor: "jsoukup", at: DemoData.at(0, "12:30"), body: "ping"))
        r.apply(data)
        check(r.snoozeReturn(key) == nil && r.entries(.team).contains { $0.key == key }, "back: someone else's comment after the wake removes it")
        r.apply(DemoData.panelData)
        check(r.snoozeReturn(key) == expected, "back: (that comment gone again in the data: back)")
        // done removes it; undo brings it back
        r.selectTab(.team); r.select(key)
        r.handle(.delete)
        check(r.snoozeReturn(key) == nil, "back: done removes it")
        r.handle(.undo)
        check(r.snoozeReturn(key) == expected, "back: undo of the done brings it back")
        // a long swipe left (done) removes it as well
        r.select(key); r.dragBegan(key); r.dragChanged(key, translation: -500); r.dragEnded(key, translation: -500)
        check(r.states[key]?.doneAt == DemoData.now && r.snoozeReturn(key) == nil, "back: a long swipe left is done, no mark")
        r.handle(.undo)
        // snoozing again removes it (and once that runs out, the mark is the new snooze's)
        r.select(key); r.handle(.right); r.handle(.enter)
        let again = r.states[key]
        check(again?.snoozedAt == DemoData.now && r.snoozeReturn(key) == nil, "back: snoozed again, no mark")
        if let wake = again?.snoozedUntil {
            clock.now = wake.addingTimeInterval(60); reopen(r)
            check(r.snoozeReturn(key) == SnoozeReturn(snoozedAt: DemoData.now, until: wake), "back: the new snooze ran out, its own mark")
            clock.now = DemoData.now; reopen(r)
        }
        r.handle(.undo)
        check(r.snoozeReturn(key) == expected, "back: undo of the snooze brings the old mark back")
    }

    /// Woken early by a review request for the viewer while snoozed: never the mark.
    private static func snoozeReturnWokenEarly() {
        let key = "acme/infra#317"
        var data = DemoData.panelData
        if let i = data.snapshot.items.firstIndex(where: { $0.key == key }) {
            data.snapshot.items[i].reviewRequests.append(ReviewRequest(user: DemoData.viewer, at: DemoData.at(0, "08:00")))
        }
        let clock = Clock()
        clock.now = DemoData.at(1, "14:10")
        let m = snoozeModel(clock, store: InMemoryStore(), data: data)
        _ = try? m.agentSnooze([key], until: .until(DemoData.at(0, "09:00")))
        check(!m.entries(.team).contains { $0.key == key }, "woken: hidden while snoozed, before the request")
        // (The demo's hide leaves the wake rules out, so the card is not shown early here; `applyState` and its
        // tests cover that. What matters is that the mark never comes.)
        clock.now = DemoData.at(0, "08:30"); reopen(m)
        check(m.snoozeReturn(key) == nil, "woken: no mark before the wake time")
        clock.now = DemoData.now; reopen(m)
        check(m.snoozeReturn(key) == nil, "woken: still no mark after the wake time has passed")
    }
}
