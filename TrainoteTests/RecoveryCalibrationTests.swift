import XCTest

@testable import Trainote

final class RecoveryCalibrationTests: XCTestCase {
  let start = Date(timeIntervalSince1970: 1_785_801_600)
  func observations(count: Int, targetTau: Double) -> [RecoveryCalibration.Observation] {
    (0..<count).map { index in
      let date = start.addingTimeInterval(Double(index) * 8 * 86_400)
      let load = RecoveryLoadSession(
        workoutID: UUID(), endedAt: date.addingTimeInterval(-36 * 3600),
        load: [.chest: 8], quality: [],
        dependencies: [.init(kind: .manualRecord, id: "load-\(index)")])
      var value = RecoveryCalibration.Observation(
        workoutID: UUID(), date: date,
        observedPerformance: 0, priorLoads: [load],
        dependencies: [.init(kind: .manualRecord, id: "pair-\(index)")])
      value.observedPerformance = RecoveryCalibration.prediction(
        value, tau: targetTau, muscle: .chest)
      return value
    }
  }
  func testSixTrainingAndFourDistinctTemporalHoldoutSamplesAreRequired() {
    let rows = observations(count: 10, targetTau: 24)
    let insufficient = RecoveryCalibration.fit(
      Array(rows.prefix(9)), muscle: .chest, asOf: rows.last!.date)
    XCTAssertFalse(insufficient.isAdopted)
    let candidate = RecoveryCalibration.fit(rows, muscle: .chest, asOf: rows.last!.date)
    XCTAssertTrue(candidate.isAdopted)
    XCTAssertEqual(candidate.trainingCount, 6)
    XCTAssertEqual(candidate.holdoutCount, 4)
    XCTAssertEqual(candidate.tauHours, 32.4, accuracy: 0.0001)
    XCTAssertLessThan(candidate.candidateError!, candidate.baselineError!)
    XCTAssertTrue(candidate.dependencies.contains { $0.id == "load-0" })
  }
  func testFitImprovementWithoutHoldoutImprovementIsRejected() {
    var rows = observations(count: 10, targetTau: 24)
    for index in 6..<10 {
      rows[index].observedPerformance = RecoveryCalibration.prediction(
        rows[index], tau: 72, muscle: .chest)
    }
    let result = RecoveryCalibration.fit(rows, muscle: .chest, asOf: rows.last!.date)
    XCTAssertFalse(result.isAdopted)
    XCTAssertEqual(result.tauHours, 36)
  }
  func testNoWeeklyRepeatAndBoundedTenPercentSteps() {
    var rows = observations(count: 40, targetTau: 24)
    let first = RecoveryCalibration.fit(Array(rows.prefix(10)), muscle: .chest, asOf: rows[9].date)
    rows[10].date = rows[9].date.addingTimeInterval(86_400)
    let tomorrow = RecoveryCalibration.fit(
      Array(rows.prefix(11)), muscle: .chest, asOf: rows[10].date)
    XCTAssertEqual(first.tauHours, tomorrow.tauHours)
    let longTerm = RecoveryCalibration.fit(rows, muscle: .chest, asOf: rows.last!.date)
    XCTAssertGreaterThanOrEqual(longTerm.tauHours, 24)
    XCTAssertLessThanOrEqual(longTerm.tauHours, 72)
    XCTAssertGreaterThanOrEqual(longTerm.tauHours, first.tauHours * pow(0.9, 30))
  }
  func testEqualDatesCannotPretendToBeIndependentTimeHoldout() {
    var rows = observations(count: 10, targetTau: 24)
    for index in rows.indices { rows[index].date = start }
    XCTAssertFalse(RecoveryCalibration.fit(rows, muscle: .chest, asOf: start).isAdopted)
  }
  func testResetAndChangedExerciseOrRIRCannotReuseLearnedState() throws {
    let helper = RecoveryCalculatorTests()
    var input = helper.input()
    input.workouts = (0..<15).map { index in
      var workout = helper.workout(hoursAgo: Double(15 - index) * 48, rir: 2)
      workout.exercises[0].sets[0].orderIndex = 0
      return workout
    }
    input.checkIns = input.workouts.map { workout in
      let date = workout.startedAt.addingTimeInterval(-600)
      return .init(
        id: UUID(), localDate: AnalysisFingerprint.localDate(date, timeZone: .gmt),
        timeZoneIdentifier: "GMT", feeling: .normal,
        muscleFeedback: [
          .init(
            id: UUID(), muscleID: .chest, soreness: SorenessLevel.none,
            hasPain: false, hasMovementLimitation: false, recordedAt: date)
        ], updatedAt: date)
    }
    let calc = try helper.calculator()
    let sessions = calc.extract(input).sessions
    let observations = RecoveryCalibration.observations(
      input: input, sessions: sessions, mapping: calc.mapping, resetAt: nil)
    XCTAssertEqual(observations[.chest]?.count, 12)
    let reset = RecoveryCalibration.observations(
      input: input, sessions: sessions, mapping: calc.mapping, resetAt: input.asOf)
    XCTAssertTrue(reset.isEmpty)
    for index in input.workouts.indices { input.workouts[index].exercises[0].sets[0].rir = nil }
    let noEffort = RecoveryCalibration.observations(
      input: input, sessions: sessions, mapping: calc.mapping, resetAt: nil)
    XCTAssertTrue(noEffort.isEmpty)
    let defaults = UserDefaults(suiteName: "recovery-tests-\(UUID())")!
    let control = RecoveryCalibrationControl(defaults: defaults)
    control.reset(at: input.asOf)
    XCTAssertEqual(control.resetAt, input.asOf)
    control.clear()
    XCTAssertNil(control.resetAt)
  }

  func testEqualRepetitionProtocolsAndEffortDirectionImmediatelyAndAt24And48Hours() throws {
    let helper = RecoveryCalculatorTests()
    let c = try helper.calculator()
    func protocolLoads(_ sets: Int, reps: Int, rir: Int, legacy: Bool = false)
      -> [RecoveryLoadSession]
    {
      var workout = helper.workout(count: sets, rir: rir)
      for index in workout.exercises[0].sets.indices {
        workout.exercises[0].sets[index].repetitions = reps
      }
      return c.extract(helper.input([workout]), model: legacy ? .legacy : .repetitionIntensity)
        .sessions
    }
    let oldFailure = protocolLoads(3, reps: 10, rir: 0, legacy: true)
    let oldNonFailure = protocolLoads(6, reps: 5, rir: 5, legacy: true)
    XCTAssertLessThan(
      try XCTUnwrap(oldFailure.first?.load[.chest]),
      try XCTUnwrap(oldNonFailure.first?.load[.chest]))
    for model in [RecoveryComparison.Model.repetitionIntensity, .fitnessFatigue, .fastSlow] {
      var lastReadiness = -1.0
      for hours in [0, 24, 48] {
        let date = helper.now.addingTimeInterval(Double(hours) * 3600)
        func readiness(_ sets: Int, _ reps: Int, _ rir: Int) throws -> Double {
          try XCTUnwrap(
            RecoveryComparison.prediction(
              model, at: date, muscle: .chest, sessions: protocolLoads(sets, reps: reps, rir: rir)))
        }
        let failure = try readiness(3, 10, 0)
        let nonFailure = try readiness(6, 5, 5)
        XCTAssertLessThan(failure, nonFailure)
        XCTAssertGreaterThan(failure, lastReadiness)
        lastReadiness = failure
        XCTAssertLessThan(try readiness(3, 8, 0), try readiness(3, 8, 1))
        XCTAssertLessThan(try readiness(3, 8, 1), try readiness(3, 8, 3))
        print("S4 synthetic \(model.rawValue) t=\(hours) 3x10=\(failure) 6x5=\(nonFailure)")
      }
    }
    XCTAssertNil(
      RecoveryComparison.prediction(.elapsed, at: helper.now, muscle: .chest, sessions: []))
  }

  func testFirstWorkingSetOnlyAndFeedbackIsOptionalButPriorPainExcludesPairs() throws {
    let helper = RecoveryCalculatorTests()
    let c = try helper.calculator()
    var value = helper.input(
      (0..<5).map { helper.workout(hoursAgo: Double(5 - $0) * 48, count: 2, rir: 1) })
    value.workouts[3].exercises[0].sets[0].repetitions = 6
    value.workouts[3].exercises[0].sets[1].repetitions = 20
    value.workouts[4].exercises[0].sets[0].rir = nil
    func pairs() -> [RecoveryCalibration.Observation] {
      RecoveryCalibration.observations(
        input: value, sessions: c.extract(value).sessions,
        mapping: c.mapping, resetAt: nil)[.chest] ?? []
    }
    XCTAssertEqual(pairs().count, 1)
    XCTAssertEqual(pairs().first?.observedPerformance, 75)
    XCTAssertEqual(pairs().first?.sessionVolumeKilograms, 1560)
    XCTAssertNil(pairs().first?.feeling)
    XCTAssertNil(pairs().first?.soreness)
    let painDate = value.workouts[2].startedAt.addingTimeInterval(-600)
    value.checkIns = [
      .init(
        id: UUID(), localDate: AnalysisFingerprint.localDate(painDate, timeZone: .gmt),
        timeZoneIdentifier: "GMT",
        muscleFeedback: [
          .init(id: UUID(), muscleID: .shoulders, hasPain: true, recordedAt: painDate)
        ],
        updatedAt: painDate)
    ]
    XCTAssertTrue(pairs().isEmpty)
    value.checkIns.removeAll()
    value.workouts[3].exercises[0].sets[0].weightKilograms = 62
    XCTAssertTrue(pairs().isEmpty)
    value.workouts[3].exercises[0].sets[0].weightKilograms = 60
    value.workouts[3].exercises[0].sets[0].orderIndex = 1
    XCTAssertTrue(pairs().isEmpty)
  }

  func testComparisonUsesOneFixedForwardHoldoutAndDoesNotPoolPeoplesHistories() throws {
    let helper = RecoveryCalculatorTests()
    let c = try helper.calculator()
    let workouts = (0..<16).map { helper.workout(hoursAgo: Double(16 - $0) * 48, count: 4, rir: 2) }
    let cutoff = workouts[12].startedAt
    var first = helper.input(workouts)
    first.workouts[13].exercises[0].sets[0].repetitions = 6
    first.workouts[15].exercises[0].sets[0].rir = nil
    let second = helper.input([helper.workout(hoursAgo: 30, rir: 2)])
    let legacy = try ExerciseMuscleMap.load(revision: .baseline)
    let summary = RecoveryComparison.evaluate(
      people: [first, second], mapping: c.mapping, legacyMapping: legacy, muscle: .chest,
      testingFrom: cutoff)
    XCTAssertEqual(summary.participants, 2)
    XCTAssertEqual(summary.participantsWithPairs, 1)
    XCTAssertEqual(summary.eligibleSessions, 5)
    XCTAssertEqual(summary.pairedSessions, 3)
    XCTAssertEqual(summary.uncoveredFraction, 0.4)
    XCTAssertEqual(summary.outcomes.count, 3)
    for model in RecoveryComparison.Model.allCases {
      let metrics = try XCTUnwrap(summary.metrics[model])
      XCTAssertEqual(metrics.count, 3)
      XCTAssertEqual(metrics.declines, 1)
      XCTAssertNotNil(metrics.falseReadyRate)
      print(
        "S4 synthetic holdout \(model.rawValue) MAE=\(try XCTUnwrap(metrics.meanAbsoluteError)) falseReady=\(metrics.falseReady)/\(metrics.declines)"
      )
    }
    XCTAssertFalse(summary.improvesBothControls(.repetitionIntensity))
    let noData = RecoveryComparison.evaluate(
      people: [], mapping: c.mapping, legacyMapping: legacy, muscle: .chest, testingFrom: cutoff)
    XCTAssertNil(noData.uncoveredFraction)
    XCTAssertFalse(noData.improvesBothControls(.fastSlow))
    XCTAssertFalse(noData.improvesBothControls(.fitnessFatigue))
  }

  func testCandidateIntensityUsesEarlierLoadsOnlyAndDoesNotSwitchTheProductionCurve() throws {
    let helper = RecoveryCalculatorTests()
    let c = try helper.calculator()
    let prior = helper.workout(hoursAgo: 48)
    var heavier = helper.workout(hoursAgo: 24)
    heavier.exercises[0].sets[0].weightKilograms = 75
    var future = helper.workout()
    future.exercises[0].sets[0].weightKilograms = 150
    let input = helper.input([future, prior, heavier])
    let loads = c.extract(input, model: .repetitionIntensity).sessions
    XCTAssertEqual(loads[1].load[.chest], 1.25)
    XCTAssertEqual(loads[2].load[.chest], 1.5)
    XCTAssertEqual(c.extract(input).sessions[1].load[.chest], 1.0)
    XCTAssertEqual(c.extract(input).sessions[2].load[.chest], 1.0)
  }

  func testCalibrationRejectsLowerErrorWhenADeclineWouldBeCalledReady() throws {
    var rows = observations(count: 10, targetTau: 24)
    rows[9].priorLoads[0].load[.chest] = 4.5
    rows[9].observedPerformance = 85
    let fit = RecoveryCalibration.fit(rows, muscle: .chest, asOf: rows[9].date)
    XCTAssertLessThan(try XCTUnwrap(fit.candidateError), try XCTUnwrap(fit.baselineError))
    XCTAssertFalse(fit.isAdopted)
    XCTAssertEqual(fit.tauHours, RecoveryParameters.tauHours)
  }

  func testFormerlyUnmappedExerciseIsNotInventedForTheLegacyControl() throws {
    let helper = RecoveryCalculatorTests()
    let c = try helper.calculator()
    let legacy = try ExerciseMuscleMap.load(revision: .baseline)
    let old = legacy.byID
    let exercise = try XCTUnwrap(
      c.mapping.entries.first {
        $0.isResistance && $0.primary.contains(.chest)
          && old[$0.exerciseID]?.status == .pendingReview
      })
    let workouts = (0..<6).map {
      helper.workout(id: exercise.exerciseID, hoursAgo: Double(6 - $0) * 48, rir: 2)
    }
    let summary = RecoveryComparison.evaluate(
      people: [helper.input(workouts)], mapping: c.mapping, legacyMapping: legacy,
      muscle: .chest, testingFrom: workouts[3].startedAt)
    XCTAssertEqual(summary.eligibleSessions, 3)
    XCTAssertEqual(summary.pairedSessions, 0)
    XCTAssertEqual(summary.participantsWithPairs, 0)
    XCTAssertEqual(summary.uncoveredFraction, 1)
  }
}
