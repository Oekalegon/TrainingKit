import Foundation

/// The weather during an ``Activity``, as the device that recorded it noted it (IOS-137).
///
/// Every value is optional: a source reports what it has, and an indoor workout usually has none. A
/// `Weather` with no values at all means the source was read and had nothing, which is not the same as
/// ``Activity/weather`` being `nil` (never read).
public struct Weather: Sendable, Codable, Hashable {
    /// The air temperature, in degrees Celsius.
    public var temperatureCelsius: Double?
    /// The relative humidity, from 0 to 1.
    public var humidity: Double?
    /// What the sky was doing.
    public var condition: WeatherCondition?

    /// Creates a weather report; with no arguments, an empty one.
    public init(temperatureCelsius: Double? = nil, humidity: Double? = nil, condition: WeatherCondition? = nil) {
        self.temperatureCelsius = temperatureCelsius
        self.humidity = humidity
        self.condition = condition
    }

    /// Whether the source had no value at all.
    public var isEmpty: Bool { temperatureCelsius == nil && humidity == nil && condition == nil }

    private enum CodingKeys: String, CodingKey {
        case temperatureCelsius, humidity, condition
    }

    /// Decodes a report, reading a condition a newer version added as none rather than failing.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        temperatureCelsius = try container.decodeIfPresent(Double.self, forKey: .temperatureCelsius)
        humidity = try container.decodeIfPresent(Double.self, forKey: .humidity)
        condition = try container.decodeIfPresent(String.self, forKey: .condition).flatMap(WeatherCondition.init(rawValue:))
    }
}
