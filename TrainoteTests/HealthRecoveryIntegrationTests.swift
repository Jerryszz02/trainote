import XCTest

@testable import Trainote

@MainActor
final class HealthRecoveryIntegrationTests: XCTestCase {
  private let now = AnalysisFixtures.asOf

  private func repository() throws -> SwiftDataAnalysisRepository {
    SwiftDataAnalysisRepository(container: try PersistenceController.makeContainer(inMemory: true))
  }

  func testProductionServiceKeepsEmptyMusclesUnknownAndOnlyExposesReviewedMappings() throws {
    let integration = HealthRecoveryIntegration(repository: try repository(), healthData: nil)
    integration.reloadToday(at: now, timeZone: .gmt)
    let result = try XCTUnwrap(integration.todayResult)
    XCTAssertTrue(result.muscles.allSatisfy { $0.score == nil && $0.state == .unknown })
    XCTAssertEqual(integration.reviewedExerciseMuscles.count, 1324)
    XCTAssertEqual(integration.reviewedExerciseMuscles["0685"], [])
    XCTAssertEqual(
      Set(integration.reviewedExerciseMuscles["0025"] ?? []), [.chest, .triceps, .shoulders])
    XCTAssertTrue(result.calculationVersion.contains(RecoveryParameters.version))
    XCTAssertNil(integration.failureMessage)
  }

  func testBothEntrancesSharePromptAndFreshDraftWithoutSavingSkippedAnswers() throws {
    let repository = try repository()
    let integration = HealthRecoveryIntegration(repository: repository, healthData: nil)
    XCTAssertFalse(try integration.offerCheckIn(at: now, timeZone: .gmt))
    XCTAssertFalse(
      try RecoveryCheckInPrompt.offer(
        repository: repository, records: repository.manualRecords(), date: now, timeZone: .gmt))
    _ = try integration.checkInDraft(at: now, timeZone: .gmt)
    XCTAssertTrue(try repository.manualRecords().checkIns.isEmpty)
    var draft = try integration.checkInDraft(at: now, timeZone: .gmt)
    draft.feeling = .tired
    draft.muscleFeedback = [.init(id: UUID(), muscleID: .chest, hasPain: true, recordedAt: now)]
    try RecoveryCheckInWriter.save(draft, repository: repository, at: now)
    integration.reloadToday(at: now.addingTimeInterval(1), timeZone: .gmt)
    XCTAssertTrue(integration.needsRecoveryReview)
    XCTAssertEqual(integration.todayMessage(hasRoutines: false), L10n.text("health.healthrecoveryintegration.pain.or.limited.movement.is.recorded.7b08a6"))
    XCTAssertTrue(integration.suggestedMuscles(at: now).contains(.chest))
    var fresh = try integration.checkInDraft(at: now, timeZone: .gmt)
    XCTAssertEqual(fresh.id, draft.id)
    XCTAssertEqual(fresh.feeling, .tired)
    fresh.feeling = nil
    fresh.muscleFeedback = []
    try RecoveryCheckInWriter.save(fresh, repository: repository, at: now.addingTimeInterval(2))
    integration.reloadToday(at: now.addingTimeInterval(3), timeZone: .gmt)
    XCTAssertFalse(integration.needsRecoveryReview)
    XCTAssertTrue(try integration.checkInDraft(at: now, timeZone: .gmt).muscleFeedback.isEmpty)
    XCTAssertEqual(try repository.manualRecords().checkIns.count, 1)
  }

  func testHealthReadFailureStillLoadsManualFeedbackAndDoesNotReadFreshOrAuthorize() throws {
    let repository = try repository()
    let health = FixtureHealthDataProvider()
    health.failure = .readFailed
    let integration = HealthRecoveryIntegration(repository: repository, healthData: health)
    var draft = try integration.checkInDraft(at: now, timeZone: .gmt)
    draft.feeling = .tired
    try RecoveryCheckInWriter.save(draft, repository: repository, at: now)
    integration.reloadToday(at: now.addingTimeInterval(1), timeZone: .gmt)
    XCTAssertTrue(integration.healthReadFailed)
    XCTAssertTrue(integration.needsRecoveryReview)
    XCTAssertNotNil(integration.todayResult)
    XCTAssertEqual(health.freshRequests, 0)
    XCTAssertEqual(health.authorizationRequests, 0)
  }

  func testMissingMappingDoesNotInstallFixtureButManualCheckInRemainsAvailable() throws {
    let integration = HealthRecoveryIntegration(
      repository: try repository(), healthData: nil, bundle: Bundle(for: Self.self))
    integration.reloadToday(at: now, timeZone: .gmt)
    XCTAssertNil(integration.service)
    XCTAssertNil(integration.todayResult)
    XCTAssertNotNil(integration.failureMessage)
    XCTAssertTrue(integration.reviewedExerciseMuscles.isEmpty)
    XCTAssertNil(try integration.checkInDraft(at: now, timeZone: .gmt).feeling)
  }
}

final class ExerciseMuscleMapTests: XCTestCase {
  func testCatalogAndMapAreBijectionsWithLocalizedRegionNames() throws {
    let map = try ExerciseMuscleMap.load()
    let url = try XCTUnwrap(Bundle.main.url(forResource: "ExerciseCatalog", withExtension: "json"))
    let catalog = try JSONDecoder().decode(ExerciseCatalogDocument.self, from: Data(contentsOf: url))
    let keys = Set(catalog.exercises.map(\.id))
    XCTAssertEqual(keys.count, 1324)
    XCTAssertEqual(keys.count, catalog.exercises.count)
    XCTAssertEqual(keys.count, map.entries.count)
    XCTAssertEqual(Set(map.entries.map(\.exerciseID)), keys)
    XCTAssertTrue(catalog.exercises.allSatisfy { !$0.nameZh.isEmpty && !$0.nameEn.isEmpty })
    XCTAssertTrue(map.entries.allSatisfy { $0.status == .mapped && !$0.primaryRegions.isEmpty })
    XCTAssertEqual(map.entries.filter(\.isResistance).count, 1136)
    XCTAssertEqual(Set(map.entries.flatMap { $0.primary + $0.secondary }), Set(MuscleID.allCases))
    XCTAssertEqual(
      Set(map.entries.flatMap { $0.primaryRegions + $0.secondaryRegions }),
      Set(MuscleRegionID.allCases))
    for region in MuscleRegionID.allCases {
      let key = "domain.region.\(region.rawValue)"
      let en = L10n.render(key, arguments: [], language: .english)
      let zh = L10n.render(key, arguments: [], language: .simplifiedChinese)
      XCTAssertNotEqual(en, key)
      XCTAssertNotEqual(en, zh)
      XCTAssertFalse(en.isEmpty || zh.isEmpty)
    }
    for entry in map.entries {
      let regions = entry.primaryRegions + entry.secondaryRegions
      let groups = entry.primary + entry.secondary
      XCTAssertEqual(Set(regions).count, regions.count, entry.exerciseID)
      XCTAssertEqual(Set(groups).count, groups.count, entry.exerciseID)
      XCTAssertEqual(entry.regionWeights.isEmpty, !entry.isResistance, entry.exerciseID)
      for group in groups {
        let contributions = regions.filter { $0.parent == group }.compactMap { entry.regionWeights[$0] }
        XCTAssertEqual(entry.weights[group], contributions.max(), entry.exerciseID)
      }
    }
  }

  func testVariantsFollowTheMovementAndRollUpOnlyOnce() throws {
    let entries = try ExerciseMuscleMap.load().byID
    XCTAssertEqual(entries["0025"]?.weights, [.chest: 1, .triceps: 0.5, .shoulders: 0.5])
    for id in ["0030", "1719", "2187", "2432", "0751", "1625", "1626"] {
      XCTAssertEqual(entries[id]?.weights, [.triceps: 1, .chest: 0.5, .shoulders: 0.5], id)
    }
    XCTAssertEqual(entries["0405"]?.weights, [.shoulders: 1, .triceps: 0.5])
    XCTAssertEqual(
      entries["0405"]?.regionWeights, [.anteriorDeltoid: 1, .lateralDeltoid: 1, .triceps: 0.5])
    XCTAssertEqual(entries["0334"]?.primaryRegions, [.lateralDeltoid])
    XCTAssertEqual(entries["0383"]?.primaryRegions, [.posteriorDeltoid])
    XCTAssertEqual(entries["0041"]?.primaryRegions, [.anteriorDeltoid])
    XCTAssertEqual(entries["0585"]?.primaryRegions, [.quads])
    XCTAssertEqual(entries["0586"]?.primaryRegions, [.hamstrings])
    XCTAssertEqual(entries["0598"]?.regionWeights, [.adductors: 1])
    XCTAssertEqual(entries["0598"]?.weights, [:])
    XCTAssertEqual(entries["1461"]?.regionWeights, entries["1462"]?.regionWeights)
    XCTAssertEqual(entries["0756"]?.primaryRegions, [.gluteusMaximus])
    XCTAssertTrue(entries["0720"]?.primaryRegions.contains(.lats) == true)
  }

  func testParticipationIsIndependentOfTrackingModeAndResistanceEligibility() throws {
    let entries = try ExerciseMuscleMap.load().byID
    let cases: [String: ExerciseMuscleMap.LoadType] = [
      "0685": .cardio, "1201": .cardio, "0630": .cardio, "1708": .stretch,
      "2135": .isometric, "1428": .mobility, "0053": .power,
    ]
    for (id, type) in cases {
      let entry = try XCTUnwrap(entries[id])
      XCTAssertEqual(entry.loadType, type, id)
      XCTAssertFalse(entry.primaryRegions.isEmpty, id)
      XCTAssertTrue(entry.weights.isEmpty && entry.regionWeights.isEmpty, id)
    }
    XCTAssertEqual(entries["0662"]?.isResistance, true)
    XCTAssertEqual(entries["0001"]?.isResistance, true)
  }

  func testBaselineReplayAndLegacyFeedbackIDsRemainStable() throws {
    let previous = try ExerciseMuscleMap.load(revision: .baseline)
    XCTAssertEqual(previous.version, "exercise-muscles-v0.1")
    XCTAssertEqual(previous.entries.filter(\.isResistance).count, 38)
    XCTAssertEqual(previous.entries.filter { $0.status == .pendingReview }.count, 1175)
    XCTAssertEqual(previous.entries.filter { $0.status == .notApplicable }.count, 111)
    XCTAssertEqual(previous.byID["0025"]?.weights, [.chest: 1, .triceps: 0.5, .shoulders: 0.5])
    XCTAssertEqual(previous.byID["0030"]?.weights, [:])
    XCTAssertTrue(previous.entries.allSatisfy { $0.regionWeights.isEmpty })
    let ids = Data(#"["chest","back","shoulders","biceps","triceps","forearms","core","glutes","quads","hamstrings","calves"]"#.utf8)
    XCTAssertEqual(try JSONDecoder().decode([MuscleID].self, from: ids), MuscleID.allCases)
  }
}
