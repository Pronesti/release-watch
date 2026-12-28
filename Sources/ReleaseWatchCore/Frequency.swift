import Foundation

public enum Frequency: Codable, Hashable, Sendable {
    case hours(Int)
    /// Minutes after midnight.
    case daily(Int)
    case manual

    public static let hourChoices = [1, 3, 6, 12]
    /// What new watches start with: every day at 9.
    public static let standard = daily(9 * 60)

    public var name: String {
        switch self {
        case .hours(1): "Every hour"
        case .hours(let hours): "Every \(hours) hours"
        case .daily(let minutes): "Every day at \(Self.time(minutes).formatted(date: .omitted, time: .shortened))"
        case .manual: "Only when I check"
        }
    }

    public static func time(_ minutes: Int, calendar: Calendar = .current, on day: Date = Date()) -> Date {
        calendar.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: day) ?? day
    }

    /// A failed check is tried again after this long.
    var retryDelay: TimeInterval { self == .hours(1) ? 1800 : 3600 }

    /// When the next check should run, which is in the past if it was missed. Nil if none is planned.
    /// Evaluated every minute, so checks missed during sleep or while offline simply run late.
    public func nextCheck(lastSuccess: Date?, lastFailure: Date?, now: Date, calendar: Calendar = .current) -> Date? {
        let retry = lastFailure.map { $0.addingTimeInterval(retryDelay) }
        // The first check records what is already there, so it runs whatever the frequency.
        guard let lastSuccess else { return retry ?? now }
        let planned: Date
        switch self {
        case .manual: return nil
        case .hours(let hours): planned = lastSuccess.addingTimeInterval(Double(hours) * 3600)
        case .daily(let minutes):
            let day = calendar.startOfDay(for: lastSuccess)
            let times = [0, 1].compactMap { offset in
                calendar.date(byAdding: .day, value: offset, to: day).map {
                    Self.time(minutes, calendar: calendar, on: $0)
                }
            }
            guard let next = times.first(where: { $0 > lastSuccess }) else { return nil }
            planned = next
        }
        return max(planned, retry ?? .distantPast)
    }
}

extension Watch {
    public func nextCheck(now: Date = Date(), calendar: Calendar = .current) -> Date? {
        guard foundAt == nil else { return nil }
        return frequency.nextCheck(lastSuccess: lastSuccess, lastFailure: lastFailure, now: now, calendar: calendar)
    }

    public func isDue(now: Date = Date(), calendar: Calendar = .current) -> Bool {
        nextCheck(now: now, calendar: calendar).map { $0 <= now } ?? false
    }
}
