import Foundation

struct RecoveryCalculator: RecoveryCalculating {
  let mapping: ExerciseMuscleMap
  var calibrationResetAt: Date? = nil

  func calculate(_ input: AnalysisInput) throws -> RecoveryResult {
    guard input.schemaVersion == AnalysisContract.schemaVersion,
      input.asOf.timeIntervalSince1970.isFinite,
      let timeZone = TimeZone(identifier: input.calendarTimeZone),
      Set(input.workouts.map(\.id)).count == input.workouts.count,
      Set(mapping.entries.map(\.exerciseID)).count == mapping.entries.count,
      Set(input.workouts.flatMap(\.exercises).map(\.id)).count
        == input.workouts.flatMap(\.exercises).count,
      Set(input.workouts.flatMap(\.exercises).flatMap(\.sets).map(\.id)).count
        == input.workouts.flatMap(\.exercises).flatMap(\.sets).count
    else { throw AnalysisFailure.invalidInput }
    let extraction = extract(input)
    let recentStart = input.asOf.addingTimeInterval(
      -Double(RecoveryParameters.historyDays) * 86_400)
    let window = AnalysisWindow(start: recentStart, end: input.asOf)
    let recent = extraction.sessions.filter { $0.endedAt >= recentStart }
    let gaps = extraction.gaps.filter { $0.endedAt >= recentStart }
    let feedback = RecoveryFeedback(input: input)
    let calibrations = RecoveryCalibration.evaluate(
      input: input, sessions: extraction.sessions, mapping: mapping, resetAt: calibrationResetAt,
      unallocated: extraction.gaps)
    var facts = feedback.facts
    let gapDependencies = RecoveryEvidence.dependencies(gaps.flatMap(\.dependencies))
    let gapQuality =
      gaps.isEmpty
      ? [] : RecoveryEvidence.quality([.partial, .unknownExercise] + gaps.flatMap(\.quality))
    let gapSources = RecoveryEvidence.sortedSources([.manual] + gaps.flatMap(\.sources))
    facts.append(
      .init(
        id: "recovery.unallocatedRecords", metric: "recovery.unallocatedRecords",
        value: Double(Set(gaps.map(\.workoutID)).count), unit: .count, window: window,
        sources: gapSources, dependencies: gapDependencies, quality: gapQuality))
    var muscles: [MuscleRecovery] = []
    for muscle in MuscleID.allCases {
      let sessions = recent.filter { $0.load[muscle] != nil }
      let dependencies = RecoveryEvidence.dependencies(
        sessions.flatMap(\.dependencies) + gapDependencies)
      let calibration = calibrations[muscle]
      let tau = calibration?.tauHours ?? RecoveryParameters.tauHours
      let residual = sessions.reduce(0.0) {
        $0 + ($1.load[muscle] ?? 0) * exp(-input.asOf.timeIntervalSince($1.endedAt) / 3600 / tau)
      }
      // Unallocated activity is a coverage gap, not evidence that every known set vanished.
      let score = sessions.isEmpty ? nil : RecoveryParameters.score(residualLoad: residual)
      var quality = RecoveryEvidence.quality(
        [.estimated] + sessions.flatMap(\.quality) + gapQuality
          + (sessions.contains { $0.effortEstimatedFor.contains(muscle) } ? [.unknownRIR] : [])
          + (sessions.isEmpty ? [.insufficientHistory] : []))
      if score == nil { quality = RecoveryEvidence.quality(quality + [.missing]) }
      let prefix = "recovery.\(muscle.rawValue)"
      let tauFact = MetricFact(
        id: "\(prefix).tau", metric: "recovery.tau", value: tau * 3600, unit: .seconds,
        window: .init(start: calibration?.windowStart ?? recentStart, end: input.asOf),
        sources: RecoveryEvidence.sortedSources(
          (calibration?.sources ?? [.manual])
            + [.init(kind: .calculation, identifier: RecoveryParameters.version)]),
        dependencies: calibration?.dependencies ?? [], quality: [.estimated])
      facts.append(tauFact)
      facts.append(
        .init(
          id: "\(prefix).load", metric: "recovery.residualLoad",
          value: sessions.isEmpty ? nil : residual,
          unit: .count, window: window, sources: gapSources,
          dependencies: RecoveryEvidence.dependencies(
            dependencies + [.init(kind: .metricFact, id: tauFact.id)]),
          quality: quality))
      facts.append(
        .init(
          id: "\(prefix).score", metric: "recovery.readiness", value: score, unit: .score,
          window: window, sources: gapSources,
          dependencies: [.init(kind: .metricFact, id: "\(prefix).load")], quality: quality))
      if let last = sessions.last {
        facts.append(
          .init(
            id: "\(prefix).lastLoad", metric: "recovery.lastSessionLoad", value: last.load[muscle],
            unit: .count, window: .init(start: last.endedAt, end: last.endedAt),
            sources: [.manual], dependencies: last.dependencies, quality: last.quality))
      }
      var influences: [RecoveryInfluence] = [
        .init(
          code: score == nil ? "insufficientRecords" : "recordedLoad",
          factIDs: ["\(prefix).score", "\(prefix).load"])
      ]
      if quality.contains(.unknownRIR) {
        let usedHistory = sessions.contains { $0.historicalEffortFor.contains(muscle) }
        influences.append(
          .init(
            code: usedHistory ? "historicalRIR" : "unknownRIRPrior",
            factIDs: ["\(prefix).load"]))
      }
      if quality.contains(.unknownSetRole) {
        influences.append(.init(code: "historicalRolePrior", factIDs: ["\(prefix).load"]))
      }
      if !gaps.isEmpty {
        influences.append(
          .init(code: "unallocatedExercise", factIDs: ["recovery.unallocatedRecords"]))
      }
      if calibration?.isAdopted == true {
        influences.append(
          .init(
            code: "calibratedCandidate", factIDs: [tauFact.id],
            dependencies: calibration?.dependencies ?? []))
      }
      let local = feedback.muscles[muscle]
      var state = RecoveryParameters.state(score: score)
      if local?.soreness == .significant {
        influences.append(.init(code: "significantSoreness", factIDs: local?.sorenessFactIDs ?? []))
        if state == .ready { state = .moderate }
      } else if local?.soreness == .mild {
        influences.append(.init(code: "mildSoreness", factIDs: local?.sorenessFactIDs ?? []))
      }
      let pain = local?.hasPain == true
      let limited = local?.hasMovementLimitation == true
      if pain || limited {
        state = .limited
        influences.append(.init(code: "excludeTraining", factIDs: local?.constraintFactIDs ?? []))
      }
      muscles.append(
        .init(
          muscleID: muscle, score: score, state: state, hasPain: pain,
          hasMovementLimitation: limited,
          lastTrainedAt: sessions.last?.endedAt, influences: influences,
          coverage: [
            .init(
              field: "recovery.\(muscle.rawValue)",
              observedDays: Set(
                sessions.map { AnalysisFingerprint.localDate($0.endedAt, timeZone: timeZone) }
              ).count,
              expectedDays: RecoveryParameters.historyDays, quality: quality)
          ]))
    }
    // Child scores are computed from their own sets. Parent scores above already count
    // each participating set once, regardless of how many children were recruited.
    for region in MuscleRegionID.allCases {
      let sessions = recent.filter { $0.regionLoad[region] != nil }
      guard !sessions.isEmpty else { continue }
      let tau = region.parent.flatMap { calibrations[$0]?.tauHours } ?? RecoveryParameters.tauHours
      let residual = sessions.reduce(0.0) {
        $0 + ($1.regionLoad[region] ?? 0)
          * exp(-input.asOf.timeIntervalSince($1.endedAt) / 3600 / tau)
      }
      var dependencies = sessions.flatMap(\.dependencies) + gapDependencies
      if let parent = region.parent {
        dependencies.append(.init(kind: .metricFact, id: "recovery.\(parent.rawValue).tau"))
      }
      facts.append(
        .init(
          id: "recovery.region.\(region.rawValue).score", metric: "recovery.regionReadiness",
          value: RecoveryParameters.score(residualLoad: residual), unit: .score, window: window,
          sources: gapSources, dependencies: RecoveryEvidence.dependencies(dependencies),
          quality: RecoveryEvidence.quality([.estimated] + sessions.flatMap(\.quality) + gapQuality)
        ))
    }
    for (region, events) in extraction.participation {
      let recentEvents = events.filter { $0.endedAt >= recentStart }
      guard !recentEvents.isEmpty else { continue }
      facts.append(
        .init(
          id: "recovery.region.\(region.rawValue).activity", metric: "recovery.regionActivity",
          value: Double(Set(recentEvents.map(\.workoutID)).count), unit: .count, window: window,
          sources: RecoveryEvidence.sortedSources(recentEvents.flatMap(\.sources)),
          dependencies: RecoveryEvidence.dependencies(recentEvents.flatMap(\.dependencies)),
          quality: [.partial]))
    }
    let systemic = RecoverySystemic.calculate(input, feedback: feedback)
    facts += systemic.facts.filter { fact in !facts.contains(where: { $0.id == fact.id }) }
    return .init(
      inputFingerprint: input.inputFingerprint, asOf: input.asOf, muscles: muscles,
      systemicState: systemic.state, systemicFactIDs: systemic.facts.map(\.id),
      facts: facts.sorted { $0.id < $1.id },
      calculationVersion: "\(RecoveryParameters.version)+\(mapping.version)"
        + (calibrationResetAt.map { "+reset-\($0.timeIntervalSince1970)" } ?? ""))
  }

  struct Extraction {
    var sessions: [RecoveryLoadSession] = []
    var gaps: [RecoveryLoadSession] = []
    var participation: [MuscleRegionID: [RecoveryLoadSession]] = [:]

    mutating func recordActivity(_ entry: ExerciseMuscleMap.Entry, event: RecoveryLoadSession) {
      for region in entry.primaryRegions + entry.secondaryRegions {
        participation[region, default: []].append(event)
      }
    }

    /// Calendar-week volume has no RIR multiplier or time decay.
    func volume(in window: AnalysisWindow) -> [MuscleID: Double] {
      var counts: [MuscleID: Double] = [:]
      for session in sessions where window.contains(session.endedAt) {
        for (muscle, sets) in session.volume { counts[muscle, default: 0] += sets }
      }
      return counts
    }
  }

  enum LoadModel { case legacy, current, repetitionIntensity }
  func extract(_ input: AnalysisInput, model: LoadModel = .current) -> Extraction {
    var result = Extraction()
    var history = RecoveryEffortHistory()
    let byID = mapping.byID
    for workout in input.workouts.sorted(by: {
      let a = $0.endedAt ?? $0.startedAt
      let b = $1.endedAt ?? $1.startedAt
      return a == b ? $0.id.uuidString < $1.id.uuidString : a < b
    }) where workout.isCompleted {
      let end = workout.endedAt ?? workout.startedAt
      guard end.timeIntervalSince1970.isFinite, workout.startedAt.timeIntervalSince1970.isFinite,
        end >= workout.startedAt, end <= input.asOf
      else { continue }
      var session = RecoveryLoadSession(
        workoutID: workout.id, endedAt: end, load: [:],
        quality: workout.endedAt == nil ? [.estimated] : [],
        dependencies: [.init(kind: .manualRecord, id: workout.id.uuidString)])
      // A completed workout containing invalid completed sets is not a valid completed training.
      let invalid = workout.exercises.contains { exercise in
        exercise.sets.contains { $0.isCompleted && !Self.valid($0, mode: exercise.trackingMode) }
          && exercise.trackingMode != TrackingMode.cardio.rawValue
      }
      if invalid {
        result.gaps.append(session)
        continue
      }
      for exercise in workout.exercises.sorted(by: { $0.id.uuidString < $1.id.uuidString }) {
        let sets = exercise.sets.filter { $0.isCompleted && $0.role != .warmup }
          .sorted { $0.id.uuidString < $1.id.uuidString }
        let cardio = exercise.trackingMode == TrackingMode.cardio.rawValue
        guard cardio ? exercise.cardioDurationSeconds > 0 : !sets.isEmpty else { continue }
        let deps = [workout.id, exercise.id] + sets.map(\.id)
        let event = RecoveryLoadSession(
          workoutID: workout.id, endedAt: end, load: [:], quality: [.partial],
          dependencies: deps.map { .init(kind: .manualRecord, id: $0.uuidString) })
        guard let entry = byID[exercise.sourceExerciseID], entry.status == .mapped else {
          if !cardio { result.gaps.append(event) }
          continue
        }
        guard entry.isResistance,
          [TrackingMode.strength.rawValue, TrackingMode.repetitions.rawValue].contains(
            exercise.trackingMode)
        else {
          result.recordActivity(entry, event: event)
          continue
        }
        session.dependencies += event.dependencies
        let weights = entry.weights
        let regions = entry.regionWeights
        for set in sets {
          let estimate = history.estimate(set, exercise: exercise, before: workout.startedAt)
          var effort = RecoveryParameters.effort(rir: model == .legacy ? set.rir : estimate.rir)
          if model == .repetitionIntensity {
            // Candidate only. Normalize to an eight-rep set and bound outliers.
            effort *= Double(min(24, set.repetitions)) / 8
            effort *= history.relativeWeight(set, exercise: exercise, before: workout.startedAt)
          }
          for (muscle, weight) in weights {
            session.volume[muscle, default: 0] += weight
            session.load[muscle, default: 0] += weight * effort
          }
          for (region, weight) in regions {
            session.regionLoad[region, default: 0] += weight * effort
          }
          if set.rir == nil {
            session.effortEstimatedFor.formUnion(weights.keys)
            if model != .legacy, !estimate.sourceSetIDs.isEmpty {
              session.historicalEffortFor.formUnion(weights.keys)
              session.dependencies += estimate.sourceSetIDs.map {
                .init(kind: .manualRecord, id: $0.uuidString)
              }
            }
          }
          if set.role == .unknown { session.quality.append(.unknownSetRole) }
        }
        history.record(exercise, endedAt: end)
      }
      session.dependencies = RecoveryEvidence.dependencies(session.dependencies)
      session.quality = RecoveryEvidence.quality(session.quality)
      if !session.load.isEmpty || !session.regionLoad.isEmpty { result.sessions.append(session) }
    }
    for external in input.health.externalWorkouts.sorted(by: { $0.id.uuidString < $1.id.uuidString }
    ) {
      guard external.start.timeIntervalSince1970.isFinite,
        external.end.timeIntervalSince1970.isFinite,
        external.start < external.end, external.end <= input.asOf
      else { continue }
      let event = RecoveryLoadSession(
        workoutID: external.id, endedAt: external.end, load: [:],
        quality: external.possibleDuplicateIDs.isEmpty ? [.partial] : [.partial, .sourceConflict],
        dependencies: [
          .init(kind: .healthSample, id: external.id.uuidString, healthType: .workout)
        ],
        sources: [external.source])
      let entry = external.matchedExerciseID.flatMap { byID[$0] }
      if let entry, entry.status == .mapped {
        result.recordActivity(entry, event: event)
      }
      if entry?.isResistance == true
        || external.activityCode.map(RecoveryParameters.resistanceActivityCodes.contains) == true
      {
        result.gaps.append(event)
      }
    }
    return result
  }

  static func valid(_ set: AnalysisSet, mode: String) -> Bool {
    guard set.rir.map({ (0...5).contains($0) }) != false else { return false }
    switch mode {
    case TrackingMode.strength.rawValue:
      return set.weightKilograms.isFinite && (0...10_000).contains(set.weightKilograms)
        && (1...100_000).contains(set.repetitions)
    case TrackingMode.repetitions.rawValue: return (1...100_000).contains(set.repetitions)
    case TrackingMode.duration.rawValue: return (1...604_800).contains(set.durationSeconds)
    default: return false
    }
  }
}

extension RecoveryResult {
  func bodyMapPresentation(selected: MuscleID? = nil) -> BodyMapPresentation {
    .init(
      muscles: muscles.map {
        .init(
          muscleID: $0.muscleID, score: $0.score, state: $0.state,
          isSelected: $0.muscleID == selected, hasPain: $0.hasPain,
          hasMovementLimitation: $0.hasMovementLimitation)
      }, asOf: asOf, calculationVersion: calculationVersion)
  }
}
