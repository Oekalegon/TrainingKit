import TrainingCore

extension ToolRegistry {
    /// A registry of the read-only Training tools (KIT-15): the athlete's settings, completed activities and the fitness series.
    ///
    /// None of them writes anywhere. The sandbox tools that propose plan changes are registered separately (KIT-20).
    public static func trainingReadTools() -> ToolRegistry {
        var registry = ToolRegistry()
        registry.register(GetAthleteProfileTool())
        registry.register(ListActivitiesTool())
        registry.register(GetActivityTool())
        registry.register(GetFitnessMetricsTool())
        registry.register(ListPlannedActivitiesTool())
        registry.register(ListCyclesTool())
        registry.register(ListRacesTool())
        registry.register(ListWorkoutsTool())
        registry.register(GetPeriodStatsTool())
        registry.register(EvaluatePlanTool())
        registry.register(GetLoadStatusTool())
        registry.register(ComparePeriodsTool())
        registry.register(ExplainMetricTool())
        return registry
    }
}
