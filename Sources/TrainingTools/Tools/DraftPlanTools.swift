import Foundation
import TrainingCore

/// `start_draft_plan`: starts the draft over as a new training plan.
public struct StartDraftPlanTool: TrainingTool {
    /// The new plan.
    public struct Input: ToolInput {
        /// The plan's name.
        public var name: String
        /// Whether it starts with the current plan's upcoming workouts and its cycles (the default), or empty.
        public var copyCurrent: Bool?
        /// The race it builds towards, an id from `list_races`.
        public var targetRaceID: UUID?

        public init(name: String, copyCurrent: Bool? = nil, targetRaceID: UUID? = nil) {
            self.name = name
            self.copyCurrent = copyCurrent
            self.targetRaceID = targetRaceID
        }

        public static let example = Input(
            name: "Spring block", copyCurrent: true, targetRaceID: UUID(uuidString: "00000000-0000-0000-0000-000000000001"))
    }

    /// What the tool returns.
    public struct Output: Codable, Sendable, Equatable {
        public var name: String
        /// How many planned workouts the draft starts with.
        public var plannedWorkouts: Int
        public var assessment: DraftSupport.Assessment
    }

    public static let name = "start_draft_plan"
    public static let description = """
        Starts a draft of a new training plan, dropping any changes drafted before. Without this, the draft edits the current \
        plan. copyCurrent (true by default) starts it with the current plan's upcoming workouts, cycles and target race. The athlete sees the draft in the Mac app and approves or discards it; only approval changes anything, and it \
        makes the new plan the current one from today, keeping the old one as history.
        """
    public static let isMutating = true

    public init() {}

    public func run(_ input: Input, context: ToolContext) async throws -> Output {
        let name = try DraftSupport.checkName(input.name)
        if let id = input.targetRaceID {
            let today = DraftSupport.start(of: context.today, context)
            let horizon = today.addingTimeInterval(3 * 365 * 86_400)
            guard try await context.stores.raceStore.races(in: today...horizon).contains(where: { $0.id == id }) else {
                throw DraftRefused("There is no upcoming race \(id.uuidString). Use list_races.")
            }
        }
        try await context.sandbox.startNewPlan(
            named: name, copyingCurrent: input.copyCurrent ?? true, targetRaceID: input.targetRaceID, today: context.today)
        return Output(
            name: name, plannedWorkouts: await context.sandbox.plans.count,
            assessment: await DraftSupport.assessment(context))
    }
}

/// `reset_draft`: drops everything drafted.
public struct ResetDraftTool: TrainingTool {
    /// What the tool returns.
    public struct Output: Codable, Sendable, Equatable {
        public var reset: Bool
    }

    public static let name = "reset_draft"
    public static let description = """
        Drops everything drafted and returns the draft to the current plan with no changes. Nothing the athlete has is affected.
        """
    public static let isMutating = true

    public init() {}

    public func run(_ input: NoToolInput, context: ToolContext) async throws -> Output {
        guard await context.sandbox.reset() else { throw PlanSandboxError.closed }
        return Output(reset: true)
    }
}

/// `add_planned_activity`: plans library or newly made workouts in the draft.
public struct AddPlannedActivityTool: TrainingTool {
    /// The workouts to plan.
    public struct Input: ToolInput {
        /// One workout on one day.
        public struct Entry: Codable, Sendable {
            /// The day, `yyyy-MM-dd`, today or later.
            public var date: String
            /// An id from `list_workouts` or `create_workout`, or a test's `templateID` from `list_workouts`.
            public var workoutID: UUID
            /// For a drift run planned by its `templateID`: the minutes of its steady part.
            public var steadyMinutes: Double?
            /// A load in TRIMP units to use in place of the estimate.
            public var expectedLoad: Double?
            /// Why this workout is on this day, or what to watch for.
            public var notes: String?
            /// A course id from `list_courses`, `none`, or `template` (the default) to follow the test's default.
            public var courseID: String?
            /// A course id to use as the test segment, `none`, or `template` (the default).
            public var testSegmentID: String?

            public init(
                date: String, workoutID: UUID, expectedLoad: Double? = nil, notes: String? = nil, steadyMinutes: Double? = nil,
                courseID: String? = nil, testSegmentID: String? = nil
            ) {
                self.courseID = courseID
                self.testSegmentID = testSegmentID
                self.date = date
                self.workoutID = workoutID
                self.steadyMinutes = steadyMinutes
                self.expectedLoad = expectedLoad
                self.notes = notes
            }
        }

        /// At most 100 at a time.
        public var planned: [Entry]

        public init(planned: [Entry]) {
            self.planned = planned
        }

        public static let example = Input(planned: [
            Entry(
                date: "2027-01-04", workoutID: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!, expectedLoad: 60,
                notes: "Keep it easy: tomorrow is the long run.", courseID: "template", testSegmentID: "template")
        ])
    }

    /// What the tool returns.
    public struct Output: Codable, Sendable, Equatable {
        /// The new planned workouts' ids, in the order of the input.
        public var ids: [UUID]
        public var assessment: DraftSupport.Assessment
    }

    public static let name = "add_planned_activity"
    public static let description = """
        Plans workouts in the draft, up to 100 in one call, from today to two years ahead. expectedLoad is a TRIMP load that \
        replaces the estimate; leave it out unless the athlete gives one. In notes, say briefly why the workout is there or what \
        to watch for, not the steps again. \(ToolCourses.plannedGuidance) Nothing changes for the athlete until they approve the draft in the \
        Mac app. Returns the new ids and what the guardrails find in the draft. \
        \(TestWorkouts.guidance)
        """
    public static let isMutating = true

    public init() {}

    public func run(_ input: Input, context: ToolContext) async throws -> Output {
        guard !input.planned.isEmpty, input.planned.count <= DraftSupport.maximumItems else {
            throw DraftRefused("Give 1 to \(DraftSupport.maximumItems) planned workouts.")
        }
        let added = try input.planned.map { entry -> PlannedActivity in
            try DraftSupport.checkLoad(entry.expectedLoad)
            return PlannedActivity(
                workoutID: entry.workoutID, date: try DraftSupport.upcomingDay(entry.date, context),
                expectedLoadOverride: entry.expectedLoad,
                notes: try entry.notes.map { try DraftSupport.checkNotes($0) } ?? nil)
        }
        var coursed = added
        for (index, entry) in input.planned.enumerated() {
            try await ToolCourses.apply(
                course: entry.courseID, segment: entry.testSegmentID, to: &coursed[index], context)
        }
        let templates = try await TestWorkouts.templates(context)
        let tests = try input.planned.map {
            try TestWorkouts.workout(for: $0.workoutID, steadyMinutes: $0.steadyMinutes, in: templates)
        }
        let prepared = coursed
        try await context.sandbox.edit(asOf: context.today) { draft in
            var planned = prepared
            for index in planned.indices {
                if let test = tests[index] { planned[index].workoutID = TestWorkouts.add(test, to: &draft.workouts) }
            }
            let known = Set(draft.workouts.map(\.id))
            if let unknown = planned.first(where: { !known.contains($0.workoutID) }) {
                throw DraftRefused("There is no workout \(unknown.workoutID.uuidString). Use list_workouts or create_workout.")
            }
            for plan in planned {
                try ToolCourses.checkTakesSegment(plan, draft.workouts.first { $0.id == plan.workoutID })
            }
            draft.plans += planned
        }
        return Output(ids: added.map(\.id), assessment: await DraftSupport.assessment(context))
    }
}

/// `move_planned_activity`: changes the day, the workout or the load of a planned workout in the draft.
public struct MovePlannedActivityTool: TrainingTool {
    /// The change; what is left out stays.
    public struct Input: ToolInput {
        public var id: UUID
        /// The new day, `yyyy-MM-dd`, today or later.
        public var date: String?
        /// Another workout in place of the one planned: a workout's id, or a test's `templateID`.
        public var workoutID: UUID?
        /// For a drift run given by its `templateID`: the minutes of its steady part.
        public var steadyMinutes: Double?
        /// A load in TRIMP units to use in place of the estimate.
        public var expectedLoad: Double?
        /// New notes for the day; an empty string removes them.
        public var notes: String?
        /// A course id from `list_courses`, `none`, or `template` to follow the test's default again.
        public var courseID: String?
        /// A course id to use as the test segment, `none`, or `template`.
        public var testSegmentID: String?

        public init(
            id: UUID, date: String? = nil, workoutID: UUID? = nil, expectedLoad: Double? = nil, notes: String? = nil,
            steadyMinutes: Double? = nil, courseID: String? = nil, testSegmentID: String? = nil
        ) {
            self.courseID = courseID
            self.testSegmentID = testSegmentID
            self.id = id
            self.date = date
            self.workoutID = workoutID
            self.steadyMinutes = steadyMinutes
            self.expectedLoad = expectedLoad
            self.notes = notes
        }

        public static let example = Input(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!, date: "2027-01-05",
            workoutID: UUID(uuidString: "00000000-0000-0000-0000-000000000002"), expectedLoad: 60,
            notes: "Moved after the recovery day.", courseID: "template", testSegmentID: "template")
    }

    /// What the tool returns.
    public struct Output: Codable, Sendable, Equatable {
        public var id: UUID
        public var assessment: DraftSupport.Assessment
    }

    public static let name = "move_planned_activity"
    public static let description = """
        Changes a planned workout in the draft: its day, which workout it is (a test's templateID from list_workouts works too), \
        or its expected load (TRIMP), its course and test segment. \(ToolCourses.plannedGuidance) Another workout \
        drops the old hand-set load unless you give expectedLoad. Notes stay unless you give new ones, so \
        replace them when they no longer fit. Completed and past workouts can't be changed. Nothing changes for the athlete until they approve the draft.
        """
    public static let isMutating = true

    public init() {}

    public func run(_ input: Input, context: ToolContext) async throws -> Output {
        let day = try input.date.map { try DraftSupport.upcomingDay($0, context) }
        try DraftSupport.checkLoad(input.expectedLoad)
        let notes = try input.notes.map { try DraftSupport.checkNotes($0) }
        let today = DraftSupport.start(of: context.today, context)
        guard input.steadyMinutes == nil || input.workoutID != nil else {
            throw DraftRefused("steadyMinutes goes with a drift run's templateID as workoutID.")
        }
        let templates = try await TestWorkouts.templates(context)
        let test = try input.workoutID.flatMap {
            try TestWorkouts.workout(for: $0, steadyMinutes: input.steadyMinutes, in: templates)
        }
        // Worked out against the draft's plan before the edit, which can't read the course store.
        var coursed: PlannedActivity?
        if input.courseID != nil || input.testSegmentID != nil {
            var plan = try await ToolCourses.draftPlan(input.id, context)
            // Another sport drops the old segment, so it mustn't stand in the new course's way.
            let library = await context.sandbox.workouts
            if let workoutID = test?.id ?? input.workoutID,
               library.first(where: { $0.id == plan.workoutID })?.sport != (test?.sport ?? library.first { $0.id == workoutID }?.sport) {
                plan.testSegmentID = nil
            }
            try await ToolCourses.apply(course: input.courseID, segment: input.testSegmentID, to: &plan, context)
            coursed = plan
        }
        let courses = coursed
        try await context.sandbox.edit(asOf: context.today) { draft in
            let index = try DraftSupport.editableIndex(of: input.id, in: draft.plans, today: today)
            let asked = test.map { TestWorkouts.add($0, to: &draft.workouts) } ?? input.workoutID
            if let workoutID = asked, workoutID != draft.plans[index].workoutID {
                guard let workout = draft.workouts.first(where: { $0.id == workoutID }) else {
                    throw DraftRefused("There is no workout \(workoutID.uuidString). Use list_workouts or create_workout.")
                }
                // The load was set by hand for the old workout, and its course fits its sport only.
                draft.plans[index].expectedLoadOverride = nil
                if draft.workouts.first(where: { $0.id == draft.plans[index].workoutID })?.sport != workout.sport {
                    draft.plans[index].courseID = nil
                    draft.plans[index].testSegmentID = nil
                }
                draft.plans[index].workoutID = workoutID
            }
            if let day, day != draft.plans[index].date {
                draft.plans[index].date = day
                // Its cycle follows from the new date.
                draft.plans[index].cycleID = nil
            }
            if let load = input.expectedLoad { draft.plans[index].expectedLoadOverride = load }
            if let notes { draft.plans[index].notes = notes }
            if let courses {
                // After a change of sport, which drops the old ones.
                if input.courseID != nil { draft.plans[index].courseID = courses.courseID }
                if input.testSegmentID != nil {
                    draft.plans[index].testSegmentID = courses.testSegmentID
                    try ToolCourses.checkTakesSegment(
                        draft.plans[index], draft.workouts.first { $0.id == draft.plans[index].workoutID })
                }
            }
        }
        return Output(id: input.id, assessment: await DraftSupport.assessment(context))
    }
}

/// `remove_planned_activity`: takes planned workouts out of the draft.
public struct RemovePlannedActivityTool: TrainingTool {
    /// What to remove.
    public struct Input: ToolInput {
        /// Planned workout ids from `list_planned_activities` or `diff_sandbox`, at most 100.
        public var ids: [UUID]

        public init(ids: [UUID]) {
            self.ids = ids
        }

        public static let example = Input(ids: [UUID(uuidString: "00000000-0000-0000-0000-000000000001")!])
    }

    /// What the tool returns.
    public struct Output: Codable, Sendable, Equatable {
        public var removed: Int
        public var assessment: DraftSupport.Assessment
    }

    public static let name = "remove_planned_activity"
    public static let description = """
        Takes planned workouts out of the draft. Completed and past workouts can't be removed. Nothing changes for the athlete \
        until they approve the draft.
        """
    public static let isMutating = true

    public init() {}

    public func run(_ input: Input, context: ToolContext) async throws -> Output {
        let ids = Set(input.ids)
        guard !ids.isEmpty, ids.count <= DraftSupport.maximumItems else {
            throw DraftRefused("Give 1 to \(DraftSupport.maximumItems) ids.")
        }
        let today = DraftSupport.start(of: context.today, context)
        try await context.sandbox.edit(asOf: context.today) { draft in
            for id in ids {
                draft.plans.remove(at: try DraftSupport.editableIndex(of: id, in: draft.plans, today: today))
            }
        }
        return Output(removed: ids.count, assessment: await DraftSupport.assessment(context))
    }
}

/// `set_notes`: writes the notes of cycles and planned workouts in the draft, changing nothing else (KIT-39).
public struct SetNotesTool: TrainingTool {
    /// The notes to set.
    public struct Input: ToolInput {
        /// The notes of one cycle or planned workout.
        public struct Entry: Codable, Sendable {
            public var id: UUID
            /// The whole of the new notes; an empty string removes them.
            public var notes: String

            public init(id: UUID, notes: String) {
                self.id = id
                self.notes = notes
            }
        }

        /// Cycle ids from `list_cycles` or `diff_sandbox`.
        public var cycles: [Entry]?
        /// Planned workout ids from `list_planned_activities` or `diff_sandbox`.
        public var planned: [Entry]?

        public init(cycles: [Entry]? = nil, planned: [Entry]? = nil) {
            self.cycles = cycles
            self.planned = planned
        }

        public static let example = Input(
            cycles: [Entry(id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!, notes: "Recovery: absorb the block.")],
            planned: [Entry(id: UUID(uuidString: "00000000-0000-0000-0000-000000000002")!, notes: "Practise race fuelling.")])
    }

    /// What the tool returns.
    public struct Output: Codable, Sendable, Equatable {
        public var cycles: Int
        public var planned: Int
    }

    public static let name = "set_notes"
    public static let description = """
        Writes notes on cycles and planned workouts in the draft, without moving or laying out anything, up to 100 in one call. \
        A cycle's notes say why it is shaped as it is (focus, load, step-up or recovery, how it serves the goal); a planned \
        workout's say why it is there or what to watch for, not its steps. Keep them to a sentence or two. The new text \
        replaces the old, which the athlete may have written: read it first and keep what still holds. Completed and past \
        workouts can't be changed. Nothing changes for the athlete until they approve the draft in the Mac app.
        """
    public static let isMutating = true

    public init() {}

    public func run(_ input: Input, context: ToolContext) async throws -> Output {
        let cycles = try (input.cycles ?? []).map { (id: $0.id, notes: try DraftSupport.checkNotes($0.notes)) }
        let planned = try (input.planned ?? []).map { (id: $0.id, notes: try DraftSupport.checkNotes($0.notes)) }
        let count = cycles.count + planned.count
        guard count > 0, count <= DraftSupport.maximumItems else {
            throw DraftRefused("Give 1 to \(DraftSupport.maximumItems) notes.")
        }
        let today = DraftSupport.start(of: context.today, context)
        try await context.sandbox.edit(asOf: planned.isEmpty ? nil : context.today) { draft in
            for entry in cycles {
                guard let index = draft.cycles.firstIndex(where: { $0.id == entry.id }) else {
                    throw DraftRefused("The draft has no cycle \(entry.id.uuidString). Use diff_sandbox to see what it holds.")
                }
                draft.cycles[index].notes = entry.notes
            }
            for entry in planned {
                let index = try DraftSupport.editableIndex(of: entry.id, in: draft.plans, today: today)
                draft.plans[index].notes = entry.notes
            }
        }
        return Output(cycles: cycles.count, planned: planned.count)
    }
}

/// `diff_sandbox`: reads the draft back.
public struct DiffSandboxTool: TrainingTool {
    /// The days whose planned workouts to list.
    public struct Input: ToolInput {
        /// The first day, `yyyy-MM-dd`; today when left out.
        public var from: String?
        /// The last day, included; the draft's last planned day when left out.
        public var to: String?
        /// How many to skip: the `nextOffset` of the page before.
        public var offset: Int?

        public init(from: String? = nil, to: String? = nil, offset: Int? = nil) {
            self.from = from
            self.to = to
            self.offset = offset
        }

        public static let example = Input(from: "2027-01-04", to: "2027-01-31", offset: 0)
    }

    /// One planned workout of the draft.
    public struct Item: Codable, Sendable, Equatable {
        public var id: UUID
        public var date: String
        public var workoutID: UUID
        public var workoutName: String?
        /// `added`, `changed`, `completed` or `unchanged` against the current plan.
        public var status: String
        public var notes: String?
        /// The day's own course: its name, `none`, or `template` for one taken back off; left out when it has none of its own.
        public var course: String?
        /// The day's own test segment, likewise.
        public var testSegment: String?
    }

    /// What the tool returns.
    public struct Output: Codable, Sendable, Equatable {
        /// The new plan's name, `nil` while the draft edits the current plan.
        public var newPlanName: String?
        /// The race the new plan builds towards, an id from `list_races`.
        public var newPlanTargetRaceID: UUID?
        /// Whether there is anything for the athlete to approve.
        public var hasChanges: Bool
        public var added: Int
        public var changed: Int
        /// The current plan's workouts that the draft no longer has.
        public var removed: [Item]
        /// Whether `removed` was cut off.
        public var removedTruncated: Bool
        public var cyclesAdded: Int
        public var cyclesRemoved: Int
        /// The draft's cycles that overlap the range, the first to start first, at most ``DiffSandboxTool/maximumCycles``.
        public var cycles: [LayoutCyclesTool.Item]
        /// Whether later cycles were left out; ask again from a later day.
        public var cyclesTruncated: Bool
        public var workoutsCreated: Int
        /// The draft's planned workouts in the range, oldest first.
        public var planned: [Item]
        public var matched: Int
        public var nextOffset: Int?
        public var assessment: DraftSupport.Assessment
    }

    public static let name = "diff_sandbox"
    public static let description = """
        The draft against the current plan: what it adds, changes and removes, its planned workouts and cycles (level, phase, \
        load role) with their notes in a range (from today by default), and what the guardrails find. Read it before telling the athlete what the \
        draft holds. A long list of workouts comes in pages: pass nextOffset as offset. When cyclesTruncated, ask again with a \
        later from for the cycles after.
        """
    public static let isMutating = false

    /// The most cycles listed: fewer than the workouts, so that a large draft stays under the limit on a result's size.
    public static let maximumCycles = 50

    public init() {}

    public func run(_ input: Input, context: ToolContext) async throws -> Output {
        let zone = context.athlete.timeZone
        let diff = await context.sandbox.diff()
        let plans = await context.sandbox.plans
        let workouts = await context.sandbox.workouts
        let names = Dictionary(workouts.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        let from = try input.from.map { try ToolDay.start(of: $0, in: zone) } ?? DraftSupport.start(of: context.today, context)
        let to = try input.to.map { try ToolDay.range(from: $0, to: $0, in: zone).upperBound }
        let added = Set(diff.plans.added.map(\.id))
        let changed = Set(diff.plans.modified.map(\.id))
        let courseNames = try await ToolCourses.names(context)
        let previous = Dictionary(diff.plans.previous.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        func own(_ id: UUID?, was: UUID?) -> String? {
            guard let id else { return was == nil ? nil : "template" }
            return id == PlannedActivity.noCourseID ? "none" : courseNames[id] ?? id.uuidString
        }
        func item(_ plan: PlannedActivity, _ status: String) -> Item {
            Item(
                id: plan.id, date: ToolDay.string(plan.date, in: zone), workoutID: plan.workoutID,
                workoutName: names[plan.workoutID], status: status, notes: plan.notes,
                course: own(plan.courseID, was: previous[plan.id]?.courseID),
                testSegment: own(plan.testSegmentID, was: previous[plan.id]?.testSegmentID))
        }
        let found = plans.filter { plan in plan.date >= from && to.map { plan.date <= $0 } ?? true }
            .sorted { ($0.date, $0.id.uuidString) < ($1.date, $1.id.uuidString) }
        let page = ToolPage(
            found, offset: input.offset, limit: nil, default: DraftSupport.maximumItems, maximum: DraftSupport.maximumItems)
        let cycles = await context.sandbox.cycles.filter { cycle in
            // A range that ends before it starts holds nothing, also not a cycle that spans both ends.
            cycle.dateRange.upperBound >= from && to.map { $0 >= from && cycle.dateRange.lowerBound <= $0 } ?? true
        }
        let removed = diff.plans.removed.sorted { ($0.date, $0.id.uuidString) < ($1.date, $1.id.uuidString) }
        return Output(
            newPlanName: diff.newPlan?.name, newPlanTargetRaceID: diff.newPlan?.targetRaceID, hasChanges: !diff.isEmpty, added: added.count, changed: changed.count,
            removed: removed.prefix(DraftSupport.maximumItems).map { item($0, "removed") },
            removedTruncated: removed.count > DraftSupport.maximumItems,
            cyclesAdded: diff.cycles.added.count, cyclesRemoved: diff.cycles.removed.count,
            cycles: Array(LayoutCyclesTool.Item.list(cycles, in: zone).prefix(Self.maximumCycles)),
            cyclesTruncated: cycles.count > Self.maximumCycles,
            workoutsCreated: diff.workouts.added.count,
            planned: page.items.map { plan in
                item(
                    plan,
                    added.contains(plan.id) ? "added" : changed.contains(plan.id) ? "changed"
                        : plan.completedActivityID != nil ? "completed" : "unchanged")
            },
            matched: found.count, nextOffset: page.nextOffset,
            assessment: await DraftSupport.assessment(context))
    }
}
