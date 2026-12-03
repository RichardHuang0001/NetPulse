import Foundation

/// Defines a custom monthly billing cycle anchored on `startDay` (1...31).
/// When `startDay` exceeds the number of days in a calendar month (e.g. 31 in Feb),
/// the cycle boundary clamps to that month's final day so every instant maps to
/// exactly one contiguous `[start, end)` interval.
public struct BillingCycle: Sendable, Equatable {
    public let startDay: Int
    public let interval: DateInterval
    public let cycleKey: String

    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    private static let monthFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    public static func clampStartDay(_ day: Int) -> Int {
        min(max(day, 1), 31)
    }

    public static func resolve(for date: Date, startDay: Int, calendar: Calendar = .current) -> BillingCycle {
        let clamped = clampStartDay(startDay)
        let cal = calendar
        let zone = cal.timeZone

        let comps = cal.dateComponents([.year, .month, .day], from: date)
        let year = comps.year ?? 2000
        let month = comps.month ?? 1
        let day = comps.day ?? 1

        let currentAnchor = anchorDate(year: year, month: month, targetDay: clamped, calendar: cal)
        let startDate: Date
        let endDate: Date

        let currentAnchorDay = cal.component(.day, from: currentAnchor)
        if day >= currentAnchorDay {
            startDate = currentAnchor
            let nextComps = shiftedMonth(year: year, month: month, delta: 1)
            endDate = anchorDate(year: nextComps.year, month: nextComps.month, targetDay: clamped, calendar: cal)
        } else {
            let prevComps = shiftedMonth(year: year, month: month, delta: -1)
            startDate = anchorDate(year: prevComps.year, month: prevComps.month, targetDay: clamped, calendar: cal)
            endDate = currentAnchor
        }

        let key: String
        if clamped == 1 {
            monthFormatter.timeZone = zone
            key = monthFormatter.string(from: startDate)
        } else {
            dayFormatter.timeZone = zone
            key = "cycle:" + dayFormatter.string(from: startDate)
        }

        return BillingCycle(startDay: clamped, interval: DateInterval(start: startDate, end: max(endDate, startDate)), cycleKey: key)
    }

    /// Enumerates every calendar day from `interval.start` through `min(date, lastDayInCycle)`.
    public func dailyDates(through date: Date, calendar: Calendar = .current) -> [(dateString: String, dayNumber: Int, isToday: Bool)] {
        let zone = calendar.timeZone
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = zone

        let todayStart = calendar.startOfDay(for: date)
        let lastPossible = calendar.date(byAdding: .day, value: -1, to: interval.end) ?? todayStart
        let endDay = min(todayStart, lastPossible)
        guard interval.start <= endDay else { return [] }

        var result: [(String, Int, Bool)] = []
        var cursor = calendar.startOfDay(for: interval.start)
        while cursor <= endDay {
            let str = formatter.string(from: cursor)
            let dayNum = calendar.component(.day, from: cursor)
            let isToday = calendar.isDate(cursor, inSameDayAs: todayStart)
            result.append((str, dayNum, isToday))
            guard let next = calendar.date(byAdding: .day, value: 1, to: cursor), next > cursor else { break }
            cursor = next
        }
        return result
    }

    /// Checks whether a stored key (`YYYY-MM` or `cycle:YYYY-MM-DD`) chronologically precedes `otherKey`.
    public static func isKey(_ lhs: String, strictlyOlderThan rhs: String) -> Bool {
        normalizedComparableDay(for: lhs) < normalizedComparableDay(for: rhs)
    }

    private static func normalizedComparableDay(for key: String) -> String {
        if key.hasPrefix("cycle:") {
            return String(key.dropFirst(6))
        }
        if key.count == 7 {
            return key + "-01"
        }
        return key
    }

    private static func shiftedMonth(year: Int, month: Int, delta: Int) -> (year: Int, month: Int) {
        let total = year * 12 + (month - 1) + delta
        let newYear = total >= 0 ? total / 12 : (total - 11) / 12
        let newMonth = total - newYear * 12 + 1
        return (newYear, newMonth)
    }

    private static func anchorDate(year: Int, month: Int, targetDay: Int, calendar: Calendar) -> Date {
        let firstComps = DateComponents(year: year, month: month, day: 1)
        let firstDate = calendar.date(from: firstComps) ?? Date()
        let daysInMonth = calendar.range(of: .day, in: .month, for: firstDate)?.count ?? 28
        let clampedDay = min(targetDay, daysInMonth)
        return calendar.date(from: DateComponents(year: year, month: month, day: clampedDay)) ?? firstDate
    }
}
