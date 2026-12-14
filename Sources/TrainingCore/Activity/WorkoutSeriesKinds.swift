/// Which of a workout's series a ``WorkoutSeriesReading`` is asked for.
public struct WorkoutSeriesKinds: OptionSet, Sendable, Hashable {
    public let rawValue: Int

    /// Creates a set from its raw value.
    public init(rawValue: Int) { self.rawValue = rawValue }

    /// The cadence series, and with it the device's elevation totals.
    public static let cadence = WorkoutSeriesKinds(rawValue: 1)
    /// Vertical oscillation, ground contact time and stride length.
    public static let runningDynamics = WorkoutSeriesKinds(rawValue: 2)
    /// Running or cycling power (IOS-128).
    public static let power = WorkoutSeriesKinds(rawValue: 4)
    /// Every series.
    public static let all: WorkoutSeriesKinds = [.cadence, .runningDynamics, .power]
}
