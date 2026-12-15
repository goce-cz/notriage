import Foundation
import Testing
@testable import NotriageCore

// Fixed-zone calendars and fixed dates only; never Date().

func zoned(_ id: String, locale: String = "en_US_POSIX") -> Calendar {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: id)!
    c.locale = Locale(identifier: locale)
    return c
}
let prague = zoned("Europe/Prague")

func at(_ cal: Calendar, _ y: Int, _ mo: Int, _ d: Int, _ h: Int, _ mi: Int = 0) -> Date {
    cal.date(from: DateComponents(year: y, month: mo, day: d, hour: h, minute: mi))!
}

/// (day of month, hour, minute) of each option, in Prague.
func dayTimes(_ opts: [SnoozeOption], _ cal: Calendar = prague) -> [[Int]] {
    opts.map { let c = cal.dateComponents([.day, .hour, .minute], from: $0.until); return [c.day!, c.hour!, c.minute!] }
}

struct WeekdayCase: Sendable, CustomTestStringConvertible {
    let day: Int               // December 2026: 14 = Monday ... 20 = Sunday
    let labels: [String]
    let days: [Int]
    var testDescription: String { labels.joined(separator: ", ") }
}

// Default presets: today 16:00, then +1..+4 working days at 9:00. "now" is 8:00 local.
let weekdayCases: [WeekdayCase] = [
    .init(day: 14, labels: ["Today 16:00", "Tomorrow 9:00", "Wed 9:00", "Thu 9:00", "Fri 9:00"], days: [14, 15, 16, 17, 18]),
    .init(day: 15, labels: ["Today 16:00", "Tomorrow 9:00", "Thu 9:00", "Fri 9:00", "Mon 9:00"], days: [15, 16, 17, 18, 21]),
    .init(day: 16, labels: ["Today 16:00", "Tomorrow 9:00", "Fri 9:00", "Mon 9:00", "Tue 9:00"], days: [16, 17, 18, 21, 22]),
    .init(day: 17, labels: ["Today 16:00", "Tomorrow 9:00", "Mon 9:00", "Tue 9:00", "Wed 9:00"], days: [17, 18, 21, 22, 23]),
    .init(day: 18, labels: ["Today 16:00", "Mon 9:00", "Tue 9:00", "Wed 9:00", "Thu 9:00"], days: [18, 21, 22, 23, 24]),
    .init(day: 19, labels: ["Today 16:00", "Mon 9:00", "Tue 9:00", "Wed 9:00", "Thu 9:00"], days: [19, 21, 22, 23, 24]),
    .init(day: 20, labels: ["Today 16:00", "Tomorrow 9:00", "Tue 9:00", "Wed 9:00", "Thu 9:00"], days: [20, 21, 22, 23, 24]),
]

@Test("Working-day arithmetic and labels for every weekday", arguments: weekdayCases)
func snoozeEveryWeekday(_ c: WeekdayCase) {
    let opts = snoozeOptions(now: at(prague, 2026, 12, c.day, 8), calendar: prague)
    #expect(opts.map(\.label) == c.labels)
    #expect(dayTimes(opts).map { $0[0] } == c.days)
    #expect(dayTimes(opts).map { $0[1] } == [16, 9, 9, 9, 9])
    #expect(opts.allSatisfy { prague.component(.month, from: $0.until) == 12 })
}

@Test func snoozeSingleOffsets() {
    // +1 on Fri, Sat, Sun is Monday; +2 on Thursday is Monday.
    for d in [18, 19, 20] {
        let o = snoozeOptions([.init(dayOffset: 1, hour: 9)], now: at(prague, 2026, 12, d, 8), calendar: prague)
        #expect(o.map(\.until) == [at(prague, 2026, 12, 21, 9)])
    }
    let thu = snoozeOptions([.init(dayOffset: 2, hour: 9)], now: at(prague, 2026, 12, 17, 8), calendar: prague)
    #expect(thu.map(\.until) == [at(prague, 2026, 12, 21, 9)])
    // Offset 0 is today, even on a weekend.
    let sat = snoozeOptions([.init(dayOffset: 0, hour: 18)], now: at(prague, 2026, 12, 19, 8), calendar: prague)
    #expect(sat.map(\.until) == [at(prague, 2026, 12, 19, 18)])
    #expect(sat.map(\.label) == ["Today 18:00"])
    // Crosses the year boundary: Thu 31 Dec + 1 = Fri 1 Jan.
    let nye = snoozeOptions([.init(dayOffset: 1, hour: 9), .init(dayOffset: 2, hour: 9)], now: at(prague, 2026, 12, 31, 8), calendar: prague)
    #expect(nye.map(\.until) == [at(prague, 2027, 1, 1, 9), at(prague, 2027, 1, 4, 9)])
    #expect(nye.map(\.label) == ["Tomorrow 9:00", "Mon 9:00"])
}

@Test func snoozeSkipsPassedTimes() {
    let p: [SnoozePreset] = [.init(dayOffset: 0, hour: 9), .init(dayOffset: 0, hour: 16), .init(dayOffset: 1, hour: 9)]
    #expect(snoozeOptions(p, now: at(prague, 2026, 12, 15, 8, 59), calendar: prague).map(\.label) == ["Today 9:00", "Today 16:00", "Tomorrow 9:00"])
    #expect(snoozeOptions(p, now: at(prague, 2026, 12, 15, 9), calendar: prague).map(\.label) == ["Today 16:00", "Tomorrow 9:00"])
    #expect(snoozeOptions(p, now: at(prague, 2026, 12, 15, 15, 59), calendar: prague).map(\.label) == ["Today 16:00", "Tomorrow 9:00"])
    // Exactly 16:00 is not later than now: left out.
    #expect(snoozeOptions(p, now: at(prague, 2026, 12, 15, 16), calendar: prague).map(\.label) == ["Tomorrow 9:00"])
    #expect(snoozeOptions(p, now: at(prague, 2026, 12, 15, 23, 59), calendar: prague).map(\.label) == ["Tomorrow 9:00"])
    // Default set after 16:00 keeps four options.
    #expect(snoozeOptions(now: at(prague, 2026, 12, 15, 17), calendar: prague).count == 4)
}

@Test func snoozeDeduplicatesAndSorts() {
    let p: [SnoozePreset] = [.init(dayOffset: 2, hour: 9), .init(dayOffset: 1, hour: 9), .init(dayOffset: 0, hour: 16),
                             .init(dayOffset: 1, hour: 9), .init(dayOffset: 1, hour: 8, minute: 0)]
    let o = snoozeOptions(p, now: at(prague, 2026, 12, 15, 8), calendar: prague)
    #expect(o.map(\.label) == ["Today 16:00", "Tomorrow 8:00", "Tomorrow 9:00", "Thu 9:00"])
    #expect(o.map(\.until) == o.map(\.until).sorted())
    // Two presets resolving to the same moment collapse to one.
    let sat = snoozeOptions([.init(dayOffset: 1, hour: 9), .init(dayOffset: 1, hour: 9)], now: at(prague, 2026, 12, 19, 8), calendar: prague)
    #expect(sat.count == 1)
}

@Test func snoozeLabelFormatting() {
    let p: [SnoozePreset] = [.init(dayOffset: 0, hour: 16, minute: 30), .init(dayOffset: 1, hour: 9, minute: 5), .init(dayOffset: 2, hour: 10, minute: 45),
                             .init(dayOffset: 3, hour: 0, minute: 0)]
    let o = snoozeOptions(p, now: at(prague, 2026, 12, 14, 8), calendar: prague)
    #expect(o.map(\.label) == ["Today 16:30", "Tomorrow 9:05", "Wed 10:45", "Thu 0:00"])
}

@Test func snoozeLabelsAreEnglishInAnyLocale() {
    for loc in ["cs_CZ", "de_DE", "ja_JP"] {
        let cal = zoned("Europe/Prague", locale: loc)
        let o = snoozeOptions(now: at(cal, 2026, 12, 15, 8), calendar: cal)
        #expect(o.map(\.label) == ["Today 16:00", "Tomorrow 9:00", "Thu 9:00", "Fri 9:00", "Mon 9:00"])
    }
}

@Test func snoozeUsesCalendarTimeZone() {
    // 23:30 UTC on Tue 15 Dec: Wednesday 00:30 in Prague, Tuesday 18:30 in New York.
    let utc = zoned("UTC")
    let now = at(utc, 2026, 12, 15, 23, 30)
    let ny = zoned("America/New_York")

    let inPrague = snoozeOptions(now: now, calendar: prague)
    #expect(inPrague.map(\.label) == ["Today 16:00", "Tomorrow 9:00", "Fri 9:00", "Mon 9:00", "Tue 9:00"])
    #expect(inPrague.first?.until == at(prague, 2026, 12, 16, 16))

    let inNY = snoozeOptions(now: now, calendar: ny)
    #expect(inNY.map(\.label) == ["Tomorrow 9:00", "Thu 9:00", "Fri 9:00", "Mon 9:00"])
    #expect(inNY.first?.until == at(ny, 2026, 12, 16, 9))
    #expect(inNY.first?.until == at(utc, 2026, 12, 16, 14))

    // Tokyo: same instant is Wed 08:30.
    let tokyo = zoned("Asia/Tokyo")
    #expect(snoozeOptions(now: now, calendar: tokyo).first?.until == at(tokyo, 2026, 12, 16, 16))
}

@Test func snoozeAcrossDaylightSavingChange() {
    // Prague moves to summer time on Sun 28 Mar 2027. Fri 26 +1 working day = Mon 29, 9:00 CEST.
    let o = snoozeOptions([.init(dayOffset: 1, hour: 9)], now: at(prague, 2027, 3, 26, 17), calendar: prague)
    #expect(o.map(\.until) == [at(prague, 2027, 3, 29, 9)])
    #expect(o.map(\.label) == ["Mon 9:00"])
    // Offset 0 on the DST Sunday itself.
    let sun = snoozeOptions([.init(dayOffset: 0, hour: 16), .init(dayOffset: 1, hour: 9)], now: at(prague, 2027, 3, 28, 8), calendar: prague)
    #expect(sun.map(\.label) == ["Today 16:00", "Tomorrow 9:00"])
    #expect(sun.map(\.until) == [at(prague, 2027, 3, 28, 16), at(prague, 2027, 3, 29, 9)])
}
