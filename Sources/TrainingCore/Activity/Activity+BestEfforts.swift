import Foundation

extension Activity {
    /// Works ``bestEfforts`` out again from ``speed`` and ``sport``. Every ``ActivityStore`` calls
    /// this when it writes an activity.
    public mutating func updateBestEfforts() {
        bestEfforts = BestEffortCalculator().bestEfforts(of: self)
    }

    /// This activity with ``bestEfforts`` worked out; see ``updateBestEfforts()``.
    public var withBestEfforts: Activity {
        var copy = self
        copy.updateBestEfforts()
        return copy
    }
}
