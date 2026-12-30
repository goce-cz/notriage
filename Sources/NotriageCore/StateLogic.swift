import Foundation

// MARK: - Snooze presets

/// Resolves presets against `now`. Pure.
///
/// - `dayOffset == 0` is today (also on a weekend). `dayOffset == N > 0` is the Nth working day (Mon to Fri)
///   after today, so +1 on Fri/Sat/Sun is Monday and +2 on Thursday is Monday.
/// - Options whose time is not later than `now` are dropped; options resolving to the same moment are kept once
///   (the first preset wins); the result is sorted by time.
/// - Labels: "Today 16:00", "Tomorrow 9:00", otherwise the English short weekday ("Thu 9:00"). Hours are not
///   zero-padded, minutes are. Everything (day boundaries, weekdays, labels) uses `calendar` and its time zone.
///   Weekday numbering assumes a Gregorian-style calendar (1 = Sunday ... 7 = Saturday).
/// - With `workingDaysOnly == false`, `dayOffset` counts calendar days instead (+1 on Friday is Saturday).
public func snoozeOptions(_ presets: [SnoozePreset] = SnoozePreset.defaults, now: Date, calendar: Calendar = .current,
                          workingDaysOnly: Bool = true) -> [SnoozeOption] {
    let today = calendar.startOfDay(for: now)
    var seen = Set<Date>()
    var options: [SnoozeOption] = []
    for preset in presets {
        guard preset.dayOffset >= 0,
              let day = workingDaysOnly ? workingDay(after: today, offset: preset.dayOffset, calendar: calendar)
                                        : calendarDay(after: today, offset: preset.dayOffset, calendar: calendar),
              let until = calendar.date(bySettingHour: preset.hour, minute: preset.minute, second: 0, of: day),
              until > now, !seen.contains(until) else { continue }
        seen.insert(until)
        options.append(SnoozeOption(label: snoozeLabel(until, today: today, calendar: calendar, hour: preset.hour, minute: preset.minute), until: until))
    }
    // Stable sort: equal times cannot occur after de-duplication, so plain sort is fine.
    return options.sorted { $0.until < $1.until }
}

/// Start of the day `offset` working days after `today` (0 = today itself).
private func workingDay(after today: Date, offset: Int, calendar: Calendar) -> Date? {
    var day = today
    var remaining = offset
    while remaining > 0 {
        guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { return nil }
        day = calendar.startOfDay(for: next)
        let weekday = calendar.component(.weekday, from: day)
        if weekday != 1 && weekday != 7 { remaining -= 1 }
    }
    return day
}

/// Start of the day `offset` calendar days after `today`.
private func calendarDay(after today: Date, offset: Int, calendar: Calendar) -> Date? {
    calendar.date(byAdding: .day, value: offset, to: today).map { calendar.startOfDay(for: $0) }
}

/// `snoozeOptions` driven by the snooze settings (presets and working-days mode).
public func snoozeOptions(_ settings: Settings.Snooze, now: Date, calendar: Calendar = .current) -> [SnoozeOption] {
    snoozeOptions(settings.presets, now: now, calendar: calendar, workingDaysOnly: settings.workingDaysOnly)
}

private let englishShortWeekdays = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]

private func snoozeLabel(_ until: Date, today: Date, calendar: Calendar, hour: Int, minute: Int) -> String {
    // Use the clock time actually resolved (differs from the preset only inside a DST gap).
    let parts = calendar.dateComponents([.hour, .minute, .weekday], from: until)
    let h = parts.hour ?? hour, m = parts.minute ?? minute
    let time = "\(h):" + (m < 10 ? "0\(m)" : "\(m)")
    let days = calendar.dateComponents([.day], from: today, to: calendar.startOfDay(for: until)).day ?? -1
    switch days {
    case 0: return "Today \(time)"
    case 1: return "Tomorrow \(time)"
    default:
        let wd = (parts.weekday ?? 1) - 1
        let name = englishShortWeekdays.indices.contains(wd) ? englishShortWeekdays[wd] : "?"
        return "\(name) \(time)"
    }
}

// MARK: - Applying snooze / done

/// Removes entries that are snoozed or done. Pure. Every Tab stays present as a key; order is preserved.
///
/// An entry is hidden when either holds:
/// - done: `doneAt != nil` and nothing new by someone else since it was marked done (`doneStillHides`):
///   with a timeline for the entry in `timelines`, no event after `doneAt` by anyone but the viewer (the viewer's own
///   comments, pushes and reviews do not bring it back; bots and the derived CI events do); with no timeline for the
///   entry (or `timelines == nil`), `entry.updatedAt <= doneAt`. An entry in Reviewed comes back only for what counts
///   there (`Entry.newsAt`), not for a push or CI;
/// - snoozed: `snoozedUntil > now` and none of the wake rules fired:
///   a. a ReviewRequest event for the viewer (case-insensitive) with `at > snoozedAt`;
///   b. a direct mention with the same key and `updatedAt > snoozedAt`;
///   c. the viewer's own pull request has `checks == .failure` and `checksWhenSnoozed != .failure`.
///   With `snoozedAt == nil`, rules a and b do not fire. An expired snooze hides nothing.
/// `settings.wake` switches each wake rule off individually; with `settings.done.reappearOnNewActivity == false`
/// a done entry stays hidden whatever its `updatedAt`. Defaults reproduce the behaviour above.
public func applyState(_ tabs: [Tab: [Entry]], snapshot: Snapshot, states: [String: ItemState], now: Date,
                       settings: Settings = .init(), timelines: [String: [TimelineEvent]]? = nil) -> [Tab: [Entry]] {
    var itemsByKey: [String: Item] = [:]
    for item in snapshot.items where itemsByKey[item.key] == nil { itemsByKey[item.key] = item }
    let viewer = snapshot.viewer.lowercased()

    var result: [Tab: [Entry]] = [:]
    for tab in Tab.allCases {
        result[tab] = (tabs[tab] ?? []).filter { entry in
            guard let s = states[entry.key] else { return true }
            return !isHidden(entry, state: s, item: itemsByKey[entry.key], snapshot: snapshot, viewer: viewer, now: now, settings: settings,
                             timeline: timelines?[entry.key])
        }
    }
    return result
}

/// Whether a done mark still hides the entry (see `applyState`). `timeline` is the entry's fetched timeline, nil when
/// there is none; then GitHub's `updatedAt` decides, which also moves on the viewer's own activity.
public func doneStillHides(_ entry: Entry, doneAt: Date, timeline: [TimelineEvent]?, viewer: String, settings: Settings.Done) -> Bool {
    guard settings.reappearOnNewActivity else { return true }
    if let newsAt = entry.newsAt { return newsAt <= doneAt }
    if let timeline { return !hasOthersActivity(timeline, after: doneAt, viewer: viewer) }
    return entry.updatedAt <= doneAt
}

private func isHidden(_ entry: Entry, state s: ItemState, item: Item?, snapshot: Snapshot, viewer: String, now: Date, settings: Settings,
                      timeline: [TimelineEvent]?) -> Bool {
    if let doneAt = s.doneAt, doneStillHides(entry, doneAt: doneAt, timeline: timeline, viewer: viewer, settings: settings.done) { return true }
    if let until = s.snoozedUntil, until > now {
        return !woken(entry, state: s, item: item, snapshot: snapshot, viewer: viewer, wake: settings.wake)
    }
    return false
}

private func woken(_ entry: Entry, state s: ItemState, item: Item?, snapshot: Snapshot, viewer: String, wake: Settings.Wake) -> Bool {
    if let snoozedAt = s.snoozedAt {
        // a. review (re)requested from the viewer
        if wake.onReviewRequest, let item, item.reviewRequests.contains(where: { $0.user?.lowercased() == viewer && $0.at > snoozedAt }) { return true }
        // b. direct mention
        if wake.onDirectMention, snapshot.mentions.contains(where: { $0.isDirect && itemKey(repo: $0.repo, number: $0.number) == entry.key && $0.updatedAt > snoozedAt }) { return true }
    }
    // c. own pull request turned red
    if wake.onOwnCIFailure, let item, item.isPullRequest, item.author.lowercased() == viewer, item.checks == .failure, s.checksWhenSnoozed != .failure { return true }
    return false
}
