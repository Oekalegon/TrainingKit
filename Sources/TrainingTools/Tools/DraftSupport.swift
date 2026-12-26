import Foundation
import TrainingCore

/// What a draft tool refuses, in words the model can act on.
struct DraftRefused: Error, LocalizedError, Equatable {
    let message: String
    var errorDescription: String? { message }

    init(_ message: String) { self.message = message }
}

/// What the draft tools share: the findings returned after every change, and the rules on what may change.
public enum DraftSupport {
    /// A finding on the draft's projected series.
    public struct Finding: Codable, Sendable, Equatable {
        public var day: String
        public var rule: String
        public var severity: String
        public var value: Double
        public var threshold: Double
        public var subject: String?
    }

    /// What the guardrails make of the draft from today on.
    public struct Assessment: Codable, Sendable, Equatable {
        /// Whether there is no finding of `risk` severity.
        public var isAcceptable: Bool
        /// The most severe findings first, at most ``DraftSupport/maximumFindings``.
        public var findings: [Finding]
        /// How many findings there are in all.
        public var findingCount: Int
    }

    /// The most findings a result holds.
    public static let maximumFindings = 20
    /// The most planned workouts one call adds, or a result lists.
    public static let maximumItems = 100
    /// How far ahead of today the draft reaches: the fitness series walks every day up to the last one planned.
    public static let maximumDaysAhead = 730

    /// The longest note a tool writes. Short enough that lists of them stay under the limit on a result's size; a note
    /// the athlete typed in the app may be longer, and is read as it is.
    public static let maximumNotesLength = 500

    /// The notes `text` asks for: trimmed, and `nil` (no notes) when blank.
    static func checkNotes(_ text: String) throws -> String? {
        let notes = PlannedActivity.normalizedNotes(text)
        guard (notes?.count ?? 0) <= maximumNotesLength else {
            throw DraftRefused("Keep notes to \(maximumNotesLength) characters: the reasoning, not the steps.")
        }
        return notes
    }

    static func assessment(_ context: ToolContext) async -> Assessment {
        // Without the completed plans the draft is still assessed, at the unrefined loads.
        let estimator: any PlannedLoadEstimator = (try? await ToolForecast.estimator(context)) ?? TRIMPPlanEstimator()
        let result = await context.sandbox.simulate(
            engine: DefaultSeriesEngine(estimator: estimator), evaluator: PlanEvaluator(), today: context.today)
        let today = start(of: context.today, context)
        let findings = result.evaluation.findings.filter { $0.day >= today }
        func rank(_ severity: Severity) -> Int {
            switch severity {
            case .risk: 0
            case .warning: 1
            case .info: 2
            }
        }
        let sorted = findings.sorted { (rank($0.severity), $0.day) < (rank($1.severity), $1.day) }
        return Assessment(
            isAcceptable: !findings.contains { $0.severity == .risk },
            findings: sorted.prefix(maximumFindings).map {
                Finding(
                    day: ToolDay.string($0.day, in: context.athlete.timeZone), rule: ToolNames.snake($0.rule),
                    severity: ToolNames.snake($0.severity), value: $0.value, threshold: $0.threshold, subject: $0.subject)
            },
            findingCount: findings.count)
    }

    static func start(of date: Date, _ context: ToolContext) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = context.athlete.timeZone
        return calendar.startOfDay(for: date)
    }

    /// The start of the day `text` names, which must be today or later (what is past is history) and at most
    /// ``maximumDaysAhead`` days ahead.
    static func upcomingDay(_ text: String, _ context: ToolContext) throws -> Date {
        let day = try ToolDay.start(of: text, in: context.athlete.timeZone)
        guard day >= start(of: context.today, context) else {
            throw DraftRefused("\(text) is in the past. The draft changes today and later only.")
        }
        guard day <= start(of: context.today, context).addingTimeInterval(Double(maximumDaysAhead) * 86_400) else {
            throw DraftRefused("\(text) is more than two years ahead. Check the year.")
        }
        return day
    }

    /// The draft's planned workout with `id`, if it may be changed.
    static func editableIndex(
        of id: UUID, in plans: [PlannedActivity], today: Date
    ) throws -> Int {
        guard let index = plans.firstIndex(where: { $0.id == id }) else {
            throw DraftRefused("The draft has no planned workout \(id.uuidString). Use diff_sandbox to see what it holds.")
        }
        guard plans[index].completedActivityID == nil else {
            throw DraftRefused("That workout has been completed, so it is history and can't be changed.")
        }
        guard plans[index].date >= today else {
            throw DraftRefused("That workout is in the past. The draft changes today and later only.")
        }
        return index
    }

    static func checkLoad(_ load: Double?) throws {
        if let load, !(load.isFinite && load >= 0 && load <= 10_000) {
            throw DraftRefused("expectedLoad must be a TRIMP load between 0 and 10000.")
        }
    }

    static func checkName(_ name: String) throws -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 80 else {
            throw DraftRefused("A name needs 1 to 80 characters.")
        }
        return trimmed
    }
}
