#if canImport(HealthKit)
import CoreLocation
import Foundation
import HealthKit
import Testing
@testable import TrainingHealthKit
import TrainingCore

@Suite("HealthKit routes")
struct HealthKitRouteTests {
    private let time = Date(timeIntervalSince1970: 1_700_000_000)

    @Test("a route location maps to a point, altitude and accuracy included")
    func mapsLocation() throws {
        let location = CLLocation(
            coordinate: CLLocationCoordinate2D(latitude: 52.09, longitude: 5.12), altitude: 4,
            horizontalAccuracy: 3, verticalAccuracy: 2, timestamp: time
        )

        let point = try #require(RoutePoint(healthKitLocation: location))

        #expect(point == RoutePoint(latitude: 52.09, longitude: 5.12, altitude: 4, timestamp: time, horizontalAccuracy: 3))
    }

    @Test("a location with an invalid altitude keeps its position without the altitude")
    func invalidAltitude() throws {
        let location = CLLocation(
            coordinate: CLLocationCoordinate2D(latitude: 52, longitude: 5), altitude: 0,
            horizontalAccuracy: 3, verticalAccuracy: -1, timestamp: time
        )

        #expect(try #require(RoutePoint(healthKitLocation: location)).altitude == nil)
    }

    @Test("a location with an invalid position is dropped")
    func invalidPosition() {
        let location = CLLocation(
            coordinate: CLLocationCoordinate2D(latitude: 52, longitude: 5), altitude: 0,
            horizontalAccuracy: -1, verticalAccuracy: 1, timestamp: time
        )

        #expect(RoutePoint(healthKitLocation: location) == nil)
    }

    @Test("the authorization set includes workout routes")
    func readTypesIncludeRoutes() {
        #expect(HealthKitAuthorization.readTypes.contains(HKSeriesType.workoutRoute()))
    }

    @Test("route access is always checked together with workouts, both of which are requested (MAC-108)")
    func accessCheckIncludesWorkouts() {
        #expect(HealthKitRouteReader.accessCheckTypes.contains(HKObjectType.workoutType()))
        #expect(HealthKitRouteReader.accessCheckTypes.contains(HKSeriesType.workoutRoute()))
        #expect(HealthKitRouteReader.accessCheckTypes.isSubset(of: HealthKitAuthorization.readTypes))
    }

    @Test("the reader serves HealthKit activities only")
    func readerServesHealthKitOnly() {
        let reader = HealthKitRouteReader(healthStore: HKHealthStore())

        #expect(reader.canReadRoute(for: .healthKit(UUID())))
        #expect(!reader.canReadRoute(for: .manual))
        #expect(!reader.canReadRoute(for: .fitFile(URL(fileURLWithPath: "/tmp/run.fit"))))
    }

    @Test("a workout's missing route counts as settled from exactly an hour after it ended")
    func settlingBoundary() {
        let end = time
        let hour = HealthKitRouteReader.routeSettlingInterval

        #expect(hour == 3600)
        #expect(!HealthKitRouteReader.isSettled(workoutEnd: end, asOf: end))
        #expect(!HealthKitRouteReader.isSettled(workoutEnd: end, asOf: end.addingTimeInterval(hour - 1)))
        #expect(HealthKitRouteReader.isSettled(workoutEnd: end, asOf: end.addingTimeInterval(hour)))
        #expect(HealthKitRouteReader.isSettled(workoutEnd: end, asOf: end.addingTimeInterval(86_400)))
    }

    @Test("an imported route is stored under the activity's id and gives the bounds")
    func importStoresRoute() async throws {
        let store = InMemoryStore()
        let activity = Activity(source: .healthKit(UUID()), sport: .running, start: time, duration: 600)
        let points = [
            RoutePoint(latitude: 52, longitude: 5, altitude: nil, timestamp: time),
            RoutePoint(latitude: 52.1, longitude: 5.2, altitude: nil, timestamp: time.addingTimeInterval(1)),
        ]

        let bounds = try await HealthKitActivityImporter.storeRoute(points, of: activity, in: store)

        #expect(bounds == GeographicBounds(minLatitude: 52, maxLatitude: 52.1, minLongitude: 5, maxLongitude: 5.2))
        #expect(try await store.route(activityID: activity.id)?.points == points)
    }

    @Test("a workout without a route stores nothing, and keeps the bounds of a route stored earlier")
    func importWithoutRoute() async throws {
        let store = InMemoryStore()
        let activity = Activity(source: .healthKit(UUID()), sport: .running, start: time, duration: 600)
        let other = Activity(source: .healthKit(UUID()), sport: .running, start: time, duration: 600)
        let earlier = ActivityRoute(activityID: activity.id, points: [RoutePoint(latitude: 1, longitude: 2, altitude: nil, timestamp: time)])
        try await store.saveRoute(earlier)

        #expect(try await HealthKitActivityImporter.storeRoute(nil, of: activity, in: store) == earlier.geographicBounds)
        #expect(try await HealthKitActivityImporter.storeRoute(nil, of: other, in: store) == nil)
        #expect(try await store.route(activityID: activity.id) == earlier)
        #expect(try await store.activityIDsWithRoute() == [activity.id])
        #expect(try await store.activityIDsCheckedWithoutRoute().isEmpty)
    }
}
#endif
