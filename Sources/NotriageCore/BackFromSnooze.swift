import Foundation

// "Back from snooze": an entry whose snooze ran out on its own, until something new happens to it. Nothing is stored
// for it beyond what a snooze already keeps: an expired snooze stays in `ItemState` (`snoozedAt`, `snoozedUntil`)
// until the next snooze replaces it, so the mark is worked out from the state and the data each time, and survives
// closing the panel and restarting the app.

/// When an entry that came back from a snooze was snoozed, and until when.
public struct SnoozeReturn: Equatable, Sendable {
    public var snoozedAt: Date
    public var until: Date
    public init(snoozedAt: Date, until: Date) { self.snoozedAt = snoozedAt; self.until = until }
}

/// The entry came back because its snooze ran out (not because a wake rule brought it back early), and nothing new by
/// anyone but the viewer has happened since. Pure.
///
/// - The snooze has a `snoozedAt` and its `snoozedUntil` is not later than `now`.
/// - Not marked done since it was snoozed (`doneAt` nil or before `snoozedAt`). A new snooze replaces the old one.
/// - None of the wake rules switched on in `settings.wake` fired between `snoozedAt` and `snoozedUntil`: a review
///   request for the viewer, a direct mention, or the viewer's own pull request turning red (its checks failing now,
///   or a failed CI event in the window, while they were not failing when snoozed). A red turn after the wake time is
///   new activity anyway (see below), so failing checks now never leave the mark.
/// - No activity after `snoozedUntil` by anyone but the viewer: with a timeline, no such event; without one, GitHub's
///   `updatedAt` not later than `snoozedUntil` (as for done, see `doneStillHides`).
public func backFromSnooze(_ entry: Entry, state: ItemState?, snapshot: Snapshot, now: Date, settings: Settings = .init(),
                           timeline: [TimelineEvent]?) -> SnoozeReturn? {
    guard let s = state, let at = s.snoozedAt, let until = s.snoozedUntil, until <= now, at <= until else { return nil }
    if let doneAt = s.doneAt, doneAt >= at { return nil }
    let viewer = snapshot.viewer.lowercased()
    let item = snapshot.items.first { $0.key == entry.key }
    let window = { (d: Date) in d > at && d <= until }
    let wake = settings.wake
    // a. review (re)requested from the viewer while snoozed
    if wake.onReviewRequest, let item, item.reviewRequests.contains(where: { $0.user?.lowercased() == viewer && window($0.at) }) { return nil }
    // b. a direct mention while snoozed
    if wake.onDirectMention,
       snapshot.mentions.contains(where: { $0.isDirect && itemKey(repo: $0.repo, number: $0.number) == entry.key && window($0.updatedAt) }) {
        return nil
    }
    // c. own pull request turned red
    if wake.onOwnCIFailure, let item, item.isPullRequest, item.author.lowercased() == viewer, s.checksWhenSnoozed != .failure,
       item.checks == .failure || (timeline ?? []).contains(where: { $0.kind == .ciFailed && window($0.at) }) {
        return nil
    }
    if let timeline {
        if hasOthersActivity(timeline, after: until, viewer: snapshot.viewer) { return nil }
    } else if entry.updatedAt > until {
        return nil
    }
    return SnoozeReturn(snoozedAt: at, until: until)
}

private let shortWeekdays = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
private let shortMonths = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]

/// Calendar days from `date`'s day to `now`'s (0 the same day, 1 yesterday); never negative.
private func daysBefore(_ date: Date, now: Date, calendar: Calendar) -> Int {
    max(0, calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0)
}

/// "Mon", "3 Dec", "3 Dec 2025": the weekday within the last week, else day and month (with the year when it is not
/// `now`'s year and `withYear`).
private func dayName(_ date: Date, days: Int, now: Date, calendar: Calendar, withYear: Bool) -> String {
    let c = calendar.dateComponents([.year, .month, .day, .weekday], from: date)
    if days < 7 { return shortWeekdays[((c.weekday ?? 1) - 1 + 7) % 7] }
    let dm = "\(c.day ?? 0) \(shortMonths[((c.month ?? 1) - 1 + 12) % 12])"
    guard withYear, let y = c.year, y != calendar.component(.year, from: now) else { return dm }
    return "\(dm) \(y)"
}

/// "9:00", "14:10".
private func clockTime(_ date: Date, calendar: Calendar) -> String {
    let c = calendar.dateComponents([.hour, .minute], from: date)
    let m = c.minute ?? 0
    return "\(c.hour ?? 0):" + (m < 10 ? "0\(m)" : "\(m)")
}

/// The short text after the clock on a card back from a snooze, counted from when it was snoozed: "from this morning"
/// (today before noon), "from earlier today", "from yesterday", "from Mon" (within the last week), "from 3 Dec" (older;
/// "from 3 Dec 2025" from another year and nearly a year ago or more). English, whatever the locale. Pure.
public func snoozedFromPhrase(_ snoozedAt: Date, now: Date, calendar: Calendar = .current) -> String {
    let days = daysBefore(snoozedAt, now: now, calendar: calendar)
    switch days {
    case 0: return calendar.component(.hour, from: snoozedAt) < 12 ? "from this morning" : "from earlier today"
    case 1: return "from yesterday"
    default: return "from " + dayName(snoozedAt, days: days, now: now, calendar: calendar, withYear: days >= 330)
    }
}

/// The tooltip of the mark, the full facts: "Snoozed yesterday 14:10 until today 9:00", "Snoozed Fri 16:20 until
/// Mon 9:00", "Snoozed 3 Dec 10:00 until 10 Dec 9:00". Pure.
public func snoozeReturnTooltip(_ r: SnoozeReturn, now: Date, calendar: Calendar = .current) -> String {
    func when(_ d: Date) -> String {
        let days = daysBefore(d, now: now, calendar: calendar)
        let day: String
        switch days {
        case 0: day = "today"
        case 1: day = "yesterday"
        default: day = dayName(d, days: days, now: now, calendar: calendar, withYear: true)
        }
        return "\(day) \(clockTime(d, calendar: calendar))"
    }
    return "Snoozed \(when(r.snoozedAt)) until \(when(r.until))"
}
