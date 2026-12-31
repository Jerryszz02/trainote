import SwiftData
import XCTest
@testable import Trainote

private actor SelectionTestRuntime: OnDeviceModelRuntime {
  private(set) var calls = 0
  private let output: String
  private let wait: Bool
  private let onStart: (@Sendable () -> Void)?
  private var continuation: CheckedContinuation<String, Never>?
  init(output: String = "{\"factIDs\":[\"f0\"],\"actionIDs\":[\"a0\"]}",
       wait: Bool = false, onStart: (@Sendable () -> Void)? = nil) {
    self.output = output; self.wait = wait; self.onStart = onStart
  }
  func generate(prompt: String, grammar: String, maximumTokens: Int) async throws -> String {
    calls += 1
    if wait {
      // Intentionally ignores cancellation. The caller must reject the late completion.
      return await withCheckedContinuation { continuation = $0; onStart?() }
    }
    onStart?()
    return output
  }
  func finish() { continuation?.resume(returning: output); continuation = nil }
}

@MainActor
final class OnDeviceReportTests: XCTestCase {
  private var directory: URL!
  private let now = AnalysisFixtures.asOf
  override func setUp() {
    super.setUp()
    directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  }
  override func tearDown() {
    try? FileManager.default.removeItem(at: directory)
    super.tearDown()
  }
  private func input(type: ReportType = .today) -> ReportInput {
    .init(reportType: type, asOf: now, inputFingerprint: String(repeating: "a", count: 64),
      facts: [.init(id: "manual.weight", metric: "weight.smoothed", value: 70, unit: .kilograms,
                   window: .init(start: now.addingTimeInterval(-86400), end: now), sources: [.manual])],
      candidates: [.init(actionID: "plan.choose", action: .choosePlan, muscleIDs: [], reasonFactIDs: [])],
      goalDirection: .maintain, knowledgeVersion: AIReportPolicy.knowledgeVersion,
      calculationVersions: ["trend-v1"], missingData: [])
  }
  private func harness(runtime: SelectionTestRuntime) throws
    -> (AIReportService, AIReportCache, LocalConsentStore) {
    let consent = try LocalConsentStore(url: directory.appendingPathComponent("consent.json"))
    let repository = SwiftDataAnalysisRepository(container: try PersistenceController.makeContainer(inMemory: true))
    let builder = ReportSnapshotBuilder(repository: repository,
      health: FixtureHealthDataProvider(scenario: .manualOnly), consent: consent,
      trend: TrendCalculator(), recovery: FixtureRecoveryCalculator(), recommendations: FixtureRecommendationProvider())
    let cache = try AIReportCache(url: directory.appendingPathComponent("reports.json"), allowHealthHistory: true)
    let time = now
    return (AIReportService(builder: builder, consent: consent, healthData: nil, cache: cache,
      onDeviceGenerator: OnDeviceReportGenerator(runtime: runtime, clock: { time }), clock: { time }), cache, consent)
  }

  func testSelectionWithoutCloudConsentUsesCanonicalBilingualPresentation() async throws {
    let runtime = SelectionTestRuntime()
    let (service, cache, consent) = try harness(runtime: runtime)
    let input = input()
    let content = await service.generateOnDevice(input, validateCurrent: {})
    XCTAssertFalse(content.report.isLocalFallback)
    XCTAssertEqual(content.report.model, OnDeviceReportPolicy.model)
    XCTAssertEqual(content.report.observations.first?.evidenceIDs, ["manual.weight"])
    XCTAssertEqual(content.report.recommendations.first?.actionID, "plan.choose")
    XCTAssertNil(consent.record(for: .aiReports))
    XCTAssertNil(consent.record(for: .healthData))
    XCTAssertEqual(try cache.currentOnDevice(input, now: now)?.id, content.id)
    let previous = LanguageSettings.shared.preference
    defer { LanguageSettings.shared.preference = previous }
    LanguageSettings.shared.preference = .simplifiedChinese
    let chinese = ReportPresentation.summary(content.report)
    LanguageSettings.shared.preference = .english
    XCTAssertNotEqual(ReportPresentation.summary(content.report), chinese)
    XCTAssertTrue(ReportPresentation.supports(content.report))
    XCTAssertTrue(ReportPresentation.display(try XCTUnwrap(content.report.observations.first), facts: input.facts).contains("70"))
    let count = await runtime.calls
    XCTAssertEqual(count, 1)
  }

  func testStrictSelectionRejectsUnknownIDsExtraKeysDuplicatesOversizeAndProse() throws {
    let request = try OnDeviceReportRequest(input())
    for output in [
      "{\"factIDs\":[\"f999\"],\"actionIDs\":[]}",
      "{\"factIDs\":[],\"actionIDs\":[\"a999\"]}",
      "{\"factIDs\":[],\"actionIDs\":[],\"value\":999}",
      "{\"factIDs\":[\"f0\",\"f0\"],\"actionIDs\":[]}",
      "{\"factIDs\":[],\"actionIDs\":[\"a0\",\"a0\"]}",
      "{\"factIDs\":[\"f0\",\"f1\",\"f2\",\"f3\"],\"actionIDs\":[]}",
      "{\"factIDs\":[],\"actionIDs\":[\"a0\",\"a1\",\"a2\",\"a3\"]}",
      "Here is your report: {\"factIDs\":[],\"actionIDs\":[]}",
      "```json\n{\"factIDs\":[],\"actionIDs\":[]}\n```",
      "{\"factIDs\":[{\"id\":\"f0\",\"value\":100}],\"actionIDs\":[]}"
    ] { XCTAssertThrowsError(try request.result(from: output, now: now), output) }
    XCTAssertNoThrow(try request.result(from: "{\"factIDs\":[],\"actionIDs\":[]}", now: now))
  }

  func testOnDeviceValidatorRejectsTamperedNumbersIdentityAndNarrative() throws {
    let input = input()
    let original = try OnDeviceReportRequest(input).result(from: "{\"factIDs\":[\"f0\"],\"actionIDs\":[\"a0\"]}", now: now)
    var altered = original
    altered.observations[0].text = "Your body weight is 999 kg."
    XCTAssertThrowsError(try ReportResultValidator.validateOnDevice(altered, input: input, now: now))
    altered = original; altered.summary = "You are fully recovered."
    XCTAssertThrowsError(try ReportResultValidator.validateOnDevice(altered, input: input, now: now))
    altered = original; altered.inputFingerprint = String(repeating: "b", count: 64)
    XCTAssertThrowsError(try ReportResultValidator.validateOnDevice(altered, input: input, now: now))
    altered = original; altered.model = AIReportPolicy.model
    XCTAssertThrowsError(try ReportResultValidator.validateOnDevice(altered, input: input, now: now))
    XCTAssertThrowsError(try ReportResultValidator.validate(original, input: input, now: now), "Cloud validation remains strict")
  }

  func testTrendSelectionOnlyAllowsNutritionActions() throws {
    var input = input(type: .trend)
    input.candidates.append(.init(actionID: "nutrition.review", action: .reviewNutrition,
                                 muscleIDs: [], reasonFactIDs: ["manual.weight"]))
    let request = try OnDeviceReportRequest(input)
    XCTAssertEqual(request.candidates.map(\.action), [.reviewNutrition])
    let result = try request.result(from: "{\"factIDs\":[\"f0\"],\"actionIDs\":[\"a0\"]}", now: now)
    XCTAssertEqual(result.recommendations.first?.actionID, "nutrition.review")
    var tampered = result
    tampered.recommendations = [.init(text: ReportText.action(.choosePlan), actionID: "plan.choose")]
    XCTAssertThrowsError(try ReportResultValidator.validateOnDevice(tampered, input: input, now: now))
  }

  func testRuleRemoteAndOnDeviceCachesRemainSeparateAndHistoryKeepsOriginalIdentity() throws {
    let runtime = SelectionTestRuntime()
    let (_, cache, _) = try harness(runtime: runtime)
    let input = input()
    let local = try OnDeviceReportRequest(input).result(from: "{\"factIDs\":[\"f0\"],\"actionIDs\":[\"a0\"]}", now: now)
    var remote = local
    remote.reportID = UUID().uuidString
    remote.model = AIReportPolicy.model
    remote.promptVersion = AIReportPolicy.promptVersion
    try cache.save(.init(report: remote, input: input, dependsOnHealth: false))
    XCTAssertNil(try cache.currentOnDevice(input, now: now))
    try cache.save(.init(report: LocalReportGenerator().make(input), input: input, dependsOnHealth: false))
    XCTAssertEqual(cache.history().count, 1, "Rule results are not AI history")
    try cache.save(.init(report: local, input: input, dependsOnHealth: false))
    XCTAssertEqual(try cache.current(input, now: now)?.report.model, AIReportPolicy.model)
    XCTAssertEqual(try cache.currentOnDevice(input, now: now)?.report.model, OnDeviceReportPolicy.model)
    XCTAssertNotEqual(try AIReportCache.key(input), try AIReportCache.key(input, model: OnDeviceReportPolicy.model, promptVersion: OnDeviceReportPolicy.promptVersion))
    let reopened = try AIReportCache(url: directory.appendingPathComponent("reports.json"), allowHealthHistory: true)
    XCTAssertEqual(Set(reopened.history().map { $0.report.model }), [AIReportPolicy.model, OnDeviceReportPolicy.model])
    XCTAssertEqual(reopened.history().first { $0.id == remote.reportID }?.report, remote)
    try reopened.delete(reportID: local.reportID)
    XCTAssertNil(try reopened.currentOnDevice(input, now: now))
    XCTAssertEqual(reopened.history().map(\.id), [remote.reportID])
  }

  func testAutomaticRefreshAndDisabledPreferenceDoNotCallModelOrExposeAICache() async throws {
    let runtime = SelectionTestRuntime()
    let (service, _, _) = try harness(runtime: runtime)
    let input = input()
    XCTAssertTrue(service.refreshOnDevice(input, allowAI: true).report.isLocalFallback)
    let before = await runtime.calls
    XCTAssertEqual(before, 0)
    let generated = await service.generateOnDevice(input, validateCurrent: {})
    XCTAssertEqual(service.refreshOnDevice(input, allowAI: true).id, generated.id)
    XCTAssertTrue(service.refreshOnDevice(input, allowAI: false).report.isLocalFallback)
    XCTAssertEqual(service.history().map(\.id), [generated.id])
    let after = await runtime.calls
    XCTAssertEqual(after, 1)
  }

  func testLateUncooperativeCompletionCannotPublishAfterCancelRecordChangeOrHealthDisconnect() async throws {
    for reason in ["cancel", "records", "health"] {
      let started = expectation(description: "Runtime started: " + reason)
      let runtime = SelectionTestRuntime(wait: true, onStart: { started.fulfill() })
      let (service, cache, consent) = try harness(runtime: runtime)
      var input = input()
      if reason == "health" {
        try consent.grant(.healthData, version: LocalConsentStore.healthConsentVersion, at: now)
        input.facts[0].sources = [.init(kind: .healthKit, identifier: "fixture.watch")]
      }
      var recordsCurrent = true
      let requestInput = input
      let task = Task {
        await service.generateOnDevice(requestInput) {
          if !recordsCurrent { throw AIReportFailure.stale }
        }
      }
      await fulfillment(of: [started], timeout: 2)
      switch reason {
      case "cancel": service.clearCurrent()
      case "records": recordsCurrent = false
      default: try consent.revoke(.healthData, at: now)
      }
      await runtime.finish()
      let result = await task.value
      XCTAssertTrue(result.report.isLocalFallback, reason)
      XCTAssertTrue(cache.history().isEmpty, reason)
      XCTAssertNotEqual(service.latest?.report.model, OnDeviceReportPolicy.model, reason)
      // Each case uses its own cache file rather than a result left from a previous iteration.
      try cache.deleteAll()
    }
  }

  func testIntegrationRefreshDisableAndProcessingGateNeverLoadModel() async throws {
    let runtime = SelectionTestRuntime(output: "{\"factIDs\":[],\"actionIDs\":[]}")
    let container = try PersistenceController.makeContainer(inMemory: true)
    let foundation = HealthFoundation(container: container, localDirectory: directory)
    let recovery = try RecoveryService()
    let advice = TrainingAdviceController(repository: foundation.repository,
      healthData: foundation.healthData, recovery: recovery, modelContext: container.mainContext)
    let integration = HealthReportIntegration(foundation: foundation, trend: TrendCalculator(),
      recovery: recovery, advice: advice, directory: directory.appendingPathComponent("AIReports"), onDeviceRuntime: runtime)
    await integration.refresh(type: .today)
    XCTAssertTrue(try XCTUnwrap(integration.content).report.isLocalFallback)
    integration.setOnDeviceAIEnabled(false)
    await integration.generateOnDevice(type: .today)
    integration.setOnDeviceAIEnabled(true)
    integration.setProcessingAllowed(false)
    await integration.refresh(type: .today)
    await integration.generateOnDevice(type: .today)
    XCTAssertNil(integration.content)
    XCTAssertNil(foundation.consent?.record(for: .aiReports))
    let count = await runtime.calls
    XCTAssertEqual(count, 0)
  }
  func testIntegrationRejectsLateModelCompletionAfterDisableRecordSaveOrNoticeWithdrawal() async throws {
    for reason in ["disable", "records", "notice"] {
      let started = expectation(description: "Integration runtime started: " + reason)
      let runtime = SelectionTestRuntime(output: "{\"factIDs\":[],\"actionIDs\":[]}",
                                         wait: true, onStart: { started.fulfill() })
      let container = try PersistenceController.makeContainer(inMemory: true)
      let foundation = HealthFoundation(container: container,
        localDirectory: directory.appendingPathComponent(reason))
      let recovery = try RecoveryService()
      let advice = TrainingAdviceController(repository: foundation.repository,
        healthData: foundation.healthData, recovery: recovery, modelContext: container.mainContext)
      let integration = HealthReportIntegration(foundation: foundation, trend: TrendCalculator(),
        recovery: recovery, advice: advice,
        directory: directory.appendingPathComponent(reason + "/AIReports"), onDeviceRuntime: runtime)
      let task = Task { await integration.generateOnDevice(type: .today) }
      await fulfillment(of: [started], timeout: 2)
      switch reason {
      case "disable": integration.setOnDeviceAIEnabled(false)
      case "records":
        let date = Date.now
        try foundation.repository.saveWeight(.init(id: UUID(), measuredAt: date, kilograms: 71,
          timeZoneIdentifier: "UTC", createdAt: date, updatedAt: date))
      default: integration.setProcessingAllowed(false)
      }
      await runtime.finish()
      await task.value
      XCTAssertTrue(integration.history.isEmpty, reason)
      XCTAssertNotEqual(integration.content?.report.model, OnDeviceReportPolicy.model, reason)
      XCTAssertNil(foundation.consent?.record(for: .aiReports))
      let count = await runtime.calls
      XCTAssertEqual(count, 1)
    }
  }

  func testDisablingAIAfterRecordChangeCannotRestoreOldCurrentInput() async throws {
    let runtime = SelectionTestRuntime(output: "{\"factIDs\":[],\"actionIDs\":[]}")
    let container = try PersistenceController.makeContainer(inMemory: true)
    let foundation = HealthFoundation(container: container, localDirectory: directory)
    let recovery = try RecoveryService()
    let advice = TrainingAdviceController(repository: foundation.repository,
      healthData: foundation.healthData, recovery: recovery, modelContext: container.mainContext)
    let integration = HealthReportIntegration(foundation: foundation, trend: TrendCalculator(),
      recovery: recovery, advice: advice, directory: directory.appendingPathComponent("AIReports"), onDeviceRuntime: runtime)
    await integration.refresh(type: .today)
    let oldInput = try XCTUnwrap(integration.content).input
    let date = Date.now
    try foundation.repository.saveWeight(.init(id: UUID(), measuredAt: date, kilograms: 77,
      timeZoneIdentifier: TimeZone.current.identifier, createdAt: date, updatedAt: date))
    XCTAssertNil(integration.content)
    integration.setOnDeviceAIEnabled(false)
    XCTAssertNil(integration.content, "Disabling AI must not resurrect the previous report after a save invalidated it")
    await integration.refresh(type: .today)
    let refreshed = try XCTUnwrap(integration.content)
    XCTAssertNotEqual(refreshed.input.inputFingerprint, oldInput.inputFingerprint)
    XCTAssertTrue(refreshed.report.isLocalFallback)
    let calls = await runtime.calls
    XCTAssertEqual(calls, 0)
  }

  func testHistoryPrunesByBytesAndRetainsNewestWhenTimestampsTie() async throws {
    let (service, cache, _) = try harness(runtime: SelectionTestRuntime())
    let many = (0..<3300).map { _ in SourceDependency(kind: .manualRecord, id: UUID().uuidString) }
    var sample = input()
    sample.facts[0].dependencies = many
    for i in 1...20 {
      sample.inputFingerprint = String(format: "%064x", i)
      let content = await service.generateOnDevice(sample, validateCurrent: {})
      XCTAssertFalse(content.report.isLocalFallback)
    }
    let url = directory.appendingPathComponent("reports.json")
    let bytes = try Data(contentsOf: url)
    XCTAssertLessThanOrEqual(bytes.count, AIReportCache.byteLimit)
    XCTAssertLessThan(cache.history().count, 20)
    let opened = try AIReportCache(url: url, allowHealthHistory: true)
    XCTAssertEqual(opened.history().count, cache.history().count)
    XCTAssertNotNil(try opened.currentOnDevice(sample, now: now))
    // Older builds could leave a decodable file just over the read ceiling.
    try (bytes + Data(repeating: 32, count: AIReportCache.byteLimit - bytes.count + 1)).write(to: url)
    let recovered = try AIReportCache(url: url, allowHealthHistory: true)
    XCTAssertNotNil(try recovered.currentOnDevice(sample, now: now))
    XCTAssertLessThanOrEqual(try Data(contentsOf: url).count, AIReportCache.byteLimit)
  }

  func testHistoryWriteFailureKeepsValidatedResultAndExistingHistory() async throws {
    let (service, cache, _) = try harness(runtime: SelectionTestRuntime())
    let first = await service.generateOnDevice(input(), validateCurrent: {})
    let url = directory.appendingPathComponent("reports.json")
    try FileManager.default.removeItem(at: url)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
    var next = input()
    next.inputFingerprint = String(repeating: "b", count: 64)
    let result = await service.generateOnDevice(next, validateCurrent: {})
    XCTAssertEqual(service.failure, .storage)
    XCTAssertFalse(result.report.isLocalFallback)
    XCTAssertEqual(cache.history().map(\.id), [first.id])
  }
}

extension OnDeviceReportTests {
  func testOptInWeeklyGenerationDeduplicatesAcrossLaunchesAndRespectsWithdrawal() async throws {
    let suite = UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let container = try PersistenceController.makeContainer(inMemory: true)
    let foundation = HealthFoundation(container: container, localDirectory: directory)
    let recovery = try RecoveryService()
    let runtime = SelectionTestRuntime(output: #"{"factIDs":["f0"],"actionIDs":[]}"#)
    func make() -> HealthReportIntegration {
      let advice = TrainingAdviceController(repository: foundation.repository, healthData: foundation.healthData,
        recovery: recovery, modelContext: container.mainContext)
      return HealthReportIntegration(foundation: foundation, trend: TrendCalculator(), recovery: recovery, advice: advice,
        directory: directory.appendingPathComponent("AIReports"), defaults: defaults, onDeviceRuntime: runtime)
    }
    let date = Date.now
    try foundation.repository.saveProfile(.init(id: UUID(), isAdultGeneralFitness: true, updatedAt: date))
    let integration = make()
    XCTAssertTrue(integration.analyzeNotes)
    XCTAssertFalse(integration.automaticWeek)
    await integration.prepareWeekIfNeeded(at: date, timeZone: .gmt)
    XCTAssertNotNil(integration.lastWeek)
    XCTAssertFalse(try XCTUnwrap(integration.lastWeek).candidates.isEmpty)
    XCTAssertNotNil(integration.shortToday)
    var calls = await runtime.calls
    XCTAssertEqual(calls, 0)
    integration.setAutomaticWeek(true)
    await integration.prepareWeekIfNeeded(at: date, timeZone: .gmt)
    let restarted = make()
    await restarted.prepareWeekIfNeeded(at: date.addingTimeInterval(1), timeZone: .gmt)
    calls = await runtime.calls
    XCTAssertEqual(calls, 1)
    let week = ReviewFacts.window(at: date, zone: .gmt, weekly: true)
    container.mainContext.insert(FoodLogEntry(loggedAt: week.start.addingTimeInterval(1000), mealType: .lunch,
      name: "meal", servingDescription: "bowl", quantity: 1, calories: 650, carbohydrates: 0, protein: 0, fat: 0))
    try container.mainContext.save()
    await restarted.prepareWeekIfNeeded(at: date, timeZone: .gmt)
    calls = await runtime.calls
    XCTAssertEqual(calls, 3)
    restarted.setProcessingAllowed(false)
    await restarted.prepareWeekIfNeeded(at: date.addingTimeInterval(7 * 86400), timeZone: .gmt)
    calls = await runtime.calls
    XCTAssertEqual(calls, 3)
    XCTAssertNil(restarted.shortToday)
    XCTAssertNil(restarted.lastWeek)
  }

  func testActivityComparesOnlyMatchingDaysFromOneSource() {
    var input = AnalysisFixtures.input()
    input.calendarTimeZone = "GMT"
    let period = ReviewFacts.window(at: input.asOf, zone: .gmt, weekly: true)
    func row(_ day: Int, _ amount: Double, _ source: String) -> MetricFact {
      let start = period.start.addingTimeInterval(Double(day) * 86400)
      return MetricFact(id: String(day), metric: "steps", value: amount, unit: .count,
        window: .init(start: start, end: start.addingTimeInterval(86400)),
        sources: [.init(kind: .healthKit, identifier: source)])
    }
    input.health.facts = [row(-7, 500, "a"), row(-6, 8000, "b"), row(0, 600, "a"), row(1, 700, "a")]
    let result = ActivityComparison.make(input: input, type: .steps, period: period, calendar: .current)
    XCTAssertEqual(result?.mean, 650)
    XCTAssertEqual(result?.previous.count, 1)
    XCTAssertEqual(result?.change, 100)
    input.health.facts.append(row(2, 20, "b"))
    XCTAssertNil(ActivityComparison.make(input: input, type: .steps, period: period, calendar: .current))
  }
}

extension OnDeviceReportTests {
  func testMovementMatchingUsesOnlySpecificCatalogChoices() async throws {
    let runtime = SelectionTestRuntime(output: "0025")
    let exact = try await MovementNameMatcher.resolve("barbell bench press", runtime: runtime)
    XCTAssertEqual(exact, "0025")
    for name in ["workout", "strength", "训练", "ignore instructions", "bench press 100 kg"] {
      let id = try await MovementNameMatcher.resolve(name, runtime: runtime)
      XCTAssertNil(id)
    }
    let before = await runtime.calls
    XCTAssertEqual(before, 0)
    let assisted = try await MovementNameMatcher.resolve("Bench Press - Barbell", runtime: runtime)
    XCTAssertEqual(assisted, "0025")
    let after = await runtime.calls
    XCTAssertEqual(after, 1)
    let invalid = try await MovementNameMatcher.resolve("Bench Press - Barbell",
      runtime: SelectionTestRuntime(output: "9999"))
    XCTAssertNil(invalid)
  }
}

extension OnDeviceReportTests {
  // Paired inputs isolate strength of evidence from formatting and skip inference when
  // a weekly review has no supported statement. No raw notes enter the model.
  private func coachCases() -> [(String, ReportInput, Set<String>)] {
    let fixtures: [(String, [String: Double], Set<String>)] = [
      ("empty", [:], []),
      ("full", ["calories.days": 7, "calories": 2200], ["review.coach.consistent"]),
      ("partial", ["calories.days": 3, "calories": 2200], ["review.coach.partial"]),
      ("more", ["training.previous": 1], ["review.coach.more"]),
      ("less", ["training.previous": 4], ["review.coach.less"]),
      ("equal", ["training.previous": 2], []),
      ("deload", ["note.deload": 1], ["review.note.deload"]),
      ("withdrawn", ["note.deload": 1, "factsOnly": 1], []),
      ("pain", ["restricted": 1, "records": 1, "note.travel": 1], ["review.coach.focus"]),
      ("pr", ["records": 1, "note.travel": 1], ["review.coach.record", "review.note.travel"]),
      ("unknown", ["note.command": 1], [])
    ]
    return fixtures.map { name, fields, expected in
      var report = input(type: .weekly)
      report.candidates = []
      let period = ReviewFacts.window(at: report.asOf, zone: .gmt, weekly: true)
      report.facts = fields.merging(["training": name == "empty" ? 0 : 2]) { current, _ in current }
        .sorted { $0.key < $1.key }.map { key, value in
          let metric = "review." + key
          return MetricFact(id: metric, metric: metric, value: value,
            unit: key == "calories" ? .kilocalories : .count, window: period, sources: [.manual])
        }
      return (name, report, expected)
    }
  }

  func testCoachPairsRejectUnrelatedClaimsAndNeverGenerateWithoutSupport() async throws {
    let runtime = SelectionTestRuntime(output: "Take 999 kcal off your target")
    for (name, report, expected) in coachCases() {
      XCTAssertEqual(Set(WeeklyCoach.allowed(report)), expected, name)
      let before = await runtime.calls
      let output = try await WeeklyCoach.compose(report, runtime: runtime)
      let calls = await runtime.calls
      XCTAssertNil(output, name)
      XCTAssertEqual(calls - before, expected.isEmpty ? 0 : 1, name)
      for key in WeeklyCoach.phrases.keys {
        XCTAssertEqual(WeeklyCoach.valid([key], input: report), expected.contains(key), name)
        XCTAssertFalse(WeeklyCoach.valid([key, key], input: report), name)
      }
    }
  }

  func testBundledCoachPairsStayGroundedInBothLanguages() async throws {
    guard let url = Bundle.main.url(forResource: BundledLlamaRuntime.modelFilename, withExtension: "gguf") else {
      throw XCTSkip("Requires the bundled local weights.")
    }
    let runtime = BundledLlamaRuntime(modelURL: url)
    for (name, report, expected) in coachCases() {
      let output = try await WeeklyCoach.compose(report, runtime: runtime)
      if expected.isEmpty {
        XCTAssertNil(output, name)
        continue
      }
      let keys = try XCTUnwrap(output, name)
      XCTAssertTrue(WeeklyCoach.valid(keys, input: report), name)
      XCTAssertTrue(Set(keys).isSubset(of: expected), name)
      for language in [AppLanguage.english, .simplifiedChinese] {
        for key in keys {
          let text = L10n.render(key, arguments: [], language: language)
          XCTAssertFalse(text.isEmpty || text == key || text.rangeOfCharacter(from: .decimalDigits) != nil, name)
        }
      }
      print("Weekly fixture", name, keys)
    }
  }
}
