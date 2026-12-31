import Foundation
import HealthKit

/// All constants are versioned engineering priors, not physiological measurements.
enum RecoveryParameters {
  // The v0.1 effort curve stays in production pending independent validation.
  static let version = "recovery-v0.2"
  static let historyDays = 28
  static let inputDays = 90
  // SDK identifiers only; this does not request or read HealthKit.
  static let resistanceActivityCodes: Set<UInt> = [
    HKWorkoutActivityType.traditionalStrengthTraining.rawValue,
    HKWorkoutActivityType.functionalStrengthTraining.rawValue,
    HKWorkoutActivityType.coreTraining.rawValue,
    HKWorkoutActivityType.crossTraining.rawValue,
  ]
  static let tauHours = 36.0
  static let loadScale = 6.0
  static let effortWeights = [1.25, 1.15, 1.05, 1.0, 0.85, 0.70]
  static func effort(rir: Int?) -> Double {
    guard let rir, effortWeights.indices.contains(rir) else { return 1 }
    return effortWeights[rir]
  }
  static func score(residualLoad: Double) -> Double {
    100 * exp(-max(0, residualLoad) / loadScale)
  }
  static func displayedScore(_ score: Double) -> Int { Int((score / 5).rounded()) * 5 }
  static func state(score: Double?) -> RecoveryState {
    guard let score else { return .unknown }
    switch displayedScore(score) {
    case 80...100: return .ready
    case 50..<80: return .moderate
    default: return .low
    }
  }
}

struct RecoveryLoadSession: Equatable, Sendable {
  var workoutID: UUID
  var endedAt: Date
  var load: [MuscleID: Double]
  var quality: [DataQualityFlag]
  var dependencies: [SourceDependency]
  var sources: [DataSource] = [.manual]
  var regionLoad: [MuscleRegionID: Double] = [:]
  var volume: [MuscleID: Double] = [:]
  var effortEstimatedFor: Set<MuscleID> = []
  var historicalEffortFor: Set<MuscleID> = []
}

/// Read only earlier *recorded* working sets. Estimates never become observations.
struct RecoveryEffortHistory {
  struct Example {
    let endedAt: Date
    let set: AnalysisSet
  }
  struct Estimate {
    let rir: Int
    let sourceSetIDs: [UUID]
  }
  private var history: [String: [Example]] = [:]

  mutating func record(_ exercise: AnalysisExercise, endedAt: Date) {
    let examples = exercise.sets.filter {
      $0.isCompleted && $0.role == .working
        && RecoveryCalculator.valid($0, mode: exercise.trackingMode)
    }.sorted {
      $0.orderIndex == $1.orderIndex
        ? $0.id.uuidString < $1.id.uuidString : $0.orderIndex < $1.orderIndex
    }.map { Example(endedAt: endedAt, set: $0) }
    history[key(exercise), default: []].append(contentsOf: examples)
  }

  func estimate(_ set: AnalysisSet, exercise: AnalysisExercise, before date: Date) -> Estimate {
    if let rir = set.rir { return .init(rir: rir, sourceSetIDs: []) }
    let matches = preceding(exercise, before: date).lazy.reversed().filter {
      $0.set.rir != nil && abs($0.set.repetitions - set.repetitions) <= 2
        && (exercise.trackingMode == TrackingMode.repetitions.rawValue
          || abs($0.set.weightKilograms - set.weightKilograms) <= 0.1 * set.weightKilograms)
    }.prefix(5)
    let recorded = matches.compactMap(\.set.rir).sorted()
    // Use the upper median for an even count. Without history the v0.1 neutral effort is RIR 3.
    return .init(
      rir: recorded.isEmpty ? 3 : recorded[recorded.count / 2],
      sourceSetIDs: matches.map(\.set.id))
  }

  func relativeWeight(_ set: AnalysisSet, exercise: AnalysisExercise, before date: Date) -> Double {
    guard exercise.trackingMode == TrackingMode.strength.rawValue, set.weightKilograms > 0 else {
      return 1
    }
    let weights = preceding(exercise, before: date).map(\.set.weightKilograms).filter { $0 > 0 }
      .suffix(10).sorted()
    guard !weights.isEmpty else { return 1 }
    return min(1.5, max(0.5, set.weightKilograms / weights[weights.count / 2]))
  }

  private func preceding(_ exercise: AnalysisExercise, before date: Date) -> [Example] {
    history[key(exercise), default: []].filter {
      $0.endedAt < date
        && date.timeIntervalSince($0.endedAt) <= Double(RecoveryParameters.inputDays) * 86_400
    }
  }

  private func key(_ exercise: AnalysisExercise) -> String {
    "\(exercise.sourceExerciseID)|\(exercise.trackingMode)"
  }
}

/// Sorting keeps array order and encoded reports deterministic.
enum RecoveryEvidence {
  static func dependencies(_ values: [SourceDependency]) -> [SourceDependency] {
    Array(Set(values)).sorted {
      let a = "\($0.kind.rawValue)|\($0.id)|\($0.healthType?.rawValue ?? "")"
      let b = "\($1.kind.rawValue)|\($1.id)|\($1.healthType?.rawValue ?? "")"
      return a < b
    }
  }
  static func quality(_ values: [DataQualityFlag]) -> [DataQualityFlag] {
    Array(Set(values.map(\.rawValue))).sorted().compactMap(DataQualityFlag.init(rawValue:))
  }
  static func sources(_ facts: [MetricFact]) -> [DataSource] {
    sortedSources(facts.flatMap(\.sources))
  }
  static func sortedSources(_ sources: [DataSource]) -> [DataSource] {
    Array(Set(sources)).sorted {
      "\($0.kind.rawValue)|\($0.identifier)|\($0.version ?? "")"
        < "\($1.kind.rawValue)|\($1.identifier)|\($1.version ?? "")"
    }
  }
}
