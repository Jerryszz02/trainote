import Foundation

/// Local evaluation only. No values, parameters or records are persisted, and no experimental
/// model can be selected by a report or a user setting.
enum RecoveryComparison {
  enum Model: String, CaseIterable {
    case legacy, elapsed, repetitionIntensity, fitnessFatigue, fastSlow
  }

  struct Metrics {
    private(set) var count = 0
    private(set) var declines = 0
    private(set) var falseReady = 0
    private var absoluteError = 0.0

    var meanAbsoluteError: Double? { count == 0 ? nil : absoluteError / Double(count) }
    var falseReadyRate: Double? { declines == 0 ? nil : Double(falseReady) / Double(declines) }

    mutating func include(prediction: Double, observed: Double) {
      count += 1
      absoluteError += abs(prediction - observed)
      if observed <= RecoveryCalibration.clearDecline {
        declines += 1
        if RecoveryParameters.state(score: prediction) == .ready { falseReady += 1 }
      }
    }
  }

  /// Secondary outcomes are kept apart from the first-set response. Overall feeling is
  /// not an independent numeric readiness label and is never converted to one.
  struct Outcomes {
    let sessionVolumeKilograms: Double?
    let soreness: SorenessLevel?
    let feeling: OverallFeeling?
  }

  struct Summary {
    var participants = 0
    var participantsWithPairs = 0
    var eligibleSessions = 0
    var pairedSessions = 0
    var outcomes: [Outcomes] = []
    var metrics: [Model: Metrics] = [:]

    var uncoveredFraction: Double? {
      guard eligibleSessions > 0 else { return nil }
      return 1 - Double(pairedSessions) / Double(eligibleSessions)
    }

    /// A necessary comparison only. This never activates a model. Sample sufficiency,
    /// independent safety cases and provenance require separate review.
    func improvesBothControls(_ model: Model) -> Bool {
      guard model != .legacy, model != .elapsed, let candidate = metrics[model],
        let error = candidate.meanAbsoluteError, let risk = candidate.falseReadyRate
      else { return false }
      return [Model.legacy, .elapsed].allSatisfy { key in
        guard let control = metrics[key], control.count == candidate.count,
          let baselineError = control.meanAbsoluteError, let baselineRisk = control.falseReadyRate
        else { return false }
        return error < baselineError && risk <= baselineRisk
      }
    }
  }

  /// The caller fixes the forward split before inspecting outcomes. Each element is a
  /// separate person. No fitted parameters, labels or performance references are pooled.
  static func evaluate(
    people: [AnalysisInput], mapping: ExerciseMuscleMap, legacyMapping: ExerciseMuscleMap,
    muscle: MuscleID, testingFrom cutoff: Date
  ) -> Summary {
    var summary = Summary()
    let calculator = RecoveryCalculator(mapping: mapping)
    let reference = RecoveryCalculator(mapping: legacyMapping)
    let byID = mapping.byID
    for input in people {
      summary.participants += 1
      let sessions = input.workouts.filter { workout in
        workout.isCompleted && workout.startedAt >= cutoff
          && (workout.endedAt ?? workout.startedAt) <= input.asOf
          && workout.exercises.contains {
            $0.trackingMode == TrackingMode.strength.rawValue
              && byID[$0.sourceExerciseID]?.isResistance == true
              && byID[$0.sourceExerciseID]?.primary.contains(muscle) == true
              && $0.sets.contains { $0.isCompleted && $0.role != .warmup }
          }
      }
      summary.eligibleSessions += sessions.count
      let candidate = calculator.extract(input, model: .repetitionIntensity)
      let legacy = reference.extract(input, model: .legacy)
      let observations =
        RecoveryCalibration.observations(
          input: input, sessions: candidate.sessions, mapping: mapping, resetAt: nil,
          unallocated: candidate.gaps)[muscle] ?? []
      // Fix the comparison on exactly the same rows. No user's test outcome is fitted.
      let originalObservations =
        RecoveryCalibration.observations(
          input: input, sessions: legacy.sessions, mapping: legacyMapping, resetAt: nil,
          unallocated: legacy.gaps)[muscle] ?? []
      let controls = Dictionary(grouping: originalObservations, by: \.workoutID)
      let before = summary.pairedSessions
      for observation in observations where observation.date >= cutoff {
        guard let matches = controls[observation.workoutID], matches.count == 1,
          let old = matches.first, old.date == observation.date,
          old.observedPerformance == observation.observedPerformance
        else { continue }
        let predictions = Model.allCases.compactMap { model -> (Model, Double)? in
          guard
            let score = prediction(
              model, at: observation.date, muscle: muscle,
              sessions: model == .legacy ? old.priorLoads : observation.priorLoads)
          else { return nil }
          return (model, score)
        }
        guard predictions.count == Model.allCases.count else { continue }
        summary.pairedSessions += 1
        summary.outcomes.append(
          .init(
            sessionVolumeKilograms: observation.sessionVolumeKilograms,
            soreness: observation.soreness, feeling: observation.feeling))
        for (model, score) in predictions {
          summary.metrics[model, default: .init()].include(
            prediction: score, observed: observation.observedPerformance)
        }
      }
      if summary.pairedSessions > before { summary.participantsWithPairs += 1 }
    }
    return summary
  }

  static func prediction(
    _ model: Model, at date: Date, muscle: MuscleID, sessions: [RecoveryLoadSession]
  ) -> Double? {
    let loads = sessions.compactMap { session -> (hours: Double, amount: Double)? in
      let hours = date.timeIntervalSince(session.endedAt) / 3600
      guard (0...Double(RecoveryParameters.historyDays * 24)).contains(hours),
        let load = session.load[muscle], load.isFinite, load > 0
      else { return nil }
      return (hours, load)
    }
    guard let latest = loads.map(\.hours).min() else { return nil }
    func decayed(_ tau: Double) -> Double {
      loads.reduce(0) { $0 + $1.amount * exp(-$1.hours / tau) }
    }
    let residual: Double
    switch model {
    case .legacy, .repetitionIntensity: residual = decayed(RecoveryParameters.tauHours)
    case .elapsed: residual = 4 * exp(-latest / RecoveryParameters.tauHours)
    case .fitnessFatigue: residual = 1.1 * decayed(36) - 0.1 * decayed(120)
    case .fastSlow: residual = 0.65 * decayed(18) + 0.35 * decayed(60)
    }
    return RecoveryParameters.score(residualLoad: residual)
  }
}
