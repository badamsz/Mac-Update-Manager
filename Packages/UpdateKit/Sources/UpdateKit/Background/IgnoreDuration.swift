import Foundation

/// "12h", "7d", "2w", "3m" (months) → a date that far ahead.
public enum IgnoreDuration {
    public static func parse(_ text: String, from now: Date = Date(), calendar: Calendar = .current) -> Date? {
        let t = text.trimmingCharacters(in: .whitespaces).lowercased()
        guard let unit = t.last, let amount = Int(t.dropLast()), amount > 0 else { return nil }
        let component: Calendar.Component
        switch unit {
        case "h": component = .hour
        case "d": component = .day
        case "w": component = .weekOfYear
        case "m": component = .month
        case "y": component = .year
        default: return nil
        }
        return calendar.date(byAdding: component, value: amount, to: now)
    }
}
