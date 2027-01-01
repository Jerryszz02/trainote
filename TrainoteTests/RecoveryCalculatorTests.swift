import XCTest

@testable import Trainote

final class RecoveryCalculatorTests: XCTestCase {
  let now = Date(timeIntervalSince1970: 1_790_985_600)
  func calculator() throws -> RecoveryCalculator { .init(mapping: try .load()) }
  func input(_ workouts: [AnalysisWorkout] = []) -> AnalysisInput {
    .init(
      asOf: now, calendarTimeZone: "UTC", inputFingerprint: "synthetic",
      workouts: workouts,
      health: .empty(window: .init(start: now.addingTimeInterval(-90 * 86_400), end: now)))
  }
  func workout(
    id: String = "0025", hoursAgo: Double = 0, count: Int = 1,
    rir: Int? = 3, role: SetRole = .working
  ) -> AnalysisWorkout {
    .init(
      id: UUID(), startedAt: now.addingTimeInterval(-hoursAgo * 3600 - 3600),
      endedAt: now.addingTimeInterval(-hoursAgo * 3600), isCompleted: true,
      exercises: [
        .init(
          id: UUID(), sourceExerciseID: id, trackingMode: "strength",
          sets: (0..<count).map {
            .init(
              id: UUID(), orderIndex: $0, weightKilograms: 60,
              repetitions: 8, durationSeconds: 0, isCompleted: true, rir: rir, role: role)
          })
      ])
  }
  func chest(_ result: RecoveryResult) throws -> MuscleRecovery {
    try XCTUnwrap(result.muscles.first { $0.muscleID == .chest })
  }

  func testOnlyCompletedWorkingSetsInCompletedWorkoutCount() throws {
    let valid = workout()
    var active = workout(count: 20)
    active.isCompleted = false
    var planned = workout(count: 20)
    planned.exercises[0].sets[0].isCompleted = false
    planned.exercises[0].sets = [planned.exercises[0].sets[0]]
    let warmup = workout(count: 20, role: .warmup)
    let result = try calculator().calculate(input([valid, active, planned, warmup]))
    XCTAssertEqual(try XCTUnwrap(chest(result).score), 100 * exp(-1 / 6), accuracy: 0.0001)
    XCTAssertNil(result.muscles.first { $0.muscleID == .quads }?.score)
  }
  func testEachRIRWeightAndUnknownRolePrior() throws {
    for rir in 0...5 {
      let result = try calculator().calculate(input([workout(rir: rir)]))
      XCTAssertEqual(
        try XCTUnwrap(chest(result).score), 100 * exp(-RecoveryParameters.effortWeights[rir] / 6),
        accuracy: 0.0001)
    }
    let result = try calculator().calculate(input([workout(rir: nil, role: .unknown)]))
    XCTAssertEqual(try XCTUnwrap(chest(result).score), 100 * exp(-1 / 6), accuracy: 0.0001)
    XCTAssertTrue(try chest(result).coverage[0].quality.contains(.unknownRIR))
    XCTAssertTrue(try chest(result).coverage[0].quality.contains(.unknownSetRole))
  }
  func testMissingUnsupportedModesAndExternalDurationNeverCreateScores() throws {
    for workouts in [[], [workout(id: "not-an-exercise")]] {
      let result = try calculator().calculate(input(workouts))
      XCTAssertTrue(result.muscles.allSatisfy { $0.score == nil })
    }
    var timed = workout()
    timed.exercises[0].trackingMode = "duration"
    timed.exercises[0].sets[0].durationSeconds = 60
    XCTAssertNil(try chest(calculator().calculate(input([timed]))).score)
    var external = input()
    external.health.externalWorkouts = [
      .init(
        id: UUID(), start: now.addingTimeInterval(-3600), end: now,
        activityCode: 50, source: .init(kind: .healthKit, identifier: "synthetic"),
        possibleDuplicateIDs: [])
    ]
    let result = try calculator().calculate(external)
    XCTAssertTrue(result.muscles.allSatisfy { $0.score == nil })
    XCTAssertEqual(result.facts.first { $0.id == "recovery.systemic.externalWorkout" }?.value, 3600)
  }
  func testUnallocatedExternalStrengthIsNotZeroLoadAndCarriesSourceDependencies() throws {
    var value = input([workout(hoursAgo: 48)])
    let id = UUID()
    value.health.externalWorkouts = [
      .init(
        id: id, start: now.addingTimeInterval(-3600), end: now,
        activityCode: 50, source: .init(kind: .healthKit, identifier: "synthetic.watch"),
        possibleDuplicateIDs: [])
    ]
    let result = try calculator().calculate(value)
    XCTAssertEqual(
      try chest(result).score, try chest(calculator().calculate(input(value.workouts))).score)
    XCTAssertTrue(try chest(result).coverage[0].quality.contains(.partial))
    XCTAssertNil(result.muscles.first { $0.muscleID == .quads }?.score)
    let load = try XCTUnwrap(result.facts.first { $0.id == "recovery.chest.load" })
    XCTAssertTrue(load.dependencies.contains { $0.kind == .healthSample && $0.id == id.uuidString })
    let tau = try XCTUnwrap(result.facts.first { $0.id == "recovery.chest.tau" })
    XCTAssertTrue(tau.dependencies.contains { $0.kind == .healthSample && $0.id == id.uuidString })
    value.health.externalWorkouts = []
    let rebuilt = try calculator().calculate(value)
    XCTAssertNotNil(try chest(rebuilt).score)
    XCTAssertFalse(rebuilt.facts.flatMap(\.dependencies).contains { $0.kind == .healthSample })
  }

  func testDecayIsDeterministicMonotonicAndEditDeleteRecalculate() throws {
    var value = input([workout(hoursAgo: 2, count: 5)])
    let c = try calculator()
    let before = try c.calculate(value)
    XCTAssertEqual(before, try c.calculate(value))
    value.asOf.addTimeInterval(12 * 3600)
    XCTAssertGreaterThan(
      try XCTUnwrap(chest(c.calculate(value)).score), try XCTUnwrap(chest(before).score))
    value.workouts[0].exercises[0].sets.removeLast()
    let changed = try c.calculate(value)
    XCTAssertGreaterThan(try XCTUnwrap(chest(changed).score), try XCTUnwrap(chest(before).score))
    value.workouts = []
    XCTAssertNil(try chest(c.calculate(value)).score)
  }
  func testInvalidAndFutureTrainingAreNotLoadAndMissingEndHasQuality() throws {
    var future = workout()
    future.endedAt = now.addingTimeInterval(3600)
    var reversed = workout()
    reversed.endedAt = reversed.startedAt.addingTimeInterval(-1)
    var bad = workout()
    bad.exercises[0].sets[0].weightKilograms = .nan
    for item in [future, reversed, bad] {
      XCTAssertNil(try chest(calculator().calculate(input([item]))).score)
    }
    var fallback = workout()
    fallback.endedAt = nil
    XCTAssertNotNil(try chest(calculator().calculate(input([fallback]))).score)
    XCTAssertTrue(
      try chest(calculator().calculate(input([fallback]))).coverage[0].quality.contains(.estimated))
  }
  func testFeedbackDoesNotFabricateScoreAndPainOverridesHighScoreUntilCleared() throws {
    var value = input([workout(hoursAgo: 96)])
    let response = MuscleFeedbackValue(
      id: UUID(), muscleID: .chest, soreness: .significant,
      hasPain: true, hasMovementLimitation: true, recordedAt: now.addingTimeInterval(-86_400))
    value.checkIns = [
      .init(
        id: UUID(),
        localDate: AnalysisFingerprint.localDate(now.addingTimeInterval(-86_400), timeZone: .gmt),
        timeZoneIdentifier: "GMT", muscleFeedback: [response], updatedAt: response.recordedAt)
    ]
    let result = try calculator().calculate(value)
    let muscle = try chest(result)
    XCTAssertGreaterThan(try XCTUnwrap(muscle.score), 95)
    XCTAssertEqual(muscle.state, .limited)
    XCTAssertTrue(
      result.bodyMapPresentation(selected: .chest).muscles.first { $0.muscleID == .chest }!.hasPain)
    var clear = response
    clear.id = UUID()
    clear.recordedAt = now
    clear.hasPain = false
    clear.hasMovementLimitation = false
    value.checkIns.append(
      .init(
        id: UUID(), localDate: AnalysisFingerprint.localDate(now, timeZone: .gmt),
        timeZoneIdentifier: "GMT", muscleFeedback: [clear], updatedAt: now))
    XCTAssertEqual(try chest(calculator().calculate(value)).state, .moderate)
    value.workouts = []
    XCTAssertNil(try chest(calculator().calculate(value)).score)
  }
  func testEveryFactDependencyCanBeResolvedAndLocalScoreDoesNotDependOnHRV() throws {
    var value = input([workout(rir: nil)])
    let base = try calculator().calculate(value)
    value.health.facts = [
      .init(
        id: "health.unknown", metric: "heartRateVariabilitySDNN", value: 1, unit: .milliseconds,
        window: .init(start: now, end: now), sources: [.init(kind: .healthKit, identifier: "test")],
        dependencies: [
          .init(kind: .healthSample, id: UUID().uuidString, healthType: .heartRateVariabilitySDNN)
        ])
    ]
    let after = try calculator().calculate(value)
    XCTAssertEqual(base.muscles, after.muscles)
    let ids = Set(after.facts.map(\.id) + value.health.facts.map(\.id))
    XCTAssertEqual(after.facts.count, Set(after.facts.map(\.id)).count)
    for fact in after.facts {
      for dependency in fact.dependencies where dependency.kind == .metricFact {
        XCTAssertTrue(ids.contains(dependency.id))
      }
    }
    XCTAssertTrue(
      after.facts.filter { $0.metric == "recovery.residualLoad" }.allSatisfy {
        !$0.dependencies.contains { $0.kind == .healthSample }
      })
  }

  func testUnassignedActivityPreservesKnownSetsAndMatchedExternalRegionsWithoutAddingVolume() throws
  {
    let c = try calculator()
    let known = workout()
    let missing = workout(id: "removed-from-catalog")
    let combined = try c.calculate(input([known, missing]))
    XCTAssertEqual(try chest(combined).score, try chest(c.calculate(input([known]))).score)
    XCTAssertTrue(try chest(combined).coverage[0].quality.contains(.partial))

    let event = UUID()
    var external = input()
    external.health.externalWorkouts = [
      .init(
        id: event, start: now.addingTimeInterval(-1200), end: now, activityCode: 50,
        source: .init(kind: .healthKit, identifier: "synthetic"),
        possibleDuplicateIDs: [], matchedExerciseID: "0025")
    ]
    let result = try c.calculate(external)
    XCTAssertTrue(result.muscles.allSatisfy { $0.score == nil })
    XCTAssertTrue(c.extract(external).sessions.isEmpty)
    let activity = try XCTUnwrap(
      result.facts.first { $0.id == "recovery.region.anteriorDeltoid.activity" })
    XCTAssertEqual(activity.value, 1)
    XCTAssertEqual(activity.dependencies.map(\.id), [event.uuidString])
    external.health.externalWorkouts = []
    XCTAssertFalse(
      try c.calculate(external).facts.contains { $0.metric == "recovery.regionActivity" })
  }

  func testWorkingVolumeIsIndependentOfEffortAndDoesNotSumSiblingRegions() throws {
    let c = try calculator()
    let entry = try XCTUnwrap(
      c.mapping.entries.first {
        $0.isResistance
          && ($0.primaryRegions + $0.secondaryRegions).filter { $0.parent == .shoulders }.count > 1
      })
    let previous = workout(id: entry.exerciseID, hoursAgo: 168, count: 3, rir: 0)
    let end = workout(id: entry.exerciseID, hoursAgo: 0, count: 6, rir: 4)
    let value = input([previous, end])
    let extraction = c.extract(value)
    let week = AnalysisWindow(start: now.addingTimeInterval(-168 * 3600), end: now)
    let volume = extraction.volume(in: week)
    XCTAssertEqual(
      try XCTUnwrap(volume[.shoulders]), 3 * (try XCTUnwrap(entry.weights[.shoulders])))
    XCTAssertEqual(
      extraction.sessions.first?.load[.shoulders], volume[.shoulders].map { $0 * 1.25 })
    let result = try c.calculate(value)
    for region in entry.primaryRegions + entry.secondaryRegions {
      XCTAssertNotNil(
        result.facts.first { $0.id == "recovery.region.\(region.rawValue).score" }?.value)
    }
    XCTAssertEqual(c.extract(input([workout(count: 4, rir: 5)])).sessions[0].volume[.triceps], 2)
  }

  func testInferredRIRUsesOnlyRecordedComparablePastSetsAndNeverChangesTheLog() throws {
    let c = try calculator()
    let previous = workout(hoursAgo: 24, rir: 1)
    let missing = workout(hoursAgo: 6, rir: nil)
    let later = workout(rir: 5)
    let warmup = workout(hoursAgo: 9, rir: 0, role: .warmup)
    var heavy = workout(hoursAgo: 14, rir: 4)
    heavy.exercises[0].sets[0].weightKilograms = 110
    let value = input([later, heavy, previous, warmup, missing])
    let session = try XCTUnwrap(c.extract(value).sessions.first { $0.workoutID == missing.id })
    XCTAssertEqual(session.load[.chest], RecoveryParameters.effort(rir: 1))
    XCTAssertTrue(
      session.dependencies.contains { $0.id == previous.exercises[0].sets[0].id.uuidString })
    XCTAssertTrue(try chest(c.calculate(value)).influences.contains { $0.code == "historicalRIR" })
    XCTAssertEqual(c.extract(value).sessions.last?.load[.chest], RecoveryParameters.effort(rir: 5))
    XCTAssertNil(value.workouts.last?.exercises.first?.sets.first?.rir)
    let withoutHistory = c.extract(input([missing, later])).sessions.first
    XCTAssertEqual(withoutHistory?.load[.chest], RecoveryParameters.effort(rir: 3))
    XCTAssertTrue(withoutHistory?.historicalEffortFor.isEmpty == true)
  }

  func testNonResistanceModesAreActivityOnly() throws {
    let c = try calculator()
    for mode in [ExerciseMuscleMap.LoadType.cardio, .stretch, .isometric] {
      let entry = try XCTUnwrap(c.mapping.entries.first { $0.loadType == mode })
      var item = workout(id: entry.exerciseID)
      if mode == .cardio {
        item.exercises[0].trackingMode = TrackingMode.cardio.rawValue
        item.exercises[0].cardioDurationSeconds = 600
        item.exercises[0].sets = []
      } else {
        item.exercises[0].trackingMode = TrackingMode.duration.rawValue
        item.exercises[0].sets[0].durationSeconds = 30
      }
      let result = try c.calculate(input([item]))
      XCTAssertTrue(result.muscles.allSatisfy { $0.score == nil })
      XCTAssertTrue(result.facts.contains { $0.metric == "recovery.regionActivity" })
      XCTAssertFalse(result.facts.contains { $0.metric == "recovery.regionReadiness" })
    }
  }

  func testIndependentRegionKeepsItsOwnScoreWithoutInventingParentLoad() throws {
    let c = try calculator()
    let item = try XCTUnwrap(c.mapping.entries.first { $0.isResistance && $0.weights.isEmpty })
    let value = input([workout(id: item.exerciseID)])
    let result = try c.calculate(value)
    XCTAssertTrue(result.muscles.allSatisfy { $0.score == nil })
    let facts = result.facts.filter { $0.metric == "recovery.regionReadiness" }
    XCTAssertFalse(facts.isEmpty)
    XCTAssertTrue(facts.allSatisfy { $0.value != nil })
  }
}
