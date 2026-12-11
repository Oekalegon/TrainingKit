import Foundation

/// A device that measured an ``Activity``'s heart rate, as its source recorded it: a chest or
/// arm strap, earbuds, or the watch itself.
///
/// Every value is optional: a source reports what it has. A `HeartRateSensor` with no values at all means
/// the source didn't say; ``Activity/heartRateSensors`` leaves such a one out. The names can contain the athlete's own name (a watch is often called after its owner),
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
    /// How many of the activity's heart-rate readings it supplied.
    public var readingCount: Int

    /// Creates a sensor; with no arguments, one nothing is known about.
    ///
    /// - Parameters:
    ///   - name: The device's name.
    ///   - manufacturer: Who made it.
    ///   - model: Its model.
    ///   - hardwareVersion: Its hardware version.
    ///   - firmwareVersion: Its firmware version.
    ///   - sourceName: The source that wrote the samples.
    ///   - readingCount: How many heart-rate readings it supplied.
    public init(
        name: String? = nil, manufacturer: String? = nil, model: String? = nil,
        hardwareVersion: String? = nil, firmwareVersion: String? = nil, sourceName: String? = nil,
        readingCount: Int = 0
    ) {
        self.name = name
        self.manufacturer = manufacturer
        self.model = model
        self.hardwareVersion = hardwareVersion
        self.firmwareVersion = firmwareVersion
        self.sourceName = sourceName
        self.readingCount = readingCount
    }

    /// Whether the source had no value at all about the sensor.
    public var isEmpty: Bool {
        [name, manufacturer, model, hardwareVersion, firmwareVersion, sourceName].allSatisfy { $0 == nil }
    }

    /// Each sensor once with its readings added up, the one with the most first; a tie keeps the order given.
    ///
    /// Values naming the same name, manufacturer and model are one device, however its versions or source
    /// differ; the fullest of them is kept. Values the source said nothing in are left out.
    ///
    /// - Parameter sensors: The sensors with their ``readingCount``; a sensor may be listed repeatedly.
    package static func ranked(_ sensors: [HeartRateSensor]) -> [HeartRateSensor] {
        var groups: [HeartRateSensor: HeartRateSensor] = [:]
        var order: [HeartRateSensor] = []
        for sensor in sensors where !sensor.isEmpty {
            let key = sensor.deviceKey
            if let group = groups[key] {
                var best = sensor.fieldCount > group.fieldCount ? sensor : group
                best.readingCount = group.readingCount + sensor.readingCount
                groups[key] = best
            } else {
                order.append(key)
                groups[key] = sensor
            }
        }
        // Sorted by position as well, as `sorted` doesn't promise to keep the order of a tie.
        return order.compactMap { groups[$0] }.enumerated()
            .sorted { ($0.element.readingCount, $1.offset) > ($1.element.readingCount, $0.offset) }
            .map(\.element)
    }

    /// What tells one device from another: its name, manufacturer and model, or for samples that name no
    /// device, the source.
    private var deviceKey: HeartRateSensor {
        describesDevice
            ? HeartRateSensor(name: name, manufacturer: manufacturer, model: model)
            : HeartRateSensor(sourceName: sourceName)
    }

    private var fieldCount: Int {
        [name, manufacturer, model, hardwareVersion, firmwareVersion, sourceName].count { $0 != nil }
    }

    /// Whether anything is known about the device itself, not just who wrote the samples.
    private var describesDevice: Bool {
        name != nil || manufacturer != nil || model != nil
    }
}
