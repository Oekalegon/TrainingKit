import TrainingCore

/// Provider-neutral tool registry, JSON schema generation, and the `PlanSandbox` mutation seam
/// that lets an LLM coach propose plan changes without touching the committed stores directly
/// (the race tools are the exception and save at once, KIT-26).
public enum TrainingTools {}
