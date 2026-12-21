import Foundation
import TrainingCore

/// `get_activity`: one activity in detail (summary, zone time, kilometre splits, workout steps, best efforts),
/// with downsampled heart-rate and speed streams only when asked for.
///
/// Never returns the route, the location or the notes. A model that wants a sample series asks for it by name,
/// so the default answer stays small.
public struct GetActivityTool: TrainingTool {
    /// Which activity, and which streams to include.
    public struct Input: ToolInput {
        /// The `id` from `list_activities`.
        public var id: String
        /// Streams to include, any of `heart_rate` and `speed`. None by default.
        public var streams: [String]?
        /// The most points per stream, 100 by default and at most 500. Samples are averaged into equal time buckets.
        public var maxPoints: Int?

        public init(id: String, streams: [String]? = nil, maxPoints: Int? = nil) {
            self.id = id
            self.streams = streams
            self.maxPoints = maxPoints
        }

        public static let example = Input(id: "6F9619FF-8B86-D011-B42D-00C04FC964FF", streams: ["heart_rate"], maxPoints: 100)
    }

    /// One kilometre (or the last part of one).
    public struct Split: Codable, Sendable, Equatable {
        /// The 1-based number of the kilometre.
        public var kilometer: Int
        public var distanceMeters: Double
        public var durationSeconds: Double
        public var paceSecondsPerKilometer: Double
    }

    /// One step of a structured workout, as it was done.
    public struct Step: Codable, Sendable, Equatable {
        /// The 0-based block of the workout, for example the warm-up, the main set or the cool-down.
        public var block: Int
        /// The 0-based repetition of the block, for interval sets.
        public var repetition: Int
        /// The 0-based step within that repetition.
        public var step: Int
        public var durationSeconds: Double
        public var distanceMeters: Double?
        public var paceSecondsPerKilometer: Double?
        public var averageHeartRateBPM: Double?
        public var wasGoalMet: Bool?
    }

    /// A best effort over a distance.
    public struct Effort: Codable, Sendable, Equatable {
        public var distanceMeters: Double
        public var durationSeconds: Double
    }

    /// One downsampled point: seconds since the start and the value.
    public struct Point: Codable, Sendable, Equatable {
        public var seconds: Double
        public var value: Double
    }

    /// What the tool returns.
    public struct Output: Codable, Sendable, Equatable {
        public var id: UUID
        /// The day it started, `yyyy-MM-dd`.
        public var date: String
        public var sport: String
        public var title: String?
        public var durationSeconds: Double
        public var distanceMeters: Double?
        public var averageHeartRateBPM: Double?
        public var load: Double
        public var loadMethod: String
        public var secondsInHeartRateZone: [Double]
        public var perceivedExertion: Int?
        public var elevationGainMeters: Double?
        public var elevationLossMeters: Double?
        public var averageCadence: Double?
        public var temperatureCelsius: Double?
        /// Power decoupling in percent (first against second half, power per heartbeat) for an activity of an hour or more with power and heart rate; `nil` otherwise.
        public var powerDecouplingPercent: Double?
        public var splits: [Split]
        public var steps: [Step]
        public var bestEfforts: [Effort]
        /// Downsampled heart rate in bpm; empty unless asked for.
        public var heartRate: [Point]
        /// Downsampled speed in metres per second; empty unless asked for.
        public var speed: [Point]
    }

    public static let name = "get_activity"
    public static let description = """
        One completed activity in detail: summary, load, time in heart-rate zones, kilometre splits (estimated from speed samples, pauses skipped), structured-workout steps and best \
        efforts. Heart-rate and speed streams are left out unless named in `streams`, and then downsampled to at most maxPoints. \
        Never includes the route, location or notes. Take the id from list_activities.
        """
    public static let isMutating = false

    public static let defaultPoints = 100
    public static let maximumPoints = 500

    public init() {}

    public func run(_ input: Input, context: ToolContext) async throws -> Output {
        guard let id = UUID(uuidString: input.id) else { throw NotFound(text: input.id) }
        let requested = try Self.streams(input.streams)
        guard let activity = try await context.stores.activityStore.activity(id: id) else { throw NotFound(text: input.id) }
        let summary = StatisticsCalculator().summary(for: activity, athlete: context.athlete)
        let points = min(max(input.maxPoints ?? Self.defaultPoints, 2), Self.maximumPoints)
        return Output(
            id: activity.id, date: ToolDay.string(activity.start, in: context.athlete.timeZone), sport: ToolSport.name(activity.sport),
            title: activity.title, durationSeconds: summary.movingTime, distanceMeters: summary.distanceMeters,
            averageHeartRateBPM: summary.averageHeartRateBPM, load: summary.load.value,
            loadMethod: ToolNames.loadMethod(summary.load.method),
            secondsInHeartRateZone: ListActivitiesTool.zoneSeconds(summary.timeInZone),
            perceivedExertion: activity.perceivedExertion, elevationGainMeters: activity.elevation?.gainMeters,
            elevationLossMeters: activity.elevation?.lossMeters, averageCadence: activity.cadence?.mean,
            temperatureCelsius: activity.weather?.temperatureCelsius,
            powerDecouplingPercent: PowerDecouplingCalculator().decoupling(of: activity)?.percent, splits: Self.splits(of: activity),
            steps: activity.steps.map {
                Step(
                    block: $0.block, repetition: $0.repetition, step: $0.step, durationSeconds: $0.duration,
                    distanceMeters: $0.distanceMeters, paceSecondsPerKilometer: $0.averagePaceSecondsPerKilometer,
                    averageHeartRateBPM: $0.averageHeartRateBPM, wasGoalMet: $0.wasGoalMet)
            },
            bestEfforts: (activity.bestEfforts ?? []).map { Effort(distanceMeters: $0.distanceMeters, durationSeconds: $0.duration) },
            heartRate: requested.contains("heart_rate")
                ? Self.downsample(activity.heartRate.map { ($0.time, $0.bpm) }, from: activity.start, points: points) : [],
            speed: requested.contains("speed")
                ? Self.downsample(activity.speed.map { ($0.time, $0.metersPerSecond) }, from: activity.start, points: points) : [])
    }

    /// Validates the stream names.
    static func streams(_ names: [String]?) throws -> Set<String> {
        let known: Set<String> = ["heart_rate", "speed"]
        let given = Set((names ?? []).map { $0.lowercased() })
        if let unknown = given.subtracting(known).sorted().first { throw UnknownStream(text: unknown) }
        return given
    }

    /// Averages samples into at most `points` equal time buckets, each placed at the mean time of its samples.
    static func downsample(_ samples: [(Date, Double)], from start: Date, points: Int) -> [Point] {
        let sorted = samples.sorted { $0.0 < $1.0 }
        guard let first = sorted.first, let last = sorted.last else { return [] }
        let span = last.0.timeIntervalSince(first.0)
        guard sorted.count > points, span > 0 else {
            return sorted.map { Point(seconds: ($0.0.timeIntervalSince(start)).rounded(), value: $0.1) }
        }
        var sums = [Double](repeating: 0, count: points), times = sums, counts = [Int](repeating: 0, count: points)
        for (time, value) in sorted {
            let bucket = min(points - 1, Int(time.timeIntervalSince(first.0) / span * Double(points)))
            sums[bucket] += value
            times[bucket] += time.timeIntervalSince(start)
            counts[bucket] += 1
        }
        return (0..<points).compactMap { bucket in
            counts[bucket] > 0
                ? Point(seconds: (times[bucket] / Double(counts[bucket])).rounded(), value: sums[bucket] / Double(counts[bucket])) : nil
        }
    }

    /// Kilometre splits worked out from the speed samples (distance is speed times the time to the next sample).
    ///
    /// Intervals between samples longer than `maximumGap` seconds are skipped, so pauses add neither distance nor time. The result is an
    /// estimate and can differ a little from `distanceMeters`. The last split may be shorter than a kilometre. Empty without speed samples.
    static func splits(of activity: Activity, maximumGap: TimeInterval = 30) -> [Split] {
        let samples = activity.speed.sorted { $0.time < $1.time }
        guard samples.count > 1 else { return [] }
        var result: [Split] = []
        var splitDistance = 0.0, splitTime = 0.0
        for (sample, next) in zip(samples, samples.dropFirst()) {
            var remainingTime = next.time.timeIntervalSince(sample.time)
            // A long gap is a pause or a dropout, not running: holding the last speed across it would invent distance.
            guard remainingTime > 0, remainingTime <= maximumGap, sample.metersPerSecond > 0 else { continue }
            while remainingTime > 0 {
                let toGo = 1000 - splitDistance
                let possible = sample.metersPerSecond * remainingTime
                if possible >= toGo {
                    let time = toGo / sample.metersPerSecond
                    splitTime += time
                    remainingTime -= time
                    result.append(Split(
                        kilometer: result.count + 1, distanceMeters: 1000, durationSeconds: splitTime, paceSecondsPerKilometer: splitTime))
                    splitDistance = 0
                    splitTime = 0
                } else {
                    splitDistance += possible
                    splitTime += remainingTime
                    remainingTime = 0
                }
            }
        }
        if splitDistance >= 100 {
            result.append(Split(
                kilometer: result.count + 1, distanceMeters: splitDistance, durationSeconds: splitTime,
                paceSecondsPerKilometer: splitTime / splitDistance * 1000))
        }
        return result
    }

    /// The tool-facing error for an id that matches no activity.
    struct NotFound: Error, LocalizedError, Equatable {
        let text: String
        var errorDescription: String? { "No activity with id '\(text)'. Take an id from list_activities." }
    }

    /// The tool-facing error for a stream name we do not know.
    struct UnknownStream: Error, LocalizedError, Equatable {
        let text: String
        var errorDescription: String? { "'\(text)' is not a stream. Use heart_rate or speed." }
    }
}
