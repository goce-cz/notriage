import Foundation
import NotriageCore

/// The Reviewed tab in the panel: what is in it, done and what brings an entry back, snooze, marks, undo, set-aside,
/// the setting, and the agent's view of it. Demo data only.
extension SelfCheck {
    static func reviewedChecks() {
        let m = DemoData.makeModel()
        m.apply(DemoData.panelData)
        m.panelDidOpen()
        let a = "acme/api#905", b = "acme/web#1469"
        func keys() -> [String] { m.entries(.reviewed).map(\.key) }
        let start = m.states

        // Contents, order, reasons.
        check(m.tabs == [.direct, .team, .reviewed, .mine, .assigned, .mention], "reviewed: the tab is after Team")
        m.selectTab(.team); m.handle(.nextTab)
        check(m.ui.tab == .reviewed && m.ui.selected == a, "reviewed: Tab goes there from Team")
        check(keys() == [a, b], "reviewed: demo entries \(keys())")
        check(m.entries(.reviewed).map(\.reason) == ["lhorak replied in your thread", "2 new comments since your review"], "reviewed: reasons, the bot not counted")
        check(m.entries(.direct).contains { $0.key == "acme/web#1482" } && m.entries(.assigned).contains { $0.key == "acme/api#870" },
              "reviewed: a re-requested one stays in Asked of you, one with nothing new in Assigned")
        check(!m.timeline(for: m.entries(.reviewed)[0]).isEmpty, "reviewed: the card has its timeline")
        var opened: [String] = []
        m.onOpenURL = { opened.append($0) }
        m.handle(.enter)
        check(opened == ["https://github.com/acme/api/pull/905"], "reviewed: Enter opens")

        // Done, undo, tab done, marks, snooze.
        m.handle(.delete)
        check(keys() == [b] && m.states[a]?.doneAt == DemoData.now && m.ui.selected == b, "reviewed: Backspace")
        m.handle(.undo)
        check(keys() == [a, b] && m.states.filter { $0.key != a } == start.filter { $0.key != a } && m.states[a]?.doneAt == nil && m.ui.selected == a, "reviewed: undo")
        m.handle(.markAll); m.handle(.delete)
        check(keys().isEmpty && m.ui.tab == .reviewed, "reviewed: marked entries done")
        m.handle(.undo); m.handle(.escape)
        m.handle(.doneTab)
        check(keys().isEmpty && m.entries(.team).count == 7, "reviewed: all done in the tab only")
        m.handle(.undo)
        m.select(b); m.handle(.right); m.handle(.enter)
        check(keys() == [a] && m.states[b]?.snoozedUntil != nil, "reviewed: snooze")
        m.handle(.undo)

        // What brings a done entry back.
        func event(_ id: String, _ kind: TimelineKind, place: CommentPlace? = nil, thread: CommentThread? = nil) -> TimelineEvent {
            TimelineEvent(id: id, kind: kind, actor: "tnovak", at: DemoData.now.addingTimeInterval(60), body: place == nil ? nil : "x", place: place, thread: thread)
        }
        func after(_ e: TimelineEvent) -> Bool {
            var data = DemoData.panelData
            data.timelines[a]?.append(e)
            if let i = data.snapshot.items.firstIndex(where: { $0.key == a }) { data.snapshot.items[i].updatedAt = e.at }
            m.apply(data)
            return keys().contains(a)
        }
        m.select(a); m.handle(.delete)
        check(!after(event("p", .pushed)) && !after(event("ci", .ciFailed)) && !after(event("rv", .approved)) && !after(event("rt", .comment, place: .review)),
              "reviewed: a push, CI or a review does not bring a done entry back")
        check(after(event("re", .comment, place: .threadReply, thread: CommentThread(id: "r1", startedBy: DemoData.viewer)))
              && m.entries(.reviewed).first { $0.key == a }?.reason == "2 replies in your thread", "reviewed: a reply in your thread does")
        check(after(event("co", .comment, place: .conversation)), "reviewed: a comment does")
        m.apply(DemoData.panelData)
        m.handle(.undo)

        // Agents and the model get it like any tab.
        check((try? m.agentList(tab: .reviewed, includeSnoozed: false))?.entries.map(\.key) == [a, b], "reviewed: list_inbox")
        check((try? m.agentEntry(a))??.timeline?.isEmpty == false, "reviewed: get_entry")
        check(m.navContext.keys(.reviewed) == [a, b], "reviewed: known to the keys")

        // Set aside by the model: its row is in this tab.
        var insights = DemoData.insights
        insights.setAside[b] = "Settled between two others"
        var ai = Settings(); ai.ai.provider = .claudeCLI
        let s = DemoData.makeModel(settings: ai, insights: FixedInsightsSource(value: insights))
        s.apply(DemoData.panelData); s.generateInsightsNow(); s.panelDidOpen()
        s.selectTab(.reviewed)
        check(s.currentRequest?.keys.contains(a) == true && s.setAside.map(\.key) == [b] && s.entries(.reviewed).map(\.key) == [a], "reviewed: asked about, set aside in its tab")

        // The setting: off, the tab goes (also from under the panel) and Tab skips it.
        m.selectTab(.reviewed)
        var off = Settings(); off.rules.showReviewed = false
        m.updateSettings(off)
        check(!m.tabs.contains(.reviewed) && keys().isEmpty && m.ui.tab == .direct && m.ui.selected == m.entries(.direct).first?.key, "reviewed off: the panel moves to a tab with entries")
        m.selectTab(.team); m.handle(.nextTab)
        check(m.ui.tab == .mine, "reviewed off: Tab goes from Team to Your PRs")
        m.handle(.prevTab)
        check(m.ui.tab == .team, "reviewed off: and back")
        check((try? m.agentList(tab: nil, includeSnoozed: false))?.tabs.contains(.reviewed) == false, "reviewed off: not listed to agents")
        check(m.updateSettings(Settings()) == [a, b], "reviewed on again")
    }

    private struct FixedInsightsSource: InsightsSource {
        var value: AIInsights
        func insights(for input: AIInput) throws -> AIInsights { value }
    }
}
