import Foundation
import TrainingCore

/// Calendar days as tools take and return them: `"2026-12-20"`, in the athlete's time zone.
///
/// A model writes and reads dates as text, and a bare day avoids the time-zone and daylight-saving mistakes a timestamp invites.
enum ToolDay {
    /// The tool-facing error for a date that isn't `yyyy-MM-dd`.
    struct InvalidDay: Error, LocalizedError, Equatable {
        let text: String
        var errorDescription: String? { "'\(text)' is not a date. Use the form yyyy-MM-dd, for example 2026-12-20." }
    }

    /// `date`'s day as `yyyy-MM-dd` in `timeZone`.
    static func string(_ date: Date, in timeZone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    /// The start of the day `text` names, in `timeZone`.
    static func start(of text: String, in timeZone: TimeZone) throws -> Date {
        let pieces = text.split(separator: "-", omittingEmptySubsequences: false)
        guard pieces.count == 3, pieces[0].count == 4, pieces[1].count == 2, pieces[2].count == 2,
            let year = Int(pieces[0]), let month = Int(pieces[1]), let day = Int(pieces[2])
        else { throw InvalidDay(text: text) }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        guard let date = calendar.date(from: DateComponents(year: year, month: month, day: day)),
            calendar.dateComponents([.year, .month, .day], from: date) == DateComponents(year: year, month: month, day: day)
        else { throw InvalidDay(text: text) }
        return date
    }

    /// The closed range from the start of `from` to the last moment of `to`.
    static func range(from: String, to: String, in timeZone: TimeZone) throws -> ClosedRange<Date> {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let first = try start(of: from, in: timeZone)
        let lastDay = try start(of: to, in: timeZone)
        guard let end = calendar.date(byAdding: .day, value: 1, to: lastDay)?.addingTimeInterval(-1), first <= end else {
            throw RangeError(from: from, to: to)
        }
        return first...end
    }

    /// How many calendar days a range from ``range(from:to:in:)`` covers (23- and 25-hour days count as one).
    static func dayCount(_ range: ClosedRange<Date>, in timeZone: TimeZone) -> Int {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: range.lowerBound), to: calendar.startOfDay(for: range.upperBound)).day ?? 0
        return days + 1
    }

    /// Whether two ranges share any moment.
    static func overlaps(_ a: ClosedRange<Date>, _ b: ClosedRange<Date>) -> Bool { a.overlaps(b) }

    /// The tool-facing error for a range that ends before it starts.
    struct RangeError: Error, LocalizedError, Equatable {
        let from: String
        let to: String
        var errorDescription: String? { "The range \(from) to \(to) ends before it starts." }
    }
}
