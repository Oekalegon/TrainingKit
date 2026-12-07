import Foundation
import Testing
@testable import TrainingCore

@Suite("ActivityRoute")
struct ActivityRouteTests {
    private func point(_ latitude: Double, _ longitude: Double, at seconds: Double, altitude: Double? = 10, accuracy: Double? = 5) -> RoutePoint {
        RoutePoint(
            latitude: latitude, longitude: longitude, altitude: altitude,
            timestamp: Date(timeIntervalSince1970: 1_700_000_000 + seconds), horizontalAccuracy: accuracy
        )
    }

    @Test("points are kept oldest first, and points with the same time keep their order")
    func pointsAreSorted() {
        let a = point(1, 1, at: 20), b = point(2, 2, at: 0), c = point(3, 3, at: 10), d = point(4, 4, at: 10)
        let route = ActivityRoute(activityID: UUID(), points: [a, b, c, d])

        #expect(route.points == [b, c, d, a])
    }

    @Test("a route round-trips through Codable, missing altitude and accuracy included")
    func codableRoundTrip() throws {
        let route = ActivityRoute(activityID: UUID(), points: [
            point(52.1, 5.1, at: 0), point(52.2, 5.2, at: 1, altitude: nil, accuracy: nil),
        ])

        let decoded = try JSONDecoder().decode(ActivityRoute.self, from: JSONEncoder().encode(route))

        #expect(decoded == route)
    }

    @Test("the bounds enclose every point")
    func boundsEncloseEveryPoint() {
        let route = ActivityRoute(activityID: UUID(), points: [
            point(52.0, 5.3, at: 0), point(52.4, 4.9, at: 1), point(51.8, 5.0, at: 2),
        ])

        #expect(route.geographicBounds == GeographicBounds(minLatitude: 51.8, maxLatitude: 52.4, minLongitude: 4.9, maxLongitude: 5.3))
    }

    @Test("one point gives a box of no size")
    func singlePointBounds() {
        let bounds = GeographicBounds(enclosing: [point(-33.9, 18.4, at: 0)])

        #expect(bounds == GeographicBounds(minLatitude: -33.9, maxLatitude: -33.9, minLongitude: 18.4, maxLongitude: 18.4))
    }

    @Test("a route without points has no bounds")
    func emptyRouteHasNoBounds() {
        #expect(ActivityRoute(activityID: UUID(), points: []).geographicBounds == nil)
    }

    @Test("points off the globe or not finite don't stretch the box, and only such points give none")
    func invalidPointsAreSkipped() {
        let invalid = [point(.nan, 5, at: 0), point(91, 5, at: 1), point(52, 181, at: 2), point(52, .infinity, at: 3)]

        #expect(invalid.allSatisfy { !$0.hasValidCoordinate })
        #expect(GeographicBounds(enclosing: invalid) == nil)
        #expect(GeographicBounds(enclosing: invalid + [point(52, 5, at: 4)])
            == GeographicBounds(minLatitude: 52, maxLatitude: 52, minLongitude: 5, maxLongitude: 5))
    }

    @Test("the edges of the globe are valid coordinates")
    func globeEdgesAreValid() {
        #expect(point(90, 180, at: 0).hasValidCoordinate)
        #expect(point(-90, -180, at: 0).hasValidCoordinate)
    }

    @Test("the union of two boxes encloses both")
    func union() {
        let a = GeographicBounds(minLatitude: 50, maxLatitude: 51, minLongitude: 4, maxLongitude: 5)
        let b = GeographicBounds(minLatitude: 50.5, maxLatitude: 52, minLongitude: 3, maxLongitude: 4.5)

        #expect(a.union(b) == GeographicBounds(minLatitude: 50, maxLatitude: 52, minLongitude: 3, maxLongitude: 5))
        #expect(a.union(a) == a)
    }
}
