# ``TrainingHealthKit``

Imports completed activities, their heart-rate samples and routes from HealthKit, plus resting heart rate and biological sex.

## Overview

`TrainingHealthKit` depends on `TrainingCore` and is available on iOS, watchOS, and macOS 14+. On macOS, HealthKit data only appears when the user has iCloud Health sync enabled — the Mac is otherwise a viewer/planner that receives data through `TrainingPersistence` and CloudKit rather than importing directly.

## Topics

### Overview

- ``TrainingHealthKit``

### Import

- ``HealthKitActivityImporter``
- ``HealthKitImportError``

### Routes

Given a `RouteStore`, ``HealthKitActivityImporter`` reads each workout's `HKWorkoutRoute`, stores it on the device and sets the activity's geographic bounds (MAC-108). For workouts imported before that, run `RouteCatchUp(healthStore:activityStore:routeStore:)`, which reads through ``HealthKitRouteReader``. Both need read access to `HKSeriesType.workoutRoute()`, part of ``HealthKitAuthorization/readTypes``.

- ``HealthKitRouteReader``

### Athlete

- ``HealthKitAthleteReader``
- ``HealthKitAthleteSnapshot``

### Authorization

- ``HealthKitAuthorization``
