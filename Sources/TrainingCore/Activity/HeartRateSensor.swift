import Foundation

/// The device that measured an ``Activity``'s heart rate, as its source recorded it: a chest or
/// arm strap, earbuds, or the watch itself.
///
/// Every value is optional: a source reports what it has. A `HeartRateSensor` with no values at all means
/// the source was read and didn't say, which is not the same as ``Activity/heartRateSensor`` being `nil`
/// (never read). The names can contain the athlete's own name (a watch is often called after its owner),
/// so this belongs in local-only storage like the rest of the activity.
public struct HeartRateSensor: Sendable, Codable, Hashable {
    /// The device's name, e.g. "COROS HEART RATE 75C313".
    public var name: String?
    /// Who made it, e.g. "COROS".
    public var manufacturer: String?
    /// Its model, e.g. "COROS HR31" or "Watch".
    public var model: String?
    /// Its hardware version.
    public var hardwareVersion: String?
    /// Its firmware version.
    public var firmwareVersion: String?
    /// The source that wrote the samples, e.g. a watch's or an app's name.
    public var sourceName: String?

    /// Creates a sensor; with no arguments, one nothing is known about.
    ///
    /// - Parameters:
    ///   - name: The device's name.
    ///   - manufacturer: Who made it.
    ///   - model: Its model.
    ///   - hardwareVersion: Its hardware version.
    ///   - firmwareVersion: Its firmware version.
    ///   - sourceName: The source that wrote the samples.
    public init(
        name: String? = nil, manufacturer: String? = nil, model: String? = nil,
        hardwareVersion: String? = nil, firmwareVersion: String? = nil, sourceName: String? = nil
    ) {
        self.name = name
        self.manufacturer = manufacturer
        self.model = model
        self.hardwareVersion = hardwareVersion
        self.firmwareVersion = firmwareVersion
        self.sourceName = sourceName
    }

    /// Whether the source had no value at all.
    public var isEmpty: Bool {
        [name, manufacturer, model, hardwareVersion, firmwareVersion, sourceName].allSatisfy { $0 == nil }
    }

    /// The sensor that supplied the most readings, or `nil` when `readings` is empty.
    ///
    /// Values naming the same name, manufacturer and model are one device, however its versions or source
    /// differ; the fullest of them is returned. A device that says what it is beats one that doesn't, however
    /// many readings each has; a tie goes to the one listed first.
    ///
    /// - Parameter readings: Sensors with how many readings each supplied; a sensor may be listed repeatedly.
    package static func main(of readings: [(sensor: HeartRateSensor, count: Int)]) -> HeartRateSensor? {
        var groups: [HeartRateSensor: (best: HeartRateSensor, count: Int)] = [:]
        var order: [HeartRateSensor] = []
        for (sensor, count) in readings {
            let key = sensor.deviceKey
            if let group = groups[key] {
                let best = sensor.fieldCount > group.best.fieldCount ? sensor : group.best
                groups[key] = (best, group.count + count)
            } else {
                order.append(key)
                groups[key] = (sensor, count)
            }
        }
        let described = order.filter(\.describesDevice)
        var main: (best: HeartRateSensor, count: Int)?
        for key in described.isEmpty ? order : described {
            if let group = groups[key], group.count > main?.count ?? -1 { main = group }
        }
        return main?.best
    }

    /// What tells one device from another: its name, manufacturer and model, or for samples that name no
    /// device, everything.
    private var deviceKey: HeartRateSensor {
        describesDevice ? HeartRateSensor(name: name, manufacturer: manufacturer, model: model) : self
    }

    private var fieldCount: Int {
        [name, manufacturer, model, hardwareVersion, firmwareVersion, sourceName].count { $0 != nil }
    }

    /// Whether anything is known about the device itself, not just who wrote the samples.
    private var describesDevice: Bool {
        name != nil || manufacturer != nil || model != nil
    }
}
