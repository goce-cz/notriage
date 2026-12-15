import Foundation
import NotriageCore

/// Time and age labels, in the mock's style: "10:05", "Mon 16:40", "3h", "1d".
struct TimeFormat {
    var now: Date
    var calendar: Calendar = .current

    private static let posix = Locale(identifier: "en_US_POSIX")
    private func string(_ date: Date, _ format: String) -> String {
        let f = DateFormatter()
        f.locale = Self.posix
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        f.dateFormat = format
        return f.string(from: date)
    }

    /// "10:05" today ("today 10:05" with `todayWord`), "Mon 16:40" this past week, "3 Dec" before that.
    func clock(_ date: Date, todayWord: Bool = false) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return (todayWord ? "today " : "") + string(date, "HH:mm") }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 99
        if days >= 0 && days < 7 { return string(date, "EEE HH:mm") }
        return string(date, "d MMM")
    }

    func age(_ date: Date) -> String {
        let s = max(0, now.timeIntervalSince(date))
        if s < 60 { return "now" }
        if s < 3600 { return "\(Int(s / 60))m" }
        if s < 86400 { return "\(Int(s / 3600))h" }
        let days = Int(s / 86400)
        if days < 60 { return "\(days)d" }
        if days < 365 { return "\(days / 30)mo" }
        return "\(days / 365)y"
    }
}

/// "Today 16:00" -> "today 16:00", as the mock writes it inside a sentence.
func inSentence(_ label: String) -> String {
    for word in ["Today", "Tomorrow"] where label.hasPrefix(word) {
        return word.lowercased() + label.dropFirst(word.count)
    }
    return label
}

/// Demo-only stand-in for snoozeOptions (which is implemented by another part of the project):
/// working days from today at the preset time, labelled like the mock. Presets already past are left out.
func demoSnoozeOptions(now: Date, calendar: Calendar = .current) -> [SnoozeOption] {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = "EEE"
    var out: [SnoozeOption] = []
    for preset in SnoozePreset.defaults {
        var day = calendar.startOfDay(for: now)
        var left = preset.dayOffset
        while left > 0 {
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
            day = next
            if !calendar.isDateInWeekend(day) { left -= 1 }
        }
        guard let until = calendar.date(bySettingHour: preset.hour, minute: preset.minute, second: 0, of: day), until > now else { continue }
        let time = String(format: "%d:%02d", preset.hour, preset.minute)
        let name: String
        if calendar.isDate(until, inSameDayAs: now) { name = "Today" }
        else if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now), calendar.isDate(until, inSameDayAs: tomorrow) { name = "Tomorrow" }
        else { name = f.string(from: until) }
        out.append(SnoozeOption(label: "\(name) \(time)", until: until))
    }
    return out
}
