import Foundation
import SwiftData

/// Incomplete rows allow zero, but still share the backup format's finite bounds.
enum WorkoutValueLimits {
  static let weight = 0.0...10_000
  static let repetitions = 0...100_000
  static let duration = 0...604_800
  static let distance = 0.0...10_000
  static let calories = 0.0...100_000
  static func accepts(weight kg: Double, reps: Int, seconds: Int) -> Bool {
    weight.contains(kg) && repetitions.contains(reps) && duration.contains(seconds)
  }
  static func accepts(seconds: Int, km: Double, kcal: Double) -> Bool {
    duration.contains(seconds) && distance.contains(km) && calories.contains(kcal)
  }
}

@Model
final class Workout {
  @Attribute(.unique) var id: UUID
  var title: String
  var startedAt: Date
  var endedAt: Date?
  var statusRaw: String
  var notes: String
  var routineNameSnapshot: String?
  var restEndsAt: Date?

  @Relationship(deleteRule: .cascade, inverse: \WorkoutExercise.workout)
  var exercises: [WorkoutExercise]

  init(
    id: UUID = UUID(),
    title: String,
    startedAt: Date = .now,
    endedAt: Date? = nil,
    status: WorkoutStatus = .inProgress,
    notes: String = "",
    routineNameSnapshot: String? = nil,
    exercises: [WorkoutExercise] = []
  ) {
    self.id = id
    self.title = title
    self.startedAt = startedAt
    self.endedAt = endedAt
    self.statusRaw = status.rawValue
    self.notes = notes
    self.routineNameSnapshot = routineNameSnapshot
    self.exercises = exercises
  }

  var status: WorkoutStatus {
    get { WorkoutStatus(rawValue: statusRaw) ?? .inProgress }
    set { statusRaw = newValue.rawValue }
  }

  var sortedExercises: [WorkoutExercise] {
    exercises.sorted { lhs, rhs in
      lhs.orderIndex == rhs.orderIndex
        ? lhs.id.uuidString < rhs.id.uuidString : lhs.orderIndex < rhs.orderIndex
    }
  }

  /// A valid completed item is required; every completed item must be valid.
  var hasValidResult: Bool { validationMessage == nil }

  /// Only gate new saves on unfinished values. Historical results and summaries
  /// retain the original rule that unfinished rows never count as training.
  var draftBoundsMessage: String? {
    for exercise in exercises {
      for set in exercise.strengthSets where !set.isWithinLimits {
        return L10n.text("workout.checkSet", exercise.displayName, set.orderIndex + 1)
      }
      if exercise.cardioEntries.contains(where: { !$0.isWithinLimits }) {
        return L10n.text("workout.checkCardio", exercise.displayName)
      }
    }
    return nil
  }

  var validationMessage: String? {
    guard !title.trimmed.isEmpty else { return L10n.text("workout.nameRequired") }
    var hasResult = false
    for exercise in exercises {
      if exercise.trackingMode.usesSets {
        for set in exercise.strengthSets where set.isCompleted {
          guard set.isValid(for: exercise.trackingMode) else {
            return L10n.text("workout.checkSet", exercise.displayName, set.orderIndex + 1)
          }
          hasResult = true
        }
      } else {
        for cardio in exercise.cardioEntries {
          if cardio.durationSeconds == 0 && cardio.distanceKilometers == 0 && cardio.calories == 0 {
            continue
          }
          guard cardio.isValid else { return L10n.text("workout.checkCardio", exercise.displayName) }
          hasResult = true
        }
      }
    }
    return hasResult ? nil : L10n.text("workout.resultRequired")
  }

}

@Model
final class WorkoutExercise {
  @Attribute(.unique) var id: UUID
  var sourceExerciseID: String
  var nameEnSnapshot: String
  var nameZhSnapshot: String
  var orderIndex: Int
  var trackingModeRaw: String
  var notes: String
  var workout: Workout?

  @Relationship(deleteRule: .cascade, inverse: \StrengthSet.exercise)
  var strengthSets: [StrengthSet]

  @Relationship(deleteRule: .cascade, inverse: \CardioEntry.exercise)
  var cardioEntries: [CardioEntry]

  init(
    id: UUID = UUID(),
    sourceExerciseID: String,
    nameEnSnapshot: String,
    nameZhSnapshot: String,
    orderIndex: Int,
    trackingMode: TrackingMode,
    notes: String = "",
    strengthSets: [StrengthSet] = [],
    cardioEntries: [CardioEntry] = []
  ) {
    self.id = id
    self.sourceExerciseID = sourceExerciseID
    self.nameEnSnapshot = nameEnSnapshot
    self.nameZhSnapshot = nameZhSnapshot
    self.orderIndex = orderIndex
    self.trackingModeRaw = trackingMode.rawValue
    self.notes = notes
    self.strengthSets = strengthSets
    self.cardioEntries = cardioEntries
  }

  var displayName: String { L10n.name(zh: nameZhSnapshot, en: nameEnSnapshot) }

  var trackingMode: TrackingMode {
    get { TrackingMode(rawValue: trackingModeRaw) ?? .strength }
    set { trackingModeRaw = newValue.rawValue }
  }

  var sortedStrengthSets: [StrengthSet] {
    strengthSets.sorted { lhs, rhs in
      lhs.orderIndex == rhs.orderIndex
        ? lhs.id.uuidString < rhs.id.uuidString : lhs.orderIndex < rhs.orderIndex
    }
  }
}

@Model
final class StrengthSet {
  @Attribute(.unique) var id: UUID
  var orderIndex: Int
  var weightKilograms: Double
  var repetitions: Int
  var durationSeconds: Int = 0
  var isCompleted: Bool
  var rir: Int?
  var setRoleRaw: String = "unknown"
  var exercise: WorkoutExercise?

  init(
    id: UUID = UUID(),
    orderIndex: Int,
    weightKilograms: Double = 0,
    repetitions: Int = 8,
    durationSeconds: Int = 0,
    isCompleted: Bool = false,
    rir: Int? = nil,
    setRole: SetRole = .unknown
  ) {
    self.id = id
    self.orderIndex = orderIndex
    self.weightKilograms = weightKilograms
    self.repetitions = repetitions
    self.durationSeconds = durationSeconds
    self.isCompleted = isCompleted
    self.rir = rir
    self.setRoleRaw = setRole.rawValue
  }

  var setRole: SetRole {
    get { SetRole(rawValue: setRoleRaw) ?? .unknown }
    set { setRoleRaw = newValue.rawValue }
  }

  var isWithinLimits: Bool {
    WorkoutValueLimits.accepts(weight: weightKilograms, reps: repetitions, seconds: durationSeconds)
      && rir.map({ (0...5).contains($0) }) != false && SetRole(rawValue: setRoleRaw) != nil
  }

  func isValid(for mode: TrackingMode) -> Bool {
    guard isWithinLimits else { return false }
    switch mode {
    case .strength, .repetitions: return repetitions > 0
    case .duration: return durationSeconds > 0
    case .cardio: return false
    }
  }
}

@Model
final class CardioEntry {
  @Attribute(.unique) var id: UUID
  var durationSeconds: Int
  var distanceKilometers: Double
  var calories: Double
  var exercise: WorkoutExercise?

  init(
    id: UUID = UUID(),
    durationSeconds: Int = 0,
    distanceKilometers: Double = 0,
    calories: Double = 0
  ) {
    self.id = id
    self.durationSeconds = durationSeconds
    self.distanceKilometers = distanceKilometers
    self.calories = calories
  }

  var isWithinLimits: Bool {
    WorkoutValueLimits.accepts(seconds: durationSeconds, km: distanceKilometers, kcal: calories)
  }
  var isValid: Bool { isWithinLimits && durationSeconds > 0 }
}

@Model
final class Routine {
  @Attribute(.unique) var id: UUID
  var name: String
  var notes: String
  var createdAt: Date
  var updatedAt: Date

  @Relationship(deleteRule: .cascade, inverse: \RoutineExercise.routine)
  var exercises: [RoutineExercise]

  init(
    id: UUID = UUID(),
    name: String,
    notes: String = "",
    createdAt: Date = .now,
    updatedAt: Date = .now,
    exercises: [RoutineExercise] = []
  ) {
    self.id = id
    self.name = name
    self.notes = notes
    self.createdAt = createdAt
    self.updatedAt = updatedAt
    self.exercises = exercises
  }

  var sortedExercises: [RoutineExercise] {
    exercises.sorted { lhs, rhs in
      lhs.orderIndex == rhs.orderIndex
        ? lhs.id.uuidString < rhs.id.uuidString : lhs.orderIndex < rhs.orderIndex
    }
  }
}

@Model
final class RoutineExercise {
  @Attribute(.unique) var id: UUID
  var sourceExerciseID: String
  var nameEnSnapshot: String
  var nameZhSnapshot: String
  var orderIndex: Int
  var trackingModeRaw: String
  var defaultSetCount: Int
  var defaultRepetitions: Int
  var defaultWeightKilograms: Double
  var defaultDurationSeconds: Int
  var defaultDistanceKilometers: Double
  var routine: Routine?

  init(
    id: UUID = UUID(),
    sourceExerciseID: String,
    nameEnSnapshot: String,
    nameZhSnapshot: String,
    orderIndex: Int,
    trackingMode: TrackingMode,
    defaultSetCount: Int = 3,
    defaultRepetitions: Int = 8,
    defaultWeightKilograms: Double = 0,
    defaultDurationSeconds: Int = 0,
    defaultDistanceKilometers: Double = 0
  ) {
    self.id = id
    self.sourceExerciseID = sourceExerciseID
    self.nameEnSnapshot = nameEnSnapshot
    self.nameZhSnapshot = nameZhSnapshot
    self.orderIndex = orderIndex
    self.trackingModeRaw = trackingMode.rawValue
    self.defaultSetCount = defaultSetCount
    self.defaultRepetitions = defaultRepetitions
    self.defaultWeightKilograms = defaultWeightKilograms
    self.defaultDurationSeconds = defaultDurationSeconds
    self.defaultDistanceKilometers = defaultDistanceKilometers
  }

  var displayName: String { L10n.name(zh: nameZhSnapshot, en: nameEnSnapshot) }

  var trackingMode: TrackingMode {
    get { TrackingMode(rawValue: trackingModeRaw) ?? .strength }
    set { trackingModeRaw = newValue.rawValue }
  }

  var hasValidDefaults: Bool {
    switch trackingMode {
    case .strength:
      (1...100).contains(defaultSetCount)
        && (1...100_000).contains(defaultRepetitions)
        && defaultWeightKilograms.isFinite && (0...10_000).contains(defaultWeightKilograms)
    case .repetitions:
      defaultSetCount > 0 && defaultSetCount <= 100 && (1...100_000).contains(defaultRepetitions)
    case .duration:
      defaultSetCount > 0 && defaultSetCount <= 100
        && (0...604_800).contains(defaultDurationSeconds)
    case .cardio:
      (0...604_800).contains(defaultDurationSeconds)
        && defaultDistanceKilometers.isFinite && (0...10_000).contains(defaultDistanceKilometers)
    }
  }
}
