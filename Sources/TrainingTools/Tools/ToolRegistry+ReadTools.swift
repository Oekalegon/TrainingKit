import TrainingCore

extension ToolRegistry {
    /// A registry of the read-only Training tools (KIT-15): the athlete's settings, completed activities and the fitness series.
    ///
    /// None of them writes anywhere. The sandbox tools that propose plan changes are in ``trainingTools()``.
    public static func trainingReadTools() -> ToolRegistry {
        var registry = ToolRegistry()
        registry.register(GetAthleteProfileTool())
        registry.register(ListActivitiesTool())
        registry.register(GetActivityTool())
        registry.register(GetFitnessMetricsTool())
        registry.register(ListPlannedActivitiesTool())
        registry.register(ListCyclesTool())
        registry.register(ListRacesTool())
        registry.register(ListCoursesTool())
        registry.register(ListWorkoutsTool())
        registry.register(GetWorkoutTool())
        registry.register(GetPeriodStatsTool())
        registry.register(GetCycleStatsTool())
        registry.register(EvaluatePlanTool())
        registry.register(GetLoadStatusTool())
        registry.register(ComparePeriodsTool())
        registry.register(ExplainMetricTool())
        return registry
    }

    /// The read tools, the tools that draft a plan in the ``PlanSandbox`` (KIT-20) and the what-if on it (KIT-21).
    ///
    /// None writes to the stores (the race tools, which do, are added with ``registerRaceWriteTools()``): the app commits the draft once the athlete approves it, which is no tool.
    public static func trainingTools() -> ToolRegistry {
        var registry = trainingReadTools()
        registry.register(StartDraftPlanTool())
        registry.register(ResetDraftTool())
        registry.register(CreateWorkoutTool())
        registry.register(AddPlannedActivityTool())
        registry.register(MovePlannedActivityTool())
        registry.register(RemovePlannedActivityTool())
        registry.register(LayoutCyclesTool())
        registry.register(SetNotesTool())
        registry.register(DiffSandboxTool())
        registry.register(SimulatePlanChangeTool())
        return registry
    }

    /// Adds `add_race` and `update_race` (KIT-26), which save to ``ToolContext/stores`` at once instead of to the draft.
    ///
    /// They are not part of ``trainingReadTools()`` or ``trainingTools()``: a host registers them when it can take the
    /// writes, for example with a ``RaceStore`` in the context that saves through its `TrainingModel`.
    public mutating func registerRaceWriteTools() {
        register(AddRaceTool())
        register(UpdateRaceTool())
    }
}
