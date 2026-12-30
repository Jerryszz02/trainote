import XCTest

@testable import Trainote

@MainActor
final class FakeHealthQueryClient: HealthQueryClient {
  var isAvailable = true
  var requested = false
  var stopped = false
  var samplesByType: [HealthDataType: [HealthSample]] = [:]
  var batches: [HealthDataType: HealthAnchorBatch] = [:]
  var failedTypes = Set<HealthDataType>()
  var activity: [HealthDataType: [MetricFact]] = [:]
  var receivedAnchors: [Data?] = []
  var onObserve: ((HealthDataType, @escaping () -> Void) -> Void)?
  var onChangeRequest: (() -> Void)?
  var suspendedType: HealthDataType?
  var suspended: CheckedContinuation<Void, Never>?
  var onSamples: (() throws -> Void)?
  var onAuthorization: (() -> Void)?

  func requestAuthorization() async throws {
    requested = true
    onAuthorization?()
  }
  func changes(type: HealthDataType, anchor: Data?, since: Date) async throws -> HealthAnchorBatch {
    receivedAnchors.append(anchor)
    onChangeRequest?()
    if suspendedType == type {
      await withCheckedContinuation { suspended = $0 }
    }
    if failedTypes.contains(type) { throw AnalysisFailure.readFailed }
    return batches[type]
      ?? .init(
        type: type, added: [], deletedIDs: [],
        newAnchor: Data(type.rawValue.utf8), queriedAt: AnalysisFixtures.asOf)
  }
  func samples(type: HealthDataType, window: AnalysisWindow) async throws -> [HealthSample] {
    try onSamples?()
    if failedTypes.contains(type) { throw AnalysisFailure.readFailed }
    return samplesByType[type] ?? []
  }
  func activityFacts(
    type: HealthDataType, window: AnalysisWindow, timeZone: TimeZone,
    preferredSources: [String]
  ) async throws -> [MetricFact] { activity[type] ?? [] }
  func observe(_ onChange: @escaping (HealthDataType, @escaping () -> Void) -> Void) async throws {
    onObserve = onChange
  }
  func stopObserving() {
    stopped = true
    onObserve = nil
  }
}

@MainActor
final class HealthSyncTests: XCTestCase {
  private var directory: URL!
  override func setUp() {
    super.setUp()
    directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  }
  override func tearDown() {
    try? FileManager.default.removeItem(at: directory)
    super.tearDown()
  }
  func testCacheCommitIsAtomicIdempotentAndAppliesDeletionBeforeAdvancingAnchor() throws {
    let url = directory.appendingPathComponent("cache.json")
    var failWrites = false
    let cache = try HealthCacheStore(url: url, syncStart: AnalysisFixtures.window.start) {
      data, url in
      if failWrites { throw AnalysisFailure.storageFailed }
      try LocalHealthStorage.write(data, to: url)
    }
    let sample = AnalysisFixtures.health(.complete).samples[0]
    let first = HealthAnchorBatch(
      type: .bodyMass, added: [sample, sample], deletedIDs: [],
      newAnchor: Data([1]), queriedAt: AnalysisFixtures.asOf)
    try cache.commit(first)
    try cache.commit(first)
    XCTAssertEqual(cache.state.samples.count, 1)
    var replacement = sample
    replacement.value = 71
    let second = HealthAnchorBatch(
      type: .bodyMass, added: [replacement], deletedIDs: [],
      newAnchor: Data([2]), queriedAt: AnalysisFixtures.asOf)
    failWrites = true
    XCTAssertThrowsError(try cache.commit(second))
    XCTAssertEqual(cache.state.anchors["bodyMass"], Data([1]))
    XCTAssertEqual(cache.state.samples[sample.id.uuidString]?.value, 70)
    let reopened = try HealthCacheStore(url: url, syncStart: AnalysisFixtures.asOf)
    XCTAssertEqual(reopened.state, cache.state)
    failWrites = false
    try cache.commit(
      .init(
        type: .bodyMass, added: [], deletedIDs: [sample.id, sample.id],
        newAnchor: Data([3]), queriedAt: AnalysisFixtures.asOf))
    XCTAssertTrue(cache.state.samples.isEmpty)
    XCTAssertEqual(cache.state.anchors["bodyMass"], Data([3]))
    XCTAssertTrue(
      try url.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
    XCTAssertTrue(
      try directory.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true
    )
  }
  func testAuthorizationCompletionAndEmptySamplesAreNotReadPermission() async throws {
    let client = FakeHealthQueryClient()
    let cache = try HealthCacheStore(
      url: directory.appendingPathComponent("cache.json"), syncStart: AnalysisFixtures.window.start)
    let consent = try LocalConsentStore(url: directory.appendingPathComponent("consent.json"))
    let service = HealthDataService(
      client: client, cache: cache, consent: consent, clock: { AnalysisFixtures.asOf })
    XCTAssertEqual(
      try service.localSnapshot(window: AnalysisFixtures.window).statuses.first?.state,
      .disconnected)
    try await service.requestReadAuthorization()
    XCTAssertTrue(client.requested)
    XCTAssertTrue(consent.record(for: .healthData)?.isGranted == true)
    XCTAssertNil(consent.record(for: .aiReports))
    let empty = try await service.freshSnapshot(window: AnalysisFixtures.window)
    XCTAssertTrue(empty.statuses.allSatisfy { $0.state == .noSamples })
    client.failedTypes = [.heartRateVariabilitySDNN]
    client.samplesByType[.bodyMass] = [AnalysisFixtures.health(.complete).samples[0]]
    let partial = try await service.freshSnapshot(window: AnalysisFixtures.window)
    XCTAssertEqual(partial.statuses.first { $0.type == .heartRateVariabilitySDNN }?.state, .failed)
    XCTAssertEqual(partial.statuses.first { $0.type == .bodyMass }?.state, .samplesAvailable)
  }
  func testObserverAcknowledgesAfterCommitAndForegroundRetriesFailure() async throws {
    let client = FakeHealthQueryClient()
    let cache = try HealthCacheStore(
      url: directory.appendingPathComponent("cache.json"), syncStart: AnalysisFixtures.window.start)
    let consent = try LocalConsentStore(url: directory.appendingPathComponent("consent.json"))
    try consent.grant(
      .healthData, version: LocalConsentStore.healthConsentVersion, at: AnalysisFixtures.asOf)
    let service = HealthDataService(client: client, cache: cache, consent: consent)
    try await service.startObserving()
    let sample = AnalysisFixtures.health(.complete).samples[0]
    client.batches[.bodyMass] = .init(
      type: .bodyMass, added: [sample], deletedIDs: [],
      newAnchor: Data([9]), queriedAt: AnalysisFixtures.asOf)
    let completion = expectation(description: "Observer acknowledges committed cache")
    client.onObserve?(
      .bodyMass,
      {
        XCTAssertEqual(cache.state.anchors["bodyMass"], Data([9]))
        XCTAssertEqual(cache.state.samples.count, 1)
        completion.fulfill()
      })
    await fulfillment(of: [completion], timeout: 2)
    client.failedTypes = [.sleep]
    do {
      try await service.refresh()
      XCTFail("Expected failed sleep query")
    } catch {}
    XCTAssertNil(cache.state.anchors["sleep"])
    client.failedTypes = []
    try await service.refresh()
    XCTAssertNotNil(cache.state.anchors["sleep"])
    XCTAssertNil(service.lastFailure)
  }
  func testDisconnectPreventsInFlightQueryFromRepopulatingDeletedCache() async throws {
    let client = FakeHealthQueryClient()
    client.suspendedType = .bodyMass
    let cache = try HealthCacheStore(
      url: directory.appendingPathComponent("cache.json"), syncStart: AnalysisFixtures.window.start)
    let consent = try LocalConsentStore(url: directory.appendingPathComponent("consent.json"))
    try consent.grant(
      .healthData, version: LocalConsentStore.healthConsentVersion, at: AnalysisFixtures.asOf)
    let service = HealthDataService(client: client, cache: cache, consent: consent)
    let started = expectation(description: "Query suspended")
    client.onChangeRequest = { started.fulfill() }
    let task = Task { try await service.refresh() }
    await fulfillment(of: [started], timeout: 2)
    client.onChangeRequest = nil
    try await service.disconnectAndDelete()
    client.suspended?.resume()
    do {
      try await task.value
      XCTFail("Expected cancelled refresh")
    } catch {}
    XCTAssertTrue(cache.state.samples.isEmpty)
    XCTAssertTrue(cache.state.anchors.isEmpty)
    XCTAssertTrue(client.stopped)
    XCTAssertFalse(consent.record(for: .healthData)!.isGranted)
  }
  func testNoticeGateBlocksHealthOperationsWithoutRevokingExistingConsent() async throws {
    let client = FakeHealthQueryClient()
    let cache = try HealthCacheStore(
      url: directory.appendingPathComponent("cache.json"), syncStart: AnalysisFixtures.window.start)
    let consent = try LocalConsentStore(url: directory.appendingPathComponent("consent.json"))
    try consent.grant(.healthData, version: LocalConsentStore.healthConsentVersion, at: AnalysisFixtures.asOf)
    let service = HealthDataService(client: client, cache: cache, consent: consent)
    service.setProcessingAllowed(false)
    do { try await service.requestReadAuthorization(); XCTFail("Gated authorization") } catch {}
    do { try await service.startObserving(); XCTFail("Gated observer") } catch {}
    do { try await service.refresh(); XCTFail("Gated refresh") } catch {}
    do { _ = try await service.freshSnapshot(window: AnalysisFixtures.window); XCTFail("Gated snapshot") } catch {}
    XCTAssertFalse(client.requested)
    XCTAssertNil(client.onObserve)
    XCTAssertTrue(client.receivedAnchors.isEmpty)
    XCTAssertTrue(consent.record(for: .healthData)?.isGranted == true)
    XCTAssertNil(consent.record(for: .aiReports))
    XCTAssertTrue(try service.localSnapshot(window: AnalysisFixtures.window).statuses.allSatisfy { $0.state == .disconnected })
    service.setProcessingAllowed(true)
    XCTAssertNil(client.onObserve, "Reaccepting does not itself start Health requests")
    try await service.startObserving()
    XCTAssertNotNil(client.onObserve)
  }

  func testNoticeWithdrawalDiscardsSuspendedHealthQueryAndRetainsExistingCache() async throws {
    let client = FakeHealthQueryClient()
    client.suspendedType = .bodyMass
    let cache = try HealthCacheStore(
      url: directory.appendingPathComponent("cache.json"), syncStart: AnalysisFixtures.window.start)
    let sample = AnalysisFixtures.health(.complete).samples[0]
    try cache.commit(.init(type: .bodyMass, added: [sample], deletedIDs: [], newAnchor: Data([1]), queriedAt: AnalysisFixtures.asOf))
    let before = cache.state
    client.batches[.bodyMass] = .init(type: .bodyMass, added: [], deletedIDs: [sample.id], newAnchor: Data([2]), queriedAt: AnalysisFixtures.asOf)
    let consent = try LocalConsentStore(url: directory.appendingPathComponent("consent.json"))
    try consent.grant(.healthData, version: LocalConsentStore.healthConsentVersion, at: AnalysisFixtures.asOf)
    let service = HealthDataService(client: client, cache: cache, consent: consent)
    let started = expectation(description: "Health query suspended before withdrawal")
    client.onChangeRequest = { started.fulfill() }
    let task = Task { try await service.refresh() }
    await fulfillment(of: [started], timeout: 2)
    client.onChangeRequest = nil
    service.setProcessingAllowed(false)
    // Reacceptance must not make a query from the previous acknowledgment current again.
    service.setProcessingAllowed(true)
    client.suspended?.resume()
    do { try await task.value; XCTFail("Old epoch must be cancelled") } catch {}
    XCTAssertEqual(cache.state, before)
    XCTAssertTrue(client.stopped)
    XCTAssertTrue(consent.record(for: .healthData)?.isGranted == true)
  }

  func testNoticeWithdrawalDuringAuthorizationDoesNotGrantConsent() async throws {
    let client = FakeHealthQueryClient()
    let cache = try HealthCacheStore(
      url: directory.appendingPathComponent("cache.json"), syncStart: AnalysisFixtures.window.start)
    let consent = try LocalConsentStore(url: directory.appendingPathComponent("consent.json"))
    let service = HealthDataService(client: client, cache: cache, consent: consent)
    client.onAuthorization = { service.setProcessingAllowed(false) }
    do { try await service.requestReadAuthorization(); XCTFail("Withdrawal during authorization") } catch {}
    XCTAssertNil(consent.record(for: .healthData))
    XCTAssertNil(client.onObserve)
  }

  func testNoticeWithdrawalDuringFreshSnapshotDoesNotReturnHealthSamples() async throws {
    let client = FakeHealthQueryClient()
    client.samplesByType[.bodyMass] = [AnalysisFixtures.health(.complete).samples[0]]
    let cache = try HealthCacheStore(
      url: directory.appendingPathComponent("cache.json"), syncStart: AnalysisFixtures.window.start)
    let consent = try LocalConsentStore(url: directory.appendingPathComponent("consent.json"))
    try consent.grant(.healthData, version: LocalConsentStore.healthConsentVersion, at: AnalysisFixtures.asOf)
    let service = HealthDataService(client: client, cache: cache, consent: consent)
    client.onSamples = { service.setProcessingAllowed(false) }
    do { _ = try await service.freshSnapshot(window: AnalysisFixtures.window); XCTFail("No snapshot after withdrawal") } catch {}
    XCTAssertTrue(consent.record(for: .healthData)?.isGranted == true)
  }

  func testFullSyncWritesOnceSkipsNoChangesAndDoesNotAdvanceAnchorsOnFailure() async throws {
    let client = FakeHealthQueryClient()
    var writes = 0
    var fail = false
    let cache = try HealthCacheStore(
      url: directory.appendingPathComponent("cache.json"), syncStart: AnalysisFixtures.window.start
    ) { data, url in
      writes += 1
      if fail { throw AnalysisFailure.storageFailed }
      try LocalHealthStorage.write(data, to: url)
    }
    let consent = try LocalConsentStore(url: directory.appendingPathComponent("consent.json"))
    try consent.grant(.healthData, version: LocalConsentStore.healthConsentVersion, at: .now)
    let service = HealthDataService(client: client, cache: cache, consent: consent)
    try await service.refresh()
    XCTAssertEqual(writes, 1)
    XCTAssertEqual(cache.state.anchors.count, HealthDataType.allCases.count)
    try await service.refresh()
    XCTAssertEqual(writes, 1)
    let previous = cache.state
    let sample = AnalysisFixtures.health(.complete).samples[0]
    client.batches[.bodyMass] = .init(type: .bodyMass, added: [sample], deletedIDs: [],
      newAnchor: Data([5]), queriedAt: AnalysisFixtures.asOf)
    fail = true
    do { try await service.refresh(); XCTFail("Expected write failure") } catch {}
    XCTAssertEqual(previous, cache.state)
    fail = false
    try await service.refresh()
    XCTAssertEqual(cache.state.samples.count, 1)
    XCTAssertEqual(cache.state.anchors["bodyMass"], Data([5]))
    XCTAssertEqual(writes, 3)
  }

  func testObserverDuringFullSyncWaitsForFollowUpFromCommittedAnchor() async throws {
    let client = FakeHealthQueryClient()
    let cache = try HealthCacheStore(url: directory.appendingPathComponent("cache.json"),
      syncStart: AnalysisFixtures.window.start)
    let consent = try LocalConsentStore(url: directory.appendingPathComponent("consent.json"))
    try consent.grant(.healthData, version: LocalConsentStore.healthConsentVersion, at: .now)
    let service = HealthDataService(client: client, cache: cache, consent: consent)
    try await service.startObserving()
    client.suspendedType = .bodyMass
    let started = expectation(description: "Foreground read started")
    client.onChangeRequest = { started.fulfill() }
    let foreground = Task { try await service.refresh() }
    await fulfillment(of: [started], timeout: 2)
    client.onChangeRequest = nil
    let done = expectation(description: "Observer committed")
    client.onObserve?(.bodyMass, {
      XCTAssertEqual(client.receivedAnchors.last ?? nil, Data("bodyMass".utf8))
      done.fulfill()
    })
    await Task.yield()
    client.suspendedType = nil
    client.suspended?.resume()
    try await foreground.value
    await fulfillment(of: [done], timeout: 2)
    XCTAssertEqual(client.receivedAnchors.count, HealthDataType.allCases.count + 1)
  }

  func testNoChangesStillPruneExpiredSamplesBeforeSkippingWrite() throws {
    let cache = try HealthCacheStore(url: directory.appendingPathComponent("cache.json"),
      syncStart: AnalysisFixtures.window.start)
    let sample = AnalysisFixtures.health(.complete).samples[0]
    try cache.commit(.init(type: sample.type, added: [sample], deletedIDs: [],
      newAnchor: Data([1]), queriedAt: sample.end))
    XCTAssertEqual(cache.state.samples.count, 1)
    try cache.commit(.init(type: sample.type, added: [], deletedIDs: [],
      newAnchor: Data([1]), queriedAt: sample.end.addingTimeInterval(91 * 86_400)))
    XCTAssertTrue(cache.state.samples.isEmpty)
    XCTAssertEqual(cache.state.statuses[sample.type.rawValue]?.state, .noSamples)
  }
}
