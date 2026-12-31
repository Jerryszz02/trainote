import Foundation

/// Calibration uses subsequent comparable performance; soreness is not a fitted outcome.
/// No learned parameters are stored. Every invocation replays the current manual snapshot.
enum RecoveryCalibration {
  struct Observation: Equatable {
    var workoutID: UUID
    var date: Date
    var observedPerformance: Double
    var priorLoads: [RecoveryLoadSession]
    var dependencies: [SourceDependency]
    var sessionVolumeKilograms: Double? = nil
    var soreness: SorenessLevel? = nil
    var feeling: OverallFeeling? = nil
  }
  struct Result {
    var tauHours: Double = RecoveryParameters.tauHours
    var isAdopted = false
    var evaluatedAt: Date?
    var trainingCount = 0
    var holdoutCount = 0
    var baselineError: Double?
    var candidateError: Double?
    var windowStart: Date
    var dependencies: [SourceDependency] = []
    var sources: [DataSource] = [.manual]
  }

  static func evaluate(
    input: AnalysisInput, sessions: [RecoveryLoadSession],
    mapping: ExerciseMuscleMap, resetAt: Date?, unallocated: [RecoveryLoadSession] = []
  ) -> [MuscleID: Result] {
    let observations = observations(
      input: input, sessions: sessions, mapping: mapping, resetAt: resetAt, unallocated: unallocated
    )
    return Dictionary(
      uniqueKeysWithValues: MuscleID.allCases.map { muscle in
        var result = fit(observations[muscle] ?? [], muscle: muscle, asOf: input.asOf)
        // Coverage exclusions are inputs to eligibility and retain their complete lineage.
        result.dependencies = RecoveryEvidence.dependencies(
          result.dependencies + unallocated.flatMap(\.dependencies))
        result.sources = RecoveryEvidence.sortedSources([.manual] + unallocated.flatMap(\.sources))
        result.windowStart = min(
          result.windowStart, unallocated.map(\.endedAt).min() ?? result.windowStart)
        return (muscle, result)
      })
  }

  static func fit(_ observations: [Observation], muscle: MuscleID, asOf: Date) -> Result {
    let ordered = observations.filter { $0.date <= asOf && $0.observedPerformance.isFinite }
      .sorted {
        $0.date == $1.date ? $0.workoutID.uuidString < $1.workoutID.uuidString : $0.date < $1.date
      }
    var result = Result(windowStart: ordered.first?.date ?? asOf)
    guard ordered.count >= 10 else { return result }
    // Six fit observations plus four later observations, never the same rows.
    for count in 10...ordered.count {
      let prefix = Array(ordered.prefix(count))
      let date = prefix.last!.date
      if let last = result.evaluatedAt, date.timeIntervalSince(last) < 7 * 86_400 { continue }
      let train = Array(prefix.dropLast(4))
      let holdout = Array(prefix.suffix(4))
      guard let fitEnd = train.last?.date, let validationStart = holdout.first?.date,
        fitEnd < validationStart
      else { continue }
      let low = max(24, result.tauHours * 0.9)
      let high = min(72, result.tauHours * 1.1)
      let candidates = (0...20).map { low + (high - low) * Double($0) / 20 }
      let tau = candidates.min { lhs, rhs in
        let a = error(train, tau: lhs, muscle: muscle)
        let b = error(train, tau: rhs, muscle: muscle)
        return a == b ? abs(lhs - result.tauHours) < abs(rhs - result.tauHours) : a < b
      }!
      let baseline = error(holdout, tau: RecoveryParameters.tauHours, muscle: muscle)
      let current = error(holdout, tau: result.tauHours, muscle: muscle)
      let candidate = error(holdout, tau: tau, muscle: muscle)
      result.evaluatedAt = date
      result.trainingCount = train.count
      result.holdoutCount = holdout.count
      result.baselineError = baseline
      result.candidateError = candidate
      // Do not trade more false ready calls on clear performance drops for a lower mean error.
      func falseReady(_ hours: Double) -> Int {
        holdout.filter {
          $0.observedPerformance <= clearDecline
            && RecoveryParameters.state(score: prediction($0, tau: hours, muscle: muscle)) == .ready
        }.count
      }
      if candidate <= min(baseline, current) * 0.95 && candidate + 1 < min(baseline, current),
        falseReady(tau) <= min(falseReady(RecoveryParameters.tauHours), falseReady(result.tauHours))
      {
        result.tauHours = tau
        result.isAdopted = true
      }
      result.dependencies = RecoveryEvidence.dependencies(
        prefix.flatMap {
          $0.dependencies + $0.priorLoads.flatMap(\.dependencies)
        })
    }
    return result
  }

  static func prediction(_ observation: Observation, tau: Double, muscle: MuscleID) -> Double {
    let load = observation.priorLoads.reduce(0.0) {
      $0 + ($1.load[muscle] ?? 0)
        * exp(-observation.date.timeIntervalSince($1.endedAt) / 3600 / tau)
    }
    return RecoveryParameters.score(residualLoad: load)
  }
  private static func error(_ observations: [Observation], tau: Double, muscle: MuscleID) -> Double
  {
    observations.reduce(0) {
      $0 + pow(prediction($1, tau: tau, muscle: muscle) - $1.observedPerformance, 2)
    } / Double(observations.count)
  }

  static let clearDecline = 90.0

  static func observations(
    input: AnalysisInput, sessions: [RecoveryLoadSession],
    mapping: ExerciseMuscleMap, resetAt: Date?, unallocated: [RecoveryLoadSession] = []
  ) -> [MuscleID: [Observation]] {
    struct Performance {
      var endedAt: Date
      var repetitions: Double
      var dependencies: [SourceDependency]
    }
    var history: [String: [Performance]] = [:]
    var result: [MuscleID: [Observation]] = [:]
    let byID = mapping.byID
    let validIDs = Set(sessions.map(\.workoutID))
    for workout in input.workouts.sorted(by: {
      $0.startedAt == $1.startedAt
        ? $0.id.uuidString < $1.id.uuidString : $0.startedAt < $1.startedAt
    }) {
      guard
        !unallocated.contains(where: {
          $0.endedAt <= (workout.endedAt ?? workout.startedAt)
            && workout.startedAt.timeIntervalSince($0.endedAt) <= 28 * 86_400
        }), validIDs.contains(workout.id), let end = workout.endedAt,
        end <= input.asOf, end >= workout.startedAt,
        resetAt.map({ workout.startedAt > $0 }) ?? true,
        workout.exercises.allSatisfy({ exercise in
          exercise.sets.allSatisfy { !$0.isCompleted || $0.role == .warmup }
            || byID[exercise.sourceExerciseID]?.status == .mapped
        })
      else { continue }
      let checks = input.checkIns.filter { $0.updatedAt <= workout.startedAt }.sorted {
        $0.updatedAt == $1.updatedAt
          ? $0.id.uuidString < $1.id.uuidString : $0.updatedAt < $1.updatedAt
      }
      let feeling = checks.last {
        $0.feeling != nil && workout.startedAt.timeIntervalSince($0.updatedAt) <= 86_400
      }
      let responses = checks.flatMap(\.muscleFeedback).filter { $0.recordedAt <= workout.startedAt }
        .sorted {
          $0.recordedAt == $1.recordedAt
            ? $0.id.uuidString < $1.id.uuidString : $0.recordedAt < $1.recordedAt
        }
      let prior = sessions.filter { session in
        session.endedAt < workout.startedAt
          && workout.startedAt.timeIntervalSince(session.endedAt) <= 28 * 86_400
          && (resetAt.map { session.endedAt > $0 } ?? true)
      }
      let strength = workout.exercises.filter {
        $0.trackingMode == TrackingMode.strength.rawValue
          && byID[$0.sourceExerciseID]?.isResistance == true
      }
      let volume = strength.flatMap(\.sets).filter { $0.isCompleted && $0.role == .working }
        .reduce(0.0) { $0 + $1.weightKilograms * Double($1.repetitions) }
      var candidates: [MuscleID: [Observation]] = [:]
      // When the same lift appears twice, the snapshot has no exercise order. Do not
      // choose a supposed first set by UUID or treat those repeats as independent days.
      let grouped = Dictionary(grouping: strength, by: \.sourceExerciseID)
      for id in grouped.keys.sorted() {
        guard let exercises = grouped[id], exercises.count == 1, let exercise = exercises.first,
          let entry = byID[id]
        else { continue }
        let sets = exercise.sets.filter { $0.isCompleted && $0.role != .warmup }
        guard let set = sets.min(by: { $0.orderIndex < $1.orderIndex }),
          sets.filter({ $0.orderIndex == set.orderIndex }).count == 1,
          set.role == .working, let rir = set.rir, (0...4).contains(rir),
          set.weightKilograms > 0, RecoveryCalculator.valid(set, mode: exercise.trackingMode)
        else { continue }
        let feedback = responses.filter { entry.primary.contains($0.muscleID) }
        var evidence = [workout.id, exercise.id, set.id]
        var restricted = false
        for muscle in entry.primary + entry.secondary {
          let records = responses.filter { $0.muscleID == muscle }
          let pain = records.last { $0.hasPain != nil }
          let limit = records.last { $0.hasMovementLimitation != nil }
          evidence += [pain?.id, limit?.id].compactMap { $0 }
          if pain?.hasPain == true || limit?.hasMovementLimitation == true { restricted = true }
        }
        guard !restricted else { continue }
        // The catalog ID fixes nominal equipment. Exact load, row and recorded RIR avoid
        // estimating another repetition maximum or treating an imputed effort as a label.
        let key = "\(id)|\(exercise.trackingMode)|\(set.orderIndex)|\(rir)|\(set.weightKilograms)"
        let previous = (history[key] ?? []).filter { $0.endedAt < workout.startedAt }.suffix(3)
        let deps = evidence.map { SourceDependency(kind: .manualRecord, id: $0.uuidString) }
        history[key, default: []].append(
          .init(endedAt: end, repetitions: Double(set.repetitions), dependencies: deps))
        guard previous.count == 3 else { continue }
        let reference = previous.map(\.repetitions).sorted()[1]
        let performance = min(100, 100 * Double(set.repetitions) / reference)
        for muscle in entry.primary where prior.contains(where: { $0.load[muscle] != nil }) {
          let soreness = feedback.last {
            $0.muscleID == muscle && $0.soreness != nil
              && workout.startedAt.timeIntervalSince($0.recordedAt) <= 86_400
          }
          candidates[muscle, default: []].append(
            .init(
              workoutID: workout.id, date: workout.startedAt, observedPerformance: performance,
              priorLoads: prior,
              dependencies: RecoveryEvidence.dependencies(deps + previous.flatMap(\.dependencies)),
              sessionVolumeKilograms: volume, soreness: soreness?.soreness,
              feeling: feeling?.feeling))
        }
      }
      // Multiple sets from one workout are one paired observation, not six samples.
      for muscle in MuscleID.allCases {
        guard let values = candidates[muscle], var combined = values.first else { continue }
        combined.observedPerformance =
          values.map(\.observedPerformance).reduce(0, +) / Double(values.count)
        combined.dependencies = RecoveryEvidence.dependencies(values.flatMap(\.dependencies))
        result[muscle, default: []].append(combined)
      }
    }
    return result
  }
}

/// Only a reset boundary is saved. It contains no derived score or health import.
final class RecoveryCalibrationControl {
  private let defaults: UserDefaults
  private let key = "recovery.calibration.v0.resetAfter"
  init(defaults: UserDefaults = .standard) { self.defaults = defaults }
  var resetAt: Date? {
    guard let seconds = defaults.object(forKey: key) as? Double, seconds.isFinite else {
      return nil
    }
    return Date(timeIntervalSince1970: seconds)
  }
  func reset(at date: Date) { defaults.set(date.timeIntervalSince1970, forKey: key) }
  /// Call when deleting all local records. There is no health-dependent derived cache.
  func clear() { defaults.removeObject(forKey: key) }
}

/// Production adapter reads the latest reset setting, then recomputes a pure result.
struct RecoveryService: RecoveryCalculating {
  let mapping: ExerciseMuscleMap
  let calibration: RecoveryCalibrationControl
  init(bundle: Bundle = .main, calibration: RecoveryCalibrationControl = .init()) throws {
    self.mapping = try .load(bundle: bundle)
    self.calibration = calibration
  }
  func calculate(_ input: AnalysisInput) throws -> RecoveryResult {
    try RecoveryCalculator(mapping: mapping, calibrationResetAt: calibration.resetAt).calculate(
      input)
  }
}
