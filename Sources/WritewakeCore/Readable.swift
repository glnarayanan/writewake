import Foundation

/// Shared wording for sizes, times and durations, so every interface reads the same.
public struct Readable {
    public var calendar: Calendar
    private let clock = DateFormatter()
    private let day = DateFormatter()

    /// Without a locale, times use a fixed 24-hour form that suits a terminal.
    public init(timeZone: TimeZone = .current, locale: Locale? = nil) {
        calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        clock.timeZone = timeZone
        day.timeZone = timeZone
        clock.locale = locale ?? Locale(identifier: "en_US_POSIX")
        day.locale = clock.locale
        if locale != nil {
            clock.setLocalizedDateFormatFromTemplate("jmm")
            day.setLocalizedDateFormatFromTemplate("EEE d MMM")
        } else {
            clock.dateFormat = "HH:mm"
            day.dateFormat = "EEE d MMM"
        }
    }

    public func time(_ date: Date) -> String { clock.string(from: date) }

    public func day(_ date: Date, now: Date = Date()) -> String {
        let today = calendar.startOfDay(for: now), that = calendar.startOfDay(for: date)
        switch calendar.dateComponents([.day], from: that, to: today).day {
        case 0: return "Today"
        case 1: return "Yesterday"
        default: return day.string(from: date)
        }
    }

    public func moment(_ date: Date, now: Date = Date()) -> String { day(date, now: now) + " " + time(date) }

    public func range(_ start: Date, _ end: Date, now: Date = Date()) -> String {
        let first = moment(start, now: now)
        if calendar.isDate(start, inSameDayAs: end) {
            return time(start) == time(end) ? first : first + "–" + time(end)
        }
        return first + " – " + moment(end, now: now)
    }

    public static func bytes(_ value: UInt64) -> String {
        if value < 1000 { return "\(value) B" }
        let units = ["kB", "MB", "GB", "TB", "PB", "EB"]
        var number = Double(value) / 1000, index = 0
        while number >= 999.5, index < units.count - 1 { number /= 1000; index += 1 }
        let digits = number >= 99.95 ? 0 : number >= 9.995 ? 1 : 2
        return String(format: "%.\(index == 0 ? 0 : digits)f %@", number, units[index])
    }

    public static func duration(_ seconds: Double) -> String {
        let total = Int(max(0, seconds).rounded())
        if total < 90 { return "\(total) second" + (total == 1 ? "" : "s") }
        let minutes = Int((Double(total) / 60).rounded())
        if minutes < 90 { return "\(minutes) minutes" }
        let hours = minutes / 60, rest = minutes % 60
        if hours < 48 { return rest == 0 ? "\(hours) hours" : "\(hours) h \(rest) min" }
        return "\(Int((Double(hours) / 24).rounded())) days"
    }

    public static func percent(_ share: Double) -> String {
        if share > 0, share < 0.01 { return "<1%" }
        return "\(Int((share * 100).rounded()))%"
    }

    static func list(_ items: [String]) -> String {
        guard let last = items.last, items.count > 1 else { return items.first ?? "" }
        return items.dropLast().joined(separator: ", ") + " and " + last
    }
}
