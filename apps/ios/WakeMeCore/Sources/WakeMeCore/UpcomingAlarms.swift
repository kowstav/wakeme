import Foundation

/// The next wake-ups set on this phone, shared with the Home and Lock Screen widget through the app
/// group. Written whenever what is armed changes; the widget only shows it and never arms anything.
public struct UpcomingAlarms: Codable, Equatable, Sendable {
    public struct Item: Codable, Equatable, Sendable {
        public var fireAt: Date
        public var label: String
        public init(fireAt: Date, label: String) {
            self.fireAt = fireAt
            self.label = label
        }
    }

    public static let appGroup = "group.app.wakeme.ios"
    public static let key = "widget.upcoming"

    /// Soonest first.
    public var items: [Item]

    public init(items: [Item]) {
        self.items = items.sorted { $0.fireAt < $1.fireAt }
    }

    public func next(after now: Date) -> Item? { items.first { $0.fireAt > now } }

    /// When a widget must change what it shows: now, and as each alarm passes. Also at midnight
    /// before the next alarm, when "Tomorrow" becomes "Today".
    public func changes(from now: Date, calendar: Calendar = .current, limit: Int = 24) -> [Date] {
        var dates: Set<Date> = [now]
        for item in items where item.fireAt > now {
            dates.insert(item.fireAt)
            let midnight = calendar.startOfDay(for: item.fireAt)
            for day in [midnight, calendar.date(byAdding: .day, value: -1, to: midnight)] {
                if let day, day > now { dates.insert(day) }
            }
        }
        return Array(dates.sorted().prefix(limit))
    }

    public static func load(_ defaults: UserDefaults?) -> UpcomingAlarms {
        defaults?.data(forKey: key).flatMap { try? JSONDecoder().decode(UpcomingAlarms.self, from: $0) } ?? UpcomingAlarms(items: [])
    }

    /// Returns whether it changed, so the widget is reloaded only when needed.
    @discardableResult
    public func save(_ defaults: UserDefaults?) -> Bool {
        guard let defaults, Self.load(defaults) != self else { return false }
        defaults.set(try? JSONEncoder().encode(self), forKey: Self.key)
        return true
    }
}

/// "Today", "Tomorrow" or the weekday; the date once it is a week or more away.
public func dayWord(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
    let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)).day ?? 0
    if days == 0 { return "Today" }
    if days == 1 { return "Tomorrow" }
    var style: Date.FormatStyle = days < 7 ? .dateTime.weekday(.abbreviated) : .dateTime.day().month(.abbreviated)
    style.timeZone = calendar.timeZone
    return date.formatted(style)
}
