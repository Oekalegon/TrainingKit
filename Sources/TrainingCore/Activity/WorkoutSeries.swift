import Foundation

/// What a workout's source holds besides its route: cadence and running dynamics over time, and
/// the device's own elevation totals.
public struct WorkoutSeries: Sendable, Hashable {
    /// The cadence series; empty when the source has none, `nil` when it wasn't read.
    public var cadence: [CadenceSample]?
    /// Vertical oscillation, ground contact time and stride length; empty when the source has none,
    /// `nil` when they weren't read.
    public var runningDynamics: RunningDynamicsSeries?
    /// The device's ascent and descent, if it recorded any.
    public var recordedElevation: RecordedElevation?

    /// Creates a reading.
    ///
    /// - Parameters:
    ///   - cadence: The cadence series.
    ///   - runningDynamics: The running-dynamics series.
    ///   - recordedElevation: The device's ascent and descent.
    public init(
        cadence: [CadenceSample]? = nil, runningDynamics: RunningDynamicsSeries? = nil,
        recordedElevation: RecordedElevation? = nil
    ) {
        self.cadence = cadence
        self.runningDynamics = runningDynamics
        self.recordedElevation = recordedElevation
    }
}
