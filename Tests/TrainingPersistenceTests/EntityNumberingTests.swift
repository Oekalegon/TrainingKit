import Foundation
import SQLite3
import SwiftData
import Testing
@testable import TrainingPersistence
import TrainingCore

/// Core Data numbers a store's entities alphabetically (`Z_PRIMARYKEY.Z_ENT`), and a renumbered entity
/// breaks the upgrade of a synced store whose CloudKit mirror metadata carries the old numbers (the
/// MAC-108 fix). So a model added later must sort after every model already shipped. See
/// ``TrainingPersistenceContainer/modelTypes``.
@Suite("Entity numbering (MAC-108 fix)", .serialized)
struct EntityNumberingTests {
    /// Every model name that has shipped to athletes' devices, or ships with the change at hand. Never
    /// remove or rename one; add a new model's name once it ships.
    private static let shippedModelNames = [
        "ActivityJoinRecord",
        "ActivityRecord",
        "AthletePreferencesRecord",
        "AthleteProfileRecord",
        "DeletedActivitySourceRecord",
        "FitnessMetricsCacheStateRecord",
        "FitnessMetricsRecord",
        "GoalRecord",
        "PlannedActivityRecord",
        "RaceRecord",
        "StructuredWorkoutRecord",
        "TrainingCycleRecord",
        "TrainingPlanRecord",
        "WorkoutTemplateRecord",
        // MAC-108 fix: listed now, so nothing added later can sort between them and the models before.
        "WorkoutTrackRecord",
        "WorkoutTracklessRecord",
        // IOS-121
        "WorkoutWarningDismissalRecord",
        // IOS-145
        "WorkoutWearRecord",
        // IOS-156
        "ZCourseRecord",
        "ZTemplateCourseRecord",
    ]

    /// The models on athletes' devices before MAC-108. A fixed list: derived from the current models it
    /// would take in every model added later.
    private static let preRouteModelNames = Set(shippedModelNames.prefix(14))

    /// The current model types that were on athletes' devices before MAC-108, synced and local.
    private static var preRouteTypes: (synced: [any PersistentModel.Type], local: [any PersistentModel.Type]) {
        (
            TrainingPersistenceContainer.syncedModelTypes.filter { preRouteModelNames.contains(name($0)) },
            TrainingPersistenceContainer.localModelTypes.filter { preRouteModelNames.contains(name($0)) }
        )
    }

    /// The names the route models had in the first MAC-108 build, which the Mac's store was written with.
    private static let firstRouteNames = [name(ActivityRouteRecord.self), name(RoutelessActivityRecord.self)]
    private static let routeNames = [name(WorkoutTrackRecord.self), name(WorkoutTracklessRecord.self)]

    private static func name(_ type: any PersistentModel.Type) -> String { String(describing: type) }

    /// Whether `name` sorts after `other` both by character code and ignoring case, so the rule holds
    /// whichever comparison Core Data uses.
    private static func sorts(_ name: String, after other: String) -> Bool {
        name > other && name.lowercased() > other.lowercased()
    }

    @Test("every shipped model is still in the container, under the same name")
    func shippedModelsKept() {
        let current = Set(TrainingPersistenceContainer.modelTypes.map(Self.name))
        for shipped in Self.shippedModelNames {
            #expect(current.contains(shipped), "\(shipped) was removed or renamed: existing stores would be renumbered")
        }
    }

    @Test("a model added after the shipped ones sorts after all of them")
    func newModelsSortLast() throws {
        let lastByCode = try #require(Self.shippedModelNames.max())
        let lastIgnoringCase = try #require(Self.shippedModelNames.max { $0.lowercased() < $1.lowercased() })
        let added = TrainingPersistenceContainer.modelTypes.map(Self.name).filter { !Self.shippedModelNames.contains($0) }
        for name in added {
            #expect(
                name > lastByCode && name.lowercased() > lastIgnoringCase.lowercased(),
                "\(name) sorts among the shipped models: it would renumber existing entities"
            )
        }
    }

    @Test("the route models sort after every model that shipped before them")
    func routeModelsSortLast() {
        for route in Self.routeNames {
            for earlier in Self.preRouteModelNames {
                #expect(Self.sorts(route, after: earlier), "\(route) sorts before \(earlier)")
            }
        }
    }

    // MARK: On disk

    private func temporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appending(path: "EntityNumberingTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    /// `Z_PRIMARYKEY`'s entity numbers by entity name, read straight from the SQLite file: only the
    /// entities named in `names`, not the ones Core Data adds for itself (numbered from 16000).
    private func entityNumbers(in url: URL, among names: Set<String>) throws -> [String: Int] {
        var database: OpaquePointer?
        guard sqlite3_open_v2(url.path, &database, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            sqlite3_close(database)
            throw StoreFileError.cannotOpen(url.lastPathComponent)
        }
        defer { sqlite3_close(database) }
        // Core Data may still be finishing with the file (a checkpoint) when the container is gone.
        sqlite3_busy_timeout(database, 5000)
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, "SELECT Z_NAME, Z_ENT FROM Z_PRIMARYKEY", -1, &statement, nil) == SQLITE_OK else {
            throw StoreFileError.cannotRead(url.lastPathComponent, String(cString: sqlite3_errmsg(database)))
        }
        defer { sqlite3_finalize(statement) }
        var numbers: [String: Int] = [:]
        while sqlite3_step(statement) == SQLITE_ROW {
            guard let text = sqlite3_column_text(statement, 0) else { continue }
            let name = String(cString: text)
            guard names.contains(name) else { continue }
            numbers[name] = Int(sqlite3_column_int64(statement, 1))
        }
        return numbers
    }

    private enum StoreFileError: Error {
        case cannotOpen(String)
        case cannotRead(String, String)
    }

    private static let day = Date(timeIntervalSince1970: 1_700_000_000)

    /// Writes the two split stores in `directory` with the given local models (the synced ones are
    /// those before MAC-108), a plan and an activity in them, plus whatever `insert` adds, and marks
    /// the split migration done, as it is on the devices.
    private func writeSplitStores(
        in directory: URL, localTypes: [any PersistentModel.Type], plan: PlannedActivity, activity: Activity,
        insert: (ModelContext) throws -> Void = { _ in }
    ) throws {
        let syncedTypes = Self.preRouteTypes.synced
        let container = try TestContainers.modelContainer(
            for: Schema(syncedTypes + localTypes),
            configurations: [
                ModelConfiguration(
                    "default", schema: Schema(syncedTypes), url: LegacyStoreMigration.syncedStoreURL(in: directory),
                    cloudKitDatabase: .none
                ),
                ModelConfiguration(
                    "Local", schema: Schema(localTypes), url: LegacyStoreMigration.localStoreURL(in: directory),
                    cloudKitDatabase: .none
                ),
            ]
        )
        let context = ModelContext(container)
        context.insert(try PlannedActivityRecord(plan: plan))
        context.insert(try ActivityRecord(activity: activity))
        try insert(context)
        try context.save()
        try "done".write(to: directory.appending(path: "split-migration-state"), atomically: true, encoding: .utf8)
    }

    private func storeURLs(in directory: URL) -> [URL] {
        [LegacyStoreMigration.syncedStoreURL(in: directory), LegacyStoreMigration.localStoreURL(in: directory)]
    }

    @Test("opening a store written before the route models keeps every existing entity's number")
    func upgradeKeepsEntityNumbers() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let plan = PlannedActivity(workoutID: UUID(), date: Self.day)
        let activity = Activity(source: .healthKit(UUID()), sport: .running, start: Self.day, duration: 1800)
        try writeSplitStores(in: directory, localTypes: Self.preRouteTypes.local, plan: plan, activity: activity)
        let currentNames = Set(TrainingPersistenceContainer.modelTypes.map(Self.name))
        let before = try storeURLs(in: directory).map { try entityNumbers(in: $0, among: currentNames) }
        // Every store file has a table for every model.
        for numbers in before {
            #expect(Set(numbers.keys) == Self.preRouteModelNames)
        }

        let container = try TestContainers.make(cloudKitDatabase: .none, storeDirectory: directory)
        let store = SwiftDataStore(modelContainer: container)
        #expect(try await store.plan(id: plan.id) == plan)
        #expect(try await store.activity(id: activity.id) == activity)

        for (url, numbersBefore) in zip(storeURLs(in: directory), before) {
            let after = try entityNumbers(in: url, among: currentNames)
            for (name, number) in numbersBefore {
                #expect(after[name] == number, "\(name) in \(url.lastPathComponent) went from \(number) to \(after[name].map(String.init) ?? "nothing")")
            }
            let highestBefore = numbersBefore.values.max() ?? 0
            for name in Self.routeNames {
                let number = try #require(after[name], "\(name) has no entity in \(url.lastPathComponent)")
                #expect(number > highestBefore)
            }
        }
    }

    @Test("a store written with the first route names (the Mac's) opens, and its entities get the numbers they had before MAC-108")
    func upgradeFromFirstRouteNames() async throws {
        let plan = PlannedActivity(workoutID: UUID(), date: Self.day)
        let activity = Activity(source: .healthKit(UUID()), sport: .running, start: Self.day, duration: 1800)

        // The numbers a store from before MAC-108 has, to compare with.
        let reference = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: reference) }
        try writeSplitStores(in: reference, localTypes: Self.preRouteTypes.local, plan: plan, activity: activity)
        let expected = try storeURLs(in: reference).map { try entityNumbers(in: $0, among: Self.preRouteModelNames) }

        // The Mac's stores: written by the first MAC-108 build, with a route and a mark in them.
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try writeSplitStores(
            in: directory, localTypes: Self.preRouteTypes.local + [ActivityRouteRecord.self, RoutelessActivityRecord.self],
            plan: plan, activity: activity
        ) { context in
            context.insert(ActivityRouteRecord(activityID: activity.id, pointCount: 1, payload: Data([1, 2, 3])))
            context.insert(RoutelessActivityRecord(activityID: UUID(), checkedAt: Self.day))
        }
        let allNames = Self.preRouteModelNames.union(Self.firstRouteNames)
        let firstBuild = try storeURLs(in: directory).map { try entityNumbers(in: $0, among: allNames) }
        // The first names did renumber: that build's stores differ from the reference.
        #expect(firstBuild.map { $0.filter { Self.preRouteModelNames.contains($0.key) } } != expected)

        let container = try TestContainers.make(cloudKitDatabase: .none, storeDirectory: directory)
        let store = SwiftDataStore(modelContainer: container)
        #expect(try await store.plan(id: plan.id) == plan)
        #expect(try await store.activity(id: activity.id) == activity)
        // The old route tables are gone with their rows; the iPhone sends the routes again.
        #expect(try await store.activityIDsWithRoute().isEmpty)
        #expect(try await store.activityIDsCheckedWithoutRoute().isEmpty)

        let currentNames = Set(TrainingPersistenceContainer.modelTypes.map(Self.name))
        for (url, numbers) in zip(storeURLs(in: directory), expected) {
            let after = try entityNumbers(in: url, among: currentNames.union(Self.firstRouteNames))
            for (name, number) in numbers {
                #expect(after[name] == number, "\(name) in \(url.lastPathComponent) is \(after[name].map(String.init) ?? "missing"), not \(number)")
            }
            for name in Self.firstRouteNames {
                #expect(after[name] == nil, "\(name) is still an entity in \(url.lastPathComponent)")
            }
        }
    }
}
