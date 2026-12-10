import TrainingCore
import Foundation

#if canImport(HealthKit)
import HealthKit

extension Weather {
    /// The weather in a workout's metadata (IOS-137); empty when it holds none.
    init(healthKitMetadata metadata: [String: Any]?) {
        let temperature = (metadata?[HKMetadataKeyWeatherTemperature] as? HKQuantity)
            .flatMap { $0.is(compatibleWith: .degreeCelsius()) ? $0.doubleValue(for: .degreeCelsius()) : nil }
            // A value that isn't a number couldn't be encoded, and would fail the whole import.
            .flatMap { $0.isFinite ? $0 : nil }
        let humidity = (metadata?[HKMetadataKeyWeatherHumidity] as? HKQuantity)
            .flatMap { $0.is(compatibleWith: .percent()) ? Self.fraction($0.doubleValue(for: .percent())) : nil }
        let condition = (metadata?[HKMetadataKeyWeatherCondition] as? NSNumber)
            .flatMap { HKWeatherCondition(rawValue: $0.intValue) }
            .flatMap(WeatherCondition.init(healthKitCondition:))
        self.init(temperatureCelsius: temperature, humidity: humidity, condition: condition)
    }

    /// A humidity from 0 to 1. HealthKit's percent unit is a fraction, but some recorders write 83 or
    /// even 8300 for 83 %, so a larger value is scaled down.
    private static func fraction(_ value: Double) -> Double? {
        guard value.isFinite, value >= 0 else { return nil }
        var value = value
        while value > 1 { value /= 100 }
        return value
    }
}

extension WeatherCondition {
    /// The matching condition, or `nil` for HealthKit's "none" and for ones added later.
    init?(healthKitCondition: HKWeatherCondition) {
        switch healthKitCondition {
        case .clear: self = .clear
        case .fair: self = .fair
        case .partlyCloudy: self = .partlyCloudy
        case .mostlyCloudy: self = .mostlyCloudy
        case .cloudy: self = .cloudy
        case .foggy: self = .foggy
        case .haze: self = .haze
        case .windy: self = .windy
        case .blustery: self = .blustery
        case .smoky: self = .smoky
        case .dust: self = .dust
        case .snow: self = .snow
        case .hail: self = .hail
        case .sleet: self = .sleet
        case .freezingDrizzle: self = .freezingDrizzle
        case .freezingRain: self = .freezingRain
        case .mixedRainAndHail: self = .mixedRainAndHail
        case .mixedRainAndSnow: self = .mixedRainAndSnow
        case .mixedRainAndSleet: self = .mixedRainAndSleet
        case .mixedSnowAndSleet: self = .mixedSnowAndSleet
        case .drizzle: self = .drizzle
        case .scatteredShowers: self = .scatteredShowers
        case .showers: self = .showers
        case .thunderstorms: self = .thunderstorms
        case .tropicalStorm: self = .tropicalStorm
        case .hurricane: self = .hurricane
        case .tornado: self = .tornado
        case .none: return nil
        @unknown default: return nil
        }
    }
}

/// Reads the weather of workouts already imported (IOS-137).
public struct HealthKitWeatherReader: WorkoutWeatherReading {
    private let healthStore: HKHealthStore

    /// Creates a reader; the caller is responsible for requesting authorization to read workouts.
    public init(healthStore: HKHealthStore) {
        self.healthStore = healthStore
    }

    /// See `WorkoutWeatherReading.weather(ofWorkouts:)`.
    public func weather(ofWorkouts ids: [UUID]) async throws -> [UUID: Weather] {
        let descriptor = HKSampleQueryDescriptor(
            predicates: [.workout(HKQuery.predicateForObjects(with: Set(ids)))],
            sortDescriptors: []
        )
        let workouts = try await descriptor.result(for: healthStore)
        return Dictionary(workouts.map { ($0.uuid, Weather(healthKitMetadata: $0.metadata)) }) { first, _ in first }
    }
}
#endif
