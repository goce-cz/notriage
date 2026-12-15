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
public func snoozeOptions(_ presets: [SnoozePreset] = SnoozePreset.defaults, now: Date, calendar: Calendar = .current) -> [SnoozeOption] {
    let today = calendar.startOfDay(for: now)
    var seen = Set<Date>()
    var options: [SnoozeOption] = []
    for preset in presets {
        guard preset.dayOffset >= 0,
              let day = workingDay(after: today, offset: preset.dayOffset, calendar: calendar),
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
/// - done: `doneAt != nil` and `entry.updatedAt <= doneAt` (nothing new since it was marked done);
/// - snoozed: `snoozedUntil > now` and none of the wake rules fired:
///   a. a ReviewRequest event for the viewer (case-insensitive) with `at > snoozedAt`;
///   b. a direct mention with the same key and `updatedAt > snoozedAt`;
///   c. the viewer's own pull request has `checks == .failure` and `checksWhenSnoozed != .failure`.
///   With `snoozedAt == nil`, rules a and b do not fire. An expired snooze hides nothing.
public func applyState(_ tabs: [Tab: [Entry]], snapshot: Snapshot, states: [String: ItemState], now: Date) -> [Tab: [Entry]] {
    var itemsByKey: [String: Item] = [:]
    for item in snapshot.items where itemsByKey[item.key] == nil { itemsByKey[item.key] = item }
    let viewer = snapshot.viewer.lowercased()

    var result: [Tab: [Entry]] = [:]
    for tab in Tab.allCases {
        result[tab] = (tabs[tab] ?? []).filter { entry in
            guard let s = states[entry.key] else { return true }
            return !isHidden(entry, state: s, item: itemsByKey[entry.key], snapshot: snapshot, viewer: viewer, now: now)
        }
    }
    return result
}

private func isHidden(_ entry: Entry, state s: ItemState, item: Item?, snapshot: Snapshot, viewer: String, now: Date) -> Bool {
    if let doneAt = s.doneAt, entry.updatedAt <= doneAt { return true }
    if let until = s.snoozedUntil, until > now {
        return !woken(entry, state: s, item: item, snapshot: snapshot, viewer: viewer)
    }
    return false
}

private func woken(_ entry: Entry, state s: ItemState, item: Item?, snapshot: Snapshot, viewer: String) -> Bool {
    if let snoozedAt = s.snoozedAt {
        // a. review (re)requested from the viewer
        if let item, item.reviewRequests.contains(where: { $0.user?.lowercased() == viewer && $0.at > snoozedAt }) { return true }
        // b. direct mention
        if snapshot.mentions.contains(where: { $0.isDirect && itemKey(repo: $0.repo, number: $0.number) == entry.key && $0.updatedAt > snoozedAt }) { return true }
    }
    // c. own pull request turned red
    if let item, item.isPullRequest, item.author.lowercased() == viewer, item.checks == .failure, s.checksWhenSnoozed != .failure { return true }
    return false
}
