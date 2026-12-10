/// What the sky was doing during an activity; the cases follow HealthKit's `HKWeatherCondition`.
public enum WeatherCondition: String, Sendable, Codable, Hashable, CaseIterable {
    case clear, fair, partlyCloudy, mostlyCloudy, cloudy
    case foggy, haze, windy, blustery, smoky, dust
    case snow, hail, sleet, freezingDrizzle, freezingRain
    case mixedRainAndHail, mixedRainAndSnow, mixedRainAndSleet, mixedSnowAndSleet
    case drizzle, scatteredShowers, showers, thunderstorms
    case tropicalStorm, hurricane, tornado
}
