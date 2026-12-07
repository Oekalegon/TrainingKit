import TrainingCore

#if canImport(HealthKit)
import HealthKit

extension RouteCatchUp {
    /// A catch-up pass that reads routes from HealthKit (MAC-108).
    ///
    /// An app with a `TrainingModel` runs passes through `TrainingModel.catchUpRoutes(using:limit:)`
    /// with a ``HealthKitRouteReader`` instead, which queues them with the imports; see
    /// `RouteCatchUp`.
    ///
    /// - Parameters:
    ///   - healthStore: The health store to read from, with read access to
    ///     `HKSeriesType.workoutRoute()` and `HKObjectType.workoutType()` requested together (see
    ///     ``HealthKitAuthorization``).
    ///   - activityStore: Where the imported activities are.
    ///   - routeStore: Where the routes are kept; local-only (see `RouteStore`).
    ///   - batchSize: How many routes are read at once; defaults to `8`.
    public init(healthStore: HKHealthStore, activityStore: any ActivityStore, routeStore: any RouteStore, batchSize: Int = 8) {
        self.init(
            activityStore: activityStore, routeStore: routeStore,
            reader: HealthKitRouteReader(healthStore: healthStore), batchSize: batchSize
        )
    }
}
#endif
