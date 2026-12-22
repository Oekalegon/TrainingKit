import Foundation
import TrainingCore
import TrainingTools
import TrainingToolsMCP

// A demonstration server over a small in-memory store, so Claude Desktop or Claude Code can try the tools before the Mac app hosts
// the real one (KIT-14). The data is made up: eight weeks of running with a long run on Sundays.

let store = InMemoryStore()
let athlete = AthleteProfile(
    name: "Demo Athlete", sex: .male, paceModel: PaceModel(thresholdPaceSecondsPerKilometer: 270),
    timeZone: TimeZone(identifier: "Europe/Amsterdam")!,
    heartRateZoneHistory: [
        HeartRateZoneSettings(
            effectiveDate: .distantPast, restingHeartRateBPM: 52, maxHeartRateBPM: 188, lactateThresholdHeartRateBPM: nil,
            zoneMethod: .karvonen)
    ])
try await store.save(athlete)

var calendar = Calendar(identifier: .gregorian)
calendar.timeZone = athlete.timeZone
let today = calendar.startOfDay(for: Date())
var activities: [Activity] = []
for back in 1...56 {
    guard let day = calendar.date(byAdding: .day, value: -back, to: today) else { continue }
    let weekday = calendar.component(.weekday, from: day)  // 1 = Sunday
    guard [1, 3, 5, 7].contains(weekday) else { continue }
    let long = weekday == 1
    let minutes = long ? 90.0 : 45.0
    let speed = long ? 3.1 : 3.4
    var activity = Activity(
        source: .manual, sport: .running, start: day.addingTimeInterval(8 * 3_600), duration: minutes * 60,
        distanceMeters: speed * minutes * 60)
    activity.title = long ? "Long run" : "Easy run"
    activity.speed = stride(from: 0.0, through: minutes * 60, by: 10).map {
        SpeedSample(time: activity.start.addingTimeInterval($0), metersPerSecond: speed)
    }
    activity.heartRate = stride(from: 0.0, through: minutes * 60, by: 10).map {
        HeartRateSample(time: activity.start.addingTimeInterval($0), bpm: long ? 148 : 138)
    }
    activities.append(activity)
}
try await store.upsert(activities)

let stores = StoreSet(
    activityStore: store, planStore: store, workoutStore: store, cycleStore: store, raceStore: store, athleteStore: store)
let sandbox = try await PlanSandbox(snapshotOf: stores)
let server = MCPServer(
    registry: .trainingReadTools(),
    info: .init(
        name: "training-demo", version: "0.1.0",
        instructions: "Demonstration data, not a real athlete. Use the tools for every figure; do not calculate load or fitness yourself."),
    context: { ToolContext(stores: stores, sandbox: sandbox, today: Date(), athlete: athlete) })
FileHandle.standardError.write(Data("training-mcp-demo: ready, \(activities.count) demo activities\n".utf8))
await StdioTransport.run(server)
