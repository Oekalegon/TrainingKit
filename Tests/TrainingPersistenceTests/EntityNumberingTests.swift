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
    /// Every model name that has shipped to athletes' devices. Never remove or rename one; once a new
    /// model has shipped, add its name here.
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
        // MAC-108.
        "WorkoutTrackRecord",
        "WorkoutTracklessRecord",
    ]

    /// The models of the stores on athletes' devices before MAC-108: the current ones without the route
    /// records.
    private static let preRouteTypes: (synced: [any PersistentModel.Type], local: [any PersistentModel.Type]) = (
        TrainingPersistenceContainer.syncedModelTypes,
        TrainingPersistenceContainer.localModelTypes.filter { $0 != WorkoutTrackRecord.self && $0 != WorkoutTracklessRecord.self }
    )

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
        let last = try #require(Self.shippedModelNames.max { $0.lowercased() < $1.lowercased() })
        let lastByCode = try #require(Self.shippedModelNames.max())
        let added = TrainingPersistenceContainer.modelTypes.map(Self.name).filter { !Self.shippedModelNames.contains($0) }
        for name in added {
            #expect(
                Self.sorts(name, after: last) && Self.sorts(name, after: lastByCode),
                "\(name) sorts among the shipped models: it would renumber existing entities"
            )
        }
    }

    @Test("the route models sort after every model that shipped before them")
    func routeModelsSortLast() {
        let before = Self.preRouteTypes.synced.map(Self.name) + Self.preRouteTypes.local.map(Self.name)
        for route in [Self.name(WorkoutTrackRecord.self), Self.name(WorkoutTracklessRecord.self)] {
            for earlier in before {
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

    /// `Z_PRIMARYKEY`'s entity numbers by entity name, read straight from the SQLite file: this
    /// package's models only, not the entities Core Data adds for itself (numbered from 16000).
    private func entityNumbers(in url: URL) throws -> [String: Int] {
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
            guard TrainingPersistenceContainer.modelTypes.contains(where: { Self.name($0) == name }) else { continue }
            numbers[name] = Int(sqlite3_column_int64(statement, 1))
        }
        return numbers
    }

    private enum StoreFileError: Error {
        case cannotOpen(String)
        case cannotRead(String, String)
    }

    @Test("opening a store written before the route models keeps every existing entity's number")
    func upgradeKeepsEntityNumbers() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let syncedURL = LegacyStoreMigration.syncedStoreURL(in: directory)
        let localURL = LegacyStoreMigration.localStoreURL(in: directory)
        let plan = PlannedActivity(workoutID: UUID(), date: Date(timeIntervalSince1970: 1_700_000_000))
        let activity = Activity(
            source: .healthKit(UUID()), sport: .running, start: Date(timeIntervalSince1970: 1_700_000_000), duration: 1800
        )

        // The split stores as they were before MAC-108, with a row on each side. A state file says the
        // split migration has run, as it has on the devices.
        do {
            let (syncedTypes, localTypes) = Self.preRouteTypes
            let container = try TestContainers.modelContainer(
                for: Schema(syncedTypes + localTypes),
                configurations: [
                    ModelConfiguration("default", schema: Schema(syncedTypes), url: syncedURL, cloudKitDatabase: .none),
                    ModelConfiguration("Local", schema: Schema(localTypes), url: localURL, cloudKitDatabase: .none),
                ]
            )
            let context = ModelContext(container)
            context.insert(try PlannedActivityRecord(plan: plan))
            context.insert(try ActivityRecord(activity: activity))
            try context.save()
        }
        try "done".write(to: directory.appending(path: "split-migration-state"), atomically: true, encoding: .utf8)
        let syncedBefore = try entityNumbers(in: syncedURL)
        let localBefore = try entityNumbers(in: localURL)
        #expect(syncedBefore.count == Self.shippedModelNames.count - 2)

        let container = try TestContainers.make(cloudKitDatabase: .none, storeDirectory: directory)
        let store = SwiftDataStore(modelContainer: container)
        #expect(try await store.plan(id: plan.id) == plan)
        #expect(try await store.activity(id: activity.id) == activity)

        for (url, before) in [(syncedURL, syncedBefore), (localURL, localBefore)] {
            let after = try entityNumbers(in: url)
            for (name, number) in before {
                #expect(after[name] == number, "\(name) in \(url.lastPathComponent) went from \(number) to \(after[name].map(String.init) ?? "nothing")")
            }
            let highestBefore = before.values.max() ?? 0
            for name in [Self.name(WorkoutTrackRecord.self), Self.name(WorkoutTracklessRecord.self)] {
                let number = try #require(after[name], "\(name) has no entity in \(url.lastPathComponent)")
                #expect(number > highestBefore)
            }
        }
    }
}
