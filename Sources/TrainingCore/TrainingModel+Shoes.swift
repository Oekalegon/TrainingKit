import Foundation

/// The athlete's shoes (IOS-145).
extension TrainingModel {
    /// How long before a pair was added an activity may have started and still get it by default: a run from
    /// earlier in the week that only now comes in.
    private static let defaultShoeReach: TimeInterval = 7 * 86_400

    /// Adds `shoe`, or saves changes to it. Its name, brand, model and version are trimmed, a negative starting distance
    /// reads as none, and a retired pair is no kind's default. A kind it becomes the default for is taken from the pair that had it.
    ///
    /// - Parameter shoe: The pair to save.
    /// - Throws: ``ShoeStoreError/notConfigured`` without a ``ShoeStore``, or whatever the store throws.
    public func save(_ shoe: Shoe) async throws {
        guard let store = stores.shoeStore else { throw ShoeStoreError.notConfigured }
        var shoe = shoe
        shoe.name = shoe.name.trimmingCharacters(in: .whitespacesAndNewlines)
        shoe.brand = shoe.brand.trimmingCharacters(in: .whitespacesAndNewlines)
        shoe.model = shoe.model.trimmingCharacters(in: .whitespacesAndNewlines)
        shoe.version = shoe.version.trimmingCharacters(in: .whitespacesAndNewlines)
        shoe.startingDistanceMeters = max(shoe.startingDistanceMeters, 0)
        if shoe.isRetired { shoe.defaultKinds = [] }
        var changed = [shoe]
        for var other in try await store.shoes() where other.id != shoe.id && !other.defaultKinds.isDisjoint(with: shoe.defaultKinds) {
            other.defaultKinds.subtract(shoe.defaultKinds)
            changed.append(other)
        }
        try await store.upsert(changed)
        try await reloadShoes()
    }

    /// Removes the pair with id `id`: deletes one no activity was done in, and retires one that has been worn, so
    /// that those activities still name it. An id that doesn't exist is a no-op.
    ///
    /// - Parameters:
    ///   - id: The pair to remove.
    ///   - today: The retirement date.
    /// - Returns: What happened to the pair.
    @discardableResult
    public func removeShoe(id: UUID, asOf today: Date = .now) async throws -> ShoeRemoval {
        guard let store = stores.shoeStore else { throw ShoeStoreError.notConfigured }
        var removal = ShoeRemoval.deleted
        if var shoe = try await store.shoes().first(where: { $0.id == id }) {
            let everything = Date.distantPast...Date.distantFuture
            if try await stores.activityStore.activityListItems(in: everything).contains(where: { $0.shoeID == id }) {
                removal = .retired
                shoe.retiredDate = shoe.retiredDate ?? today
                shoe.defaultKinds = []
                try await store.upsert([shoe])
            } else {
                try await store.deleteShoe(id: id)
            }
        }
        try await reloadShoes()
        return removal
    }

    /// The distance in each of ``shoes``, in meters: what it started with plus every activity done in it, over all
    /// dates.
    public func shoeDistances() async throws -> [UUID: Double] {
        var distances = Dictionary(shoes.map { ($0.id, $0.startingDistanceMeters) }, uniquingKeysWith: { first, _ in first })
        let everything = Date.distantPast...Date.distantFuture
        for item in try await stores.activityStore.activityListItems(in: everything) {
            guard let shoeID = item.shoeID, let sum = distances[shoeID] else { continue }
            distances[shoeID] = sum + (item.distanceMeters ?? 0)
        }
        return distances
    }

    /// Puts each new activity in the default pair for its kind. Activities that already have shoes, calendar
    /// placeholders, and ones from well before the pair was added are left alone.
    ///
    /// - Parameter ids: The activities that just came in. Read from the store, so the sport and venue a matched
    ///   plan gave them count.
    func assignDefaultShoes(to ids: [UUID]) async throws {
        guard let store = stores.shoeStore, !ids.isEmpty else { return }
        let shoes = try await store.shoes().filter { !$0.isRetired && !$0.defaultKinds.isEmpty }
        guard !shoes.isEmpty else { return }
        let worn: [Activity] = try await stores.activityStore.activities(ids: ids).values.compactMap { activity in
            guard activity.shoeID == nil, !activity.isCalendarImport,
                  let kind = ShoeKind(sport: activity.sport, venue: activity.venue),
                  let shoe = shoes.first(where: { $0.defaultKinds.contains(kind) }),
                  activity.start >= shoe.addedDate.addingTimeInterval(-Self.defaultShoeReach) else { return nil }
            var activity = activity
            activity.shoeID = shoe.id
            return activity
        }
        if !worn.isEmpty { try await stores.activityStore.upsert(worn) }
    }

    /// Reloads ``shoes`` from the store.
    func reloadShoes() async throws {
        shoes = try await sortedShoes()
    }

    /// The stored pairs by ``Shoe/displayName``; none without a ``ShoeStore``.
    func sortedShoes() async throws -> [Shoe] {
        (try await stores.shoeStore?.shoes() ?? [])
            .sorted { ($0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending) }
    }
}
