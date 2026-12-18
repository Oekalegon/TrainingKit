import Foundation

/// The kind of device an activity's power came from (IOS-180).
///
/// Power from different kinds of device is not on one scale: there is no agreed definition of running power,
/// and a Stryd pod, an Apple Watch and a Garmin read differently for the same effort. A threshold power
/// therefore belongs to a sport *and* a source (see ``PowerThresholdSettings``), and zones are only worked out
/// from power of the same source.
public enum PowerSource: String, Sendable, Codable, Hashable, CaseIterable {
    /// The Apple Watch's own running power (and cycling power read through it).
    case appleWatch
    /// A Stryd foot pod.
    case stryd
    /// A power meter on a bike or another power sensor.
    case powerMeter

    /// What an activity's power counts as while its source isn't recorded (IOS-184 will record it): every
    /// power series read so far came from the Watch (IOS-128).
    public static let unrecordedDefault = PowerSource.appleWatch
}
