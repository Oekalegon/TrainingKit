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
        /// What the numbers mean, so they are not guessed.
        public var notes: [String]
    }

    public static let name = "get_athlete_profile"
    public static let description = """
        The athlete's current thresholds and settings: heart-rate rest, maximum and threshold, running threshold pace, power \
        thresholds, body mass, the grade-cost curve in use, time zone and week start. Call it first, to read other results against.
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
            notes: [
                "Heart rate is in beats per minute, pace in seconds per kilometre, power in watts, body mass in kilograms.",
                "Settings change over time; every result about a past day is judged against the settings in effect on that day.",
                "Every result's dataAsOf says how current the data is. Days after latestActivityStart may hold workouts that haven't arrived yet: "
                    + "say so before judging them. lastPhoneLink is when the phone was last heard from, not proof that everything was sent. "
                    + "Missing means unknown.",
            ])
    }
}
