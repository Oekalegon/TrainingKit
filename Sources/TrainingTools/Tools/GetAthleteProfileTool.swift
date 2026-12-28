import Foundation
import TrainingCore

/// `get_athlete_profile`: the thresholds, zones and curves the athlete's numbers are judged against.
///
/// Only what analysis needs. The name, sex, date of birth and picture are never returned.
public struct GetAthleteProfileTool: TrainingTool {
    /// The tool has no input.
    public typealias Input = NoToolInput

    /// What the tool returns.
    public struct Output: Codable, Sendable, Equatable {
        /// A heart-rate setting.
        public struct HeartRate: Codable, Sendable, Equatable {
            public var restingBPM: Double
            public var maxBPM: Double
            public var lactateThresholdBPM: Double?
            /// How the zones are worked out from these, for example a percentage of the maximum or of the reserve.
            public var zoneMethod: String
            /// The day these settings took effect, `yyyy-MM-dd`.
            public var effectiveFrom: String
        }

        /// A power threshold for a sport and power source.
        public struct PowerThreshold: Codable, Sendable, Equatable {
            public var sport: String
            public var watts: Double
            public var effectiveFrom: String
        }

        /// The grade-cost curve used for grade-adjusted pace.
        public struct GradeCurve: Codable, Sendable, Equatable {
            /// 1 is the standard curve; 1.1 makes a climb cost 10 % more of the standard curve's extra cost.
            public var uphillScale: Double
            public var downhillScale: Double
            /// Whether the athlete's own fitted curve is in use rather than the standard one.
            public var isPersonal: Bool
        }

        /// When the athlete can run on one weekday, and which runs they want there.
        public struct RunningDay: Codable, Sendable, Equatable {
            /// The lowercase weekday name, for example `monday`.
            public var weekday: String
            /// Whether the athlete can run that day at all.
            public var available: Bool
            /// The free parts of the day: `morning`, `afternoon`, `evening`.
            public var parts: [String]
            /// The free parts a long run fits in.
            public var longRunParts: [String]
            /// The free parts with a track at hand.
            public var trackParts: [String]
            /// How many runs the athlete wants that day.
            public var runs: Int
            /// The athlete can run but would rather keep the day free.
            public var preferablyFree: Bool
            /// The run types the athlete named for this day: `recovery`, `easy`, `long`, `threshold`, `interval`.
            public var namedRunTypes: [String]
            /// Every run type that may go on this day: all of them when the day names none, otherwise the named ones and the
            /// types no day names.
            public var allowedRunTypes: [String]
        }

        public var today: String
        public var timeZone: String
        public var mainSport: String
        /// The lowercase weekday name a week starts on, for example `monday`.
        public var weekStartsOn: String
        public var heightCentimeters: Double?
        public var bodyMassKilograms: Double?
        public var heartRate: HeartRate?
        /// The running threshold pace in seconds per kilometre, from the pace model in effect today.
        public var thresholdPaceSecondsPerKilometer: Double
        public var powerThresholds: [PowerThreshold]
        public var gradeCurve: GradeCurve
        /// The seven weekdays, the week's first day first; empty when the athlete has set no availability.
        public var runningDays: [RunningDay]
        /// What the numbers mean, so they are not guessed.
        public var notes: [String]
    }

    public static let name = "get_athlete_profile"
    public static let description = """
        The athlete's current thresholds and settings: heart-rate rest, maximum and threshold, running threshold pace, power \
        thresholds, body mass, the grade-cost curve in use, time zone, week start and the weekdays the athlete can run on, with the \
        runs they want there. Call it first, to read other results against, and before placing workouts.
        """
    public static let isMutating = false

    public init() {}

    public func run(_ input: NoToolInput, context: ToolContext) async throws -> Output {
        let athlete = context.athlete
        let zone = athlete.timeZone
        let heartRate = athlete.heartRateZoneSettings(asOf: context.today).map {
            Output.HeartRate(
                restingBPM: $0.restingHeartRateBPM, maxBPM: $0.maxHeartRateBPM, lactateThresholdBPM: $0.lactateThresholdHeartRateBPM,
                zoneMethod: ToolNames.zoneMethod($0.zoneMethod), effectiveFrom: ToolDay.string($0.effectiveDate, in: zone))
        }
        // The latest threshold in effect for each sport and source.
        var latest: [String: PowerThresholdSettings] = [:]
        for setting in athlete.powerThresholdHistory.sorted(by: { $0.effectiveDate < $1.effectiveDate })
        where setting.effectiveDate <= context.today {
            latest["\(ToolSport.name(setting.sport))/\(setting.powerSource)"] = setting
        }
        let power = latest.values.sorted { ToolSport.name($0.sport) < ToolSport.name($1.sport) }.map {
            Output.PowerThreshold(
                sport: ToolSport.name($0.sport), watts: $0.thresholdWatts, effectiveFrom: ToolDay.string($0.effectiveDate, in: zone))
        }
        let curve = athlete.gradeCostModel(asOf: context.today)
        return Output(
            today: ToolDay.string(context.today, in: zone), timeZone: zone.identifier, mainSport: ToolSport.name(athlete.mainSport),
            weekStartsOn: String(describing: athlete.weekStartsOn), heightCentimeters: athlete.heightCentimeters,
            bodyMassKilograms: athlete.bodyMassKilograms(asOf: context.today), heartRate: heartRate,
            thresholdPaceSecondsPerKilometer: athlete.paceModel(asOf: context.today).thresholdPaceSecondsPerKilometer,
            powerThresholds: power,
            gradeCurve: .init(
                uphillScale: curve.uphillScale, downhillScale: curve.downhillScale, isPersonal: athlete.gradeCostFits.count >= 2 && !athlete.gradeCostSettings.isEmpty),
            runningDays: Self.runningDays(athlete),
            notes: [
                "runningDays is what the athlete set for planning: put a run only on an available day, a type only on a day that "
                    + "allows it, a long run only in longRunParts, and use a preferablyFree day last. The draft tools report "
                    + "weekdayPreference findings for all but preferablyFree. "
                    + "An empty list means nothing is set, so ask. How many runs a week the athlete wants isn't given here.",
                "Run types are not the same words as a workout's sessionType: threshold is a tempo session, and threshold and interval "
                    + "are the two hard types, so count other hard sessions such as hill_repeats as one of them.",
                "Heart rate is in beats per minute, pace in seconds per kilometre, power in watts, body mass in kilograms.",
                "Settings change over time; every result about a past day is judged against the settings in effect on that day.",
                "Every result's dataAsOf says how current the data is. Days after latestActivityStart may hold workouts that haven't arrived yet: "
                    + "say so before judging them. lastPhoneLink is when the phone was last heard from, not proof that everything was sent. "
                    + "Missing means unknown.",
            ])
    }

    private static func runningDays(_ athlete: AthleteProfile) -> [Output.RunningDay] {
        let availability = athlete.runAvailability
        guard !availability.slots.isEmpty else { return [] }
        let first = athlete.weekStartsOn.rawValue
        return (0..<7).compactMap { Weekday(rawValue: (first - 1 + $0) % 7 + 1) }.map { weekday in
            let parts = DaySlot.allCases.filter { availability[weekday].contains($0) }
            let named = availability.dayRunTypes[weekday] ?? []
            let allowed = availability.runTypes(on: weekday)
            return Output.RunningDay(
                weekday: String(describing: weekday), available: !parts.isEmpty, parts: parts.map(\.rawValue),
                longRunParts: parts.filter { availability[weekday, $0].longRunPossible }.map(\.rawValue),
                trackParts: parts.filter { availability[weekday, $0].trackAvailable }.map(\.rawValue),
                runs: availability.runs(on: weekday), preferablyFree: availability.isPreferablyFree(weekday),
                namedRunTypes: parts.isEmpty ? [] : RunType.allCases.filter { named.contains($0) }.map(\.rawValue),
                allowedRunTypes: RunType.allCases.filter { allowed.contains($0) }.map(\.rawValue))
        }
    }
}
