import Foundation

/// What a workout's source holds besides its route: cadence over time and the device's own
/// elevation totals.
public struct WorkoutSeries: Sendable, Hashable {
    /// The cadence series; empty when the source has none.
    public var cadence: [CadenceSample]
    /// The device's ascent and descent, if it recorded any.
    public var recordedElevation: RecordedElevation?

    /// Creates a reading.
    ///
    /// - Parameters:
    ///   - cadence: The cadence series.
    ///   - recordedElevation: The device's ascent and descent.
    public init(cadence: [CadenceSample], recordedElevation: RecordedElevation? = nil) {
        self.cadence = cadence
        self.recordedElevation = recordedElevation
    }
}
