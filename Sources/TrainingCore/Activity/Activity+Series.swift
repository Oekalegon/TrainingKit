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
        // A re-read that finds nothing (the source's readings were deleted) doesn't wipe the power that is stored: the
        // backfill reads again an activity that has power but no source (IOS-184).
        if let samples = update.powerSamples, !(samples.isEmpty && powerSamples?.isEmpty == false) {
            powerSamples = samples
        }
        if let source = update.powerSource {
            powerSource = source
        }
        if let recorded = update.recordedElevation {
            recordedElevation = recorded
        }
        if update.powerSamples != nil || update.elevationSamples != nil { updatePowerEfforts() }
    }
}
