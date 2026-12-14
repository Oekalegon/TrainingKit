import Foundation

/// Changes the athlete makes to a performed activity.
extension TrainingModel {
    /// Sets the sport and venue of the activity `id`, e.g. when the Watch recorded a treadmill run as
    /// outdoors, and marks it ``Activity/isSportEdited`` so a later re-import or join rebuild keeps
    /// the choice.
    ///
    /// Neither sport nor venue feeds the recorded training load, so the fitness series isn't recomputed
    /// for the activity itself. A joined activity the activity is a piece of is rebuilt from its pieces
    /// (see ``refreshJoins(containing:)``), which does recompute. Reloads ``activities`` from the store.
    ///
    /// Sport and venue do feed the forecast of future plans, through ``paceHistory``'s observations:
    /// call ``refreshPaceHistory(in:gapThresholdSeconds:)`` afterwards so the forecasts follow. The activity keeps its plan link, even if the new sport
    /// wouldn't have matched that plan. Looks the activity up in the store, not in the loaded
    /// window, and does nothing if it doesn't exist. Serialized with imports through the same queue.
    ///
    /// - Parameters:
    ///   - sport: The sport to set.
    ///   - venue: The venue to set, or `nil` for none.
    ///   - id: The activity to change.
    ///   - today: Used for the range reloaded when nothing has been loaded yet.
    public func setSport(_ sport: Sport, venue: Venue?, forActivityID id: UUID, asOf today: Date = .now) async throws {
        try await runQueued {
            guard var activity = try await self.stores.activityStore.activity(id: id) else { return }
            guard activity.sport != sport || activity.venue != venue || !activity.isSportEdited else { return }
            activity.sport = sport
            activity.venue = venue
            activity.isSportEdited = true
            // A sport done without shoes takes none along, or its distance would count for the pair (IOS-145).
            if !ShoeKind.sports.contains(sport) { activity.shoeID = nil }
            try await self.stores.activityStore.upsert([activity])
            let range = self.loadedRange ?? (today...today)
            let days = try await self.stores.activityStore.joinedActivity(containing: id) == nil
                ? [] : try await self.refreshJoins(containing: [id])
            if let earliest = days.min() {
                try await self.reloadAfterJoinChange(from: earliest, asOf: today)
            } else {
                self.activities = try await self.stores.activityStore.activities(in: range)
            }
        }
    }

    /// Saves everything the athlete can change about the activity `id` (IOS-119): sport and venue, title,
    /// perceived exertion, notes, tags (IOS-120) and shoes (IOS-145).
    ///
    /// A changed sport or venue marks the activity ``Activity/isSportEdited``, as ``setSport(_:venue:forActivityID:asOf:)``
    /// does. A changed exertion recomputes the fitness series, since it scores an activity without heart rate.
    /// Title and notes are trimmed, and empty ones are stored as `nil`. Does nothing if the activity doesn't exist.
    ///
    /// On a joined activity, what is entered stays through a rebuild, but is lost when it is split again; and a
    /// title, notes or exertion cleared there comes back at the next rebuild if a piece still has one. Tags chosen
    /// there, none included, stay through a rebuild.
    ///
    /// - Parameters:
    ///   - id: The activity to change.
    ///   - sport: Its sport.
    ///   - venue: Its venue, or `nil` for none.
    ///   - title: The athlete's name for it, or `nil` for none.
    ///   - perceivedExertion: Borg CR10 rating (1...10), or `nil` for none; other values are clamped.
    ///   - notes: The athlete's notes, or `nil` for none.
    ///   - tags: Its tags, or `nil` to follow the linked plan.
    ///   - shoeID: The shoes it was done in, or `nil` for none; none is kept for a sport done without (``ShoeKind/sports``).
    ///   - today: Used for the range reloaded when nothing has been loaded yet.
    /// - Returns: The activity as stored, or `nil` if there is none with `id`.
    @discardableResult
    public func editActivity(
        id: UUID, sport: Sport, venue: Venue?, title: String?, perceivedExertion: Int?, notes: String?,
        tags: [ActivityTag]?, shoeID: UUID?, asOf today: Date = .now
    ) async throws -> Activity? {
        func cleaned(_ text: String?) -> String? {
            let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return trimmed.isEmpty ? nil : trimmed
        }
        var stored: Activity?
        try await runQueued {
            guard var activity = try await self.stores.activityStore.activity(id: id) else { return }
            let original = activity
            if activity.sport != sport || activity.venue != venue {
                activity.sport = sport
                activity.venue = venue
                activity.isSportEdited = true
            }
            activity.title = cleaned(title)
            activity.notes = cleaned(notes)
            activity.tags = tags.map(ActivityTag.normalized)
            activity.shoeID = ShoeKind.sports.contains(sport) ? shoeID : nil
            activity.perceivedExertion = perceivedExertion.map { min(max($0, 1), 10) }
            stored = activity
            guard activity != original else { return }
            try await self.stores.activityStore.upsert([activity])
            let range = self.loadedRange ?? (today...today)
            var days = try await self.stores.activityStore.joinedActivity(containing: id) == nil
                ? [] : try await self.refreshJoins(containing: [id])
            if activity.perceivedExertion != original.perceivedExertion { days.append(activity.start) }
            if let earliest = days.min() {
                try await self.reloadAfterJoinChange(from: earliest, asOf: today)
            } else {
                self.activities = try await self.stores.activityStore.activities(in: range)
            }
        }
        return stored
    }

    /// Sets how the maps of the activity `id` look (IOS-149): the app's name for the look, or `nil` for its default.
    ///
    /// Kept with the activity, so the choice reaches the athlete's other devices, and through re-imports and joins. Nothing
    /// is computed from it, so only the loaded activity is replaced and the fitness-metrics cache stays as it is. Does
    /// nothing if the activity doesn't exist or already has this look. Pass a name for the app's default as well, rather
    /// than `nil`, so it wins over the pieces' look when a join is rebuilt (``Activity/mapType``).
    ///
    /// - Parameters:
    ///   - mapType: The look, or `nil` for the app's default.
    ///   - id: The activity to change.
    public func setMapType(_ mapType: String?, forActivityID id: UUID) async throws {
        try await runQueued {
            guard var activity = try await self.stores.activityStore.activity(id: id),
                  activity.mapType != mapType else { return }
            activity.mapType = mapType
            try await self.stores.activityStore.upsert([activity])
            if let index = self.activities.firstIndex(where: { $0.id == id }) {
                self.activities[index].mapType = mapType
            }
        }
    }

    /// The tags `activity` shows (IOS-120): the athlete's choice, or else what its linked planned workout gives
    /// it: the tags of the template it was made from (``WorkoutTemplate/tags``), else the one of its session
    /// type. Only plans and workouts that are loaded are looked at; a list over all dates reads its own and calls
    /// ``tags(chosen:linkedPlanID:plans:workouts:templates:)``.
    public func tags(for activity: Activity) -> [ActivityTag] {
        tags(
            chosen: activity.tags, linkedPlanID: activity.linkedPlanID, plans: plans, workouts: workouts,
            templates: templates)
    }

    /// The tags an activity shows, from plans and workouts the caller read itself, for lists over all dates.
    ///
    /// - Parameters:
    ///   - chosen: The activity's ``Activity/tags``.
    ///   - linkedPlanID: The plan it is linked to, if any.
    ///   - plans: The planned activities to look that plan up in.
    ///   - workouts: The workouts to look the plan's workout up in.
    ///   - templates: The athlete's templates, to look up the one the workout was made from.
    public func tags(
        chosen: [ActivityTag]?, linkedPlanID: UUID?, plans: [PlannedActivity], workouts: [StructuredWorkout],
        templates: [WorkoutTemplate]
    ) -> [ActivityTag] {
        if let chosen { return chosen }
        guard let linkedPlanID, let plan = plans.first(where: { $0.id == linkedPlanID }),
              let workout = workouts.first(where: { $0.id == plan.workoutID }) else { return [] }
        // Read from the template now, not copied into the workout, so tagging a template also tags the workouts
        // already planned from it.
        if let tags = templates.first(where: { $0.id == workout.templateID })?.tags { return tags }
        return [ActivityTag(sessionType: workout.sessionType)]
    }
}
