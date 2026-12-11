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

### Elevation and cadence

- ``HealthKitSeriesReader``

### Routes

Given a `RouteStore`, ``HealthKitActivityImporter`` reads each workout's `HKWorkoutRoute`, stores it on the device and sets the activity's geographic bounds (MAC-108). For workouts imported before that, run `TrainingModel.catchUpRoutes(using:limit:)` with a ``HealthKitRouteReader``, which queues the pass with the imports. Until route access has been asked for, the reader's reads throw, so nothing is marked as having no route; after asking again, call `TrainingModel.forgetRouteChecks()`. Both need read access to `HKSeriesType.workoutRoute()` together with `HKObjectType.workoutType()`, both part of ``HealthKitAuthorization/readTypes``: HealthKit raises an exception for a route request without its parent workout type.

- ``HealthKitRouteReader``
- ``HealthKitWeatherReader``
- ``HealthKitHeartRateSensorReader``

### Athlete

- ``HealthKitAthleteReader``
- ``HealthKitAthleteSnapshot``

### Authorization

- ``HealthKitAuthorization``
