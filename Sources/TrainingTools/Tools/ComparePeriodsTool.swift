import Foundation
import TrainingCore

/// `compare_periods`: two date ranges side by side with the differences worked out in code, for "this block against the last".
public struct ComparePeriodsTool: TrainingTool {
    /// The two ranges.
    public struct Input: ToolInput {
        public var aFrom: String
        public var aTo: String
        public var bFrom: String
        public var bTo: String

        public init(aFrom: String, aTo: String, bFrom: String, bTo: String) {
            self.aFrom = aFrom
            self.aTo = aTo
            self.bFrom = bFrom
            self.bTo = bTo
        }

        public static let example = Input(aFrom: "2026-12-14", aTo: "2026-12-20", bFrom: "2026-12-07", bTo: "2026-12-13")
    }

    /// The totals of one period.
    public struct Totals: Codable, Sendable, Equatable {
        public var from: String
        public var to: String
        public var days: Int
        public var activityCount: Int
        public var distanceMeters: Double
        public var durationSeconds: Double
        public var load: Double
        /// Share of heart-rate time in zones 1 and 2; `nil` without heart rate.
        public var easyShare: Double?
        public var includesPlanned: Bool
    }

    /// One figure in both periods.
    public struct Change: Codable, Sendable, Equatable {
        public var metric: String
        public var a: Double
        public var b: Double
        /// `a` minus `b`.
        public var difference: Double
        /// The difference over `b`; `nil` when `b` is zero.
        public var fraction: Double?
    }

    /// What the tool returns.
    public struct Output: Codable, Sendable, Equatable {
        public var a: Totals
        public var b: Totals
        /// Totals per day too, so periods of different length compare fairly.
        public var changes: [Change]
        public var notes: [String]
    }

    public static let name = "compare_periods"
    public static let description = """
        Compares two date ranges (a against b): distance, duration, load and activity count, in total and per day, with the \
        differences and fractional changes worked out. Use it for "this block against the last" instead of subtracting yourself.
        """
    public static let isMutating = false

    public init() {}

    public func run(_ input: Input, context: ToolContext) async throws -> Output {
        let a = try await totals(input.aFrom, input.aTo, context: context)
        let b = try await totals(input.bFrom, input.bTo, context: context)
        func change(_ name: String, _ x: Double, _ y: Double) -> Change {
            Change(metric: name, a: x, b: y, difference: x - y, fraction: y != 0 ? (x - y) / y : nil)
        }
        var changes = [
            change("distance_meters", a.distanceMeters, b.distanceMeters), change("duration_seconds", a.durationSeconds, b.durationSeconds),
            change("load", a.load, b.load), change("activity_count", Double(a.activityCount), Double(b.activityCount)),
        ]
        if let x = a.easyShare, let y = b.easyShare { changes.append(change("easy_share", x, y)) }
        changes += [
            change("distance_meters_per_day", a.distanceMeters / Double(a.days), b.distanceMeters / Double(b.days)),
            change("duration_seconds_per_day", a.durationSeconds / Double(a.days), b.durationSeconds / Double(b.days)),
            change("load_per_day", a.load / Double(a.days), b.load / Double(b.days)),
        ]
        var notes = ["Load is TRIMP. Fractions are the difference over b."]
        if a.days != b.days { notes.append("The periods differ in length (\(a.days) and \(b.days) days): compare the per-day figures.") }
        if ToolDay.overlaps(try ToolDay.range(from: input.aFrom, to: input.aTo, in: context.athlete.timeZone), try ToolDay.range(from: input.bFrom, to: input.bTo, in: context.athlete.timeZone)) {
            notes.append("The periods overlap, so days in both are counted in each.")
        }
        if a.includesPlanned || b.includesPlanned { notes.append("A period reaches past today, so part of it is planned, not done.") }
        return Output(a: a, b: b, changes: changes, notes: notes)
    }

    private func totals(_ from: String, _ to: String, context: ToolContext) async throws -> Totals {
        let stats = try await GetPeriodStatsTool().run(.init(from: from, to: to), context: context)
        let range = try ToolDay.range(from: from, to: to, in: context.athlete.timeZone)
        let days = ToolDay.dayCount(range, in: context.athlete.timeZone)
        return Totals(
            from: from, to: to, days: days, activityCount: stats.activityCount, distanceMeters: stats.distanceMeters,
            durationSeconds: stats.durationSeconds, load: stats.load, easyShare: stats.easyShare, includesPlanned: stats.includesPlanned)
    }
}
