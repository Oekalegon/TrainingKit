import Foundation

extension Activity {
    /// Whether the power is still to be read: it never was, or there are readings but not the kind of device they
    /// came from (IOS-184). An activity without power has nothing more to read.
    var lacksPower: Bool {
        powerSamples == nil || (powerSamples?.isEmpty == false && powerSource == nil)
    }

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
        if let source = update.powerSource {
            powerSource = source
        }
        if let recorded = update.recordedElevation {
            recordedElevation = recorded
        }
    }
}
