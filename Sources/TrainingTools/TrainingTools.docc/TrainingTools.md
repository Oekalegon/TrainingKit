# ``TrainingTools``

Provider-neutral tool registry, JSON schema generation, and the plan sandbox for LLM-driven coaching.

## Overview

`TrainingTools` depends on `TrainingCore` and is available on all supported platforms. It defines a provider-neutral tool registry and JSON schemas, plus the `PlanSandbox` mutation seam that lets an LLM coach propose plan changes without touching the committed stores directly. The race tools are the exception: they save at once (KIT-26). The lists of workouts and planned workouts stay short; ``GetWorkoutTool`` gives the steps of the ones asked for. `TrainingToolsAnthropic` and `TrainingToolsFoundationModels` adapt this registry to specific model providers.

## Topics

### Overview

- ``TrainingTools``

### Read-only tools (KIT-15)

- ``ToolRegistry/trainingReadTools()``
- ``DataFreshness``
- ``GetAthleteProfileTool``
- ``ListActivitiesTool``
- ``GetActivityTool``
- ``GetLoadStatusTool``
- ``ComparePeriodsTool``
- ``ExplainMetricTool``
- ``GetFitnessMetricsTool``
- ``ListPlannedActivitiesTool``
- ``ListCyclesTool``
- ``ListRacesTool``
- ``ListCoursesTool``
- ``ListWorkoutsTool``
- ``GetWorkoutTool``
- ``GetPeriodStatsTool``
- ``GetCycleStatsTool``
- ``EvaluatePlanTool``

### Drafting a plan for approval (KIT-20)

- ``ToolRegistry/trainingTools()``
- ``PlanSandbox``
- ``SandboxDiff``
- ``PlanSandboxError``
- ``DraftSupport``
- ``StartDraftPlanTool``
- ``ResetDraftTool``
- ``CreateWorkoutTool``
- ``AddPlannedActivityTool``
- ``MovePlannedActivityTool``
- ``RemovePlannedActivityTool``
- ``LayoutCyclesTool``
- ``SetNotesTool``
- ``DiffSandboxTool``

### Adding and changing races (KIT-26)

These save to the stores at once, without a draft.

- ``ToolRegistry/registerRaceWriteTools()``
- ``ToolRegistry/registerCourseWriteTools()``
- ``AddRaceTool``
- ``UpdateRaceTool``
- ``RaceToolOutput``
- ``ToolRacePriority``
- ``ToolRaceTargetInput``
- ``ToolRaceTarget``

### Trying a change (KIT-21)

- ``SimulatePlanChangeTool``
- ``PlanComparison``
