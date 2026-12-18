import Foundation

/// What a workout's source holds besides its route: cadence, running dynamics and power over time, and
/// the device's own elevation totals.
public struct WorkoutSeries: Sendable, Hashable {
    /// The cadence series; empty when the source has none, `nil` when it wasn't read.
    public var cadence: [CadenceSample]?
    /// Vertical oscillation, ground contact time and stride length; empty when the source has none,
    /// `nil` when they weren't read.
    public var runningDynamics: RunningDynamicsSeries?
    /// The power series; empty when the source has none, `nil` when it wasn't read.
    public var power: [PowerSample]?
    /// The kind of device the power came from; `nil` when the power wasn't read or there is none.
    public var powerSource: PowerSource?
    /// The device's ascent and descent, if it recorded any.
    public var recordedElevation: RecordedElevation?

    /// Creates a reading.
    ///
    /// - Parameters:
    ///   - cadence: The cadence series.
    ///   - runningDynamics: The running-dynamics series.
    ///   - recordedElevation: The device's ascent and descent.
    ///   - power: The power series.
    ///   - powerSource: The kind of device the power came from.
    public init(
        cadence: [CadenceSample]? = nil, runningDynamics: RunningDynamicsSeries? = nil,
        recordedElevation: RecordedElevation? = nil, power: [PowerSample]? = nil,
        powerSource: PowerSource? = nil
    ) {
        self.cadence = cadence
        self.runningDynamics = runningDynamics
        self.recordedElevation = recordedElevation
        self.power = power
        self.powerSource = powerSource
    }
}
