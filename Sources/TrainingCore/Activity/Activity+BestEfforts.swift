import Foundation

extension Activity {
    /// Works ``bestEfforts`` out again from ``speed`` and ``sport``. Every ``ActivityStore`` calls
    /// this when it writes an activity.
    public mutating func updateBestEfforts() {
        bestEfforts = BestEffortCalculator().bestEfforts(of: self)
        updatePowerEfforts()
    }

    /// Works ``powerEfforts`` out again from the power, heart rate, speed and altitude (IOS-185).
    public mutating func updatePowerEfforts() {
        powerEfforts = PowerEffortCalculator().efforts(of: self)
    }

    /// Whether the power has readings whose ``powerEfforts`` haven't been worked out.
    var lacksPowerEfforts: Bool {
        powerEfforts == nil && powerSamples?.isEmpty == false
    }

    /// This activity with ``bestEfforts`` worked out; see ``updateBestEfforts()``.
    public var withBestEfforts: Activity {
        var copy = self
        copy.updateBestEfforts()
        return copy
    }
}
