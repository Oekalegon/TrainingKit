import TrainingCore

extension ToolRegistry {
    /// A registry of the read-only Training tools (KIT-15): the athlete's settings, completed activities and the fitness series.
    ///
    /// None of them writes anywhere. The sandbox tools that propose plan changes are registered separately (KIT-20).
    public static func trainingReadTools() -> ToolRegistry {
        var registry = ToolRegistry()
        registry.register(GetAthleteProfileTool())
        registry.register(ListActivitiesTool())
        registry.register(GetFitnessMetricsTool())
        return registry
    }
}
