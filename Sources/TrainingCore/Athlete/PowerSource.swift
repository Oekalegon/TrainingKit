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

    /// What an activity's power counts as while its source isn't recorded (``Activity/powerSource`` is `nil` until
    /// it is read, IOS-184): every power series read before the source was recorded came from the Watch (IOS-128).
    public static let unrecordedDefault = PowerSource.appleWatch

    /// The kind of device a power reading came from, judged from the app that wrote it to Health (IOS-184).
    ///
    /// - A Stryd pod writes through its own app, so a source named like Stryd is ``stryd``.
    /// - The Watch writes through Health itself (bundle identifiers starting `com.apple.health`), so for a run that
    ///   is ``appleWatch``.
    /// - Any other app's running power, and every ride's power (the Watch has no power sensor of its own for
    ///   cycling, so a meter sent it), is ``powerMeter``.
    ///
    /// - Parameters:
    ///   - sport: The sport of the workout, running or cycling.
    ///   - bundleIdentifier: The bundle identifier of the app that wrote the readings.
    ///   - name: The name of that app or device, for a source whose bundle identifier doesn't say.
    public static func source(of sport: Sport, bundleIdentifier: String, name: String = "") -> PowerSource {
        if bundleIdentifier.localizedCaseInsensitiveContains("stryd") || name.localizedCaseInsensitiveContains("stryd") {
            return .stryd
        }
        if sport == .running, bundleIdentifier.hasPrefix("com.apple.health") { return .appleWatch }
        return .powerMeter
    }
}
