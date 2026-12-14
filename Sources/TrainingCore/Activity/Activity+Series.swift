import Foundation

extension Activity {
    /// Sets the series in `update`, and the ``elevation`` and ``cadence`` summaries that follow from them.
    ///
    /// - Parameter update: The series to set.
    public mutating func apply(_ update: SeriesUpdate) {
        if let samples = update.elevationSamples {
            elevationSamples = samples
            elevation = ElevationStats(samples: samples) ?? elevation
        }
        if let samples = update.cadenceSamples {
            cadenceSamples = samples
            cadence = CadenceStats(samples: samples) ?? cadence
        }
        if let dynamics = update.runningDynamics {
            runningDynamics = dynamics
        }
        if let samples = update.powerSamples {
            powerSamples = samples
        }
        if let recorded = update.recordedElevation {
            recordedElevation = recorded
        }
    }
}
