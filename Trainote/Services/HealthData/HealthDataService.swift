import Foundation
import Observation

@MainActor
@Observable
final class HealthDataService: HealthDataProviding {
  private let client: any HealthQueryClient
  private let cache: HealthCacheStore
  private let consent: LocalConsentStore
  private let clock: () -> Date
  private let clearSelections: () throws -> Void
  private let preferences: () throws -> AnalysisPreferencesValue
  private var epoch = UUID()
  private var syncTask: Task<Void, Error>?
  private var activeTypes = Set<HealthDataType>()
  private var pendingTypes = Set<HealthDataType>()
  private var invalidators: [any HealthDerivedDataInvalidating] = []
  private var processingAllowed = true
  private(set) var lastFailure: AnalysisFailure?
  var requiresCacheReset: Bool { cache.requiresReset }
  var isSyncing: Bool { syncTask != nil }

  init(
    client: any HealthQueryClient, cache: HealthCacheStore, consent: LocalConsentStore,
    clock: @escaping () -> Date = { .now },
    clearSelections: @escaping () throws -> Void = {},
    preferences: @escaping () throws -> AnalysisPreferencesValue = { .init() }
  ) {
    self.client = client
    self.cache = cache
    self.consent = consent
    self.clock = clock
    self.preferences = preferences
    self.clearSelections = clearSelections
    consent.onRevocation(.healthData) { [weak self] in self?.stop() }
  }
  func addDerivedDataInvalidator(_ invalidator: any HealthDerivedDataInvalidating) {
    invalidators.append(invalidator)
  }
  func requestReadAuthorization() async throws {
    guard processingAllowed else { throw AnalysisFailure.cancelled }
    guard !cache.requiresReset else { throw AnalysisFailure.storageFailed }
    let requestEpoch = epoch
    try await client.requestAuthorization()
    guard processingAllowed, epoch == requestEpoch else { throw AnalysisFailure.cancelled }
    try consent.grant(.healthData, version: LocalConsentStore.healthConsentVersion, at: clock())
    try await startObserving()
    try await refresh()
  }
  func startObserving() async throws {
    _ = try healthLease()
    let requestEpoch = epoch
    do {
      try await client.observe { [weak self] type, completion in
        Task { @MainActor in
          defer { completion() }
          guard let self, self.processingAllowed, self.epoch == requestEpoch else { return }
          do { try await self.refresh(type) }
          catch {
            if self.epoch == requestEpoch { self.lastFailure = .readFailed }
          }
        }
      }
      guard processingAllowed, epoch == requestEpoch else {
        client.stopObserving()
        throw AnalysisFailure.cancelled
      }
    } catch {
      guard processingAllowed, epoch == requestEpoch else { throw AnalysisFailure.cancelled }
      // Foreground refresh still works if background delivery is unavailable.
      lastFailure = .unavailable
    }
  }
  func refresh() async throws {
    try await refresh(nil)
  }

  /// Serialize full refreshes and observer deltas so each query uses the last
  /// committed anchor. A callback during a read schedules a follow-up pass.
  private func refresh(_ observed: HealthDataType?) async throws {
    try Task.checkCancellation()
    let lease = try healthLease()
    if let observed { pendingTypes.insert(observed) }
    else { pendingTypes.formUnion(Set(HealthDataType.allCases).subtracting(activeTypes)) }
    if let syncTask { return try await syncTask.value }
    let currentEpoch = epoch
    let task = Task { @MainActor in
      defer {
        if epoch == currentEpoch {
          syncTask = nil
          activeTypes.removeAll()
          pendingTypes.removeAll()
        }
      }
      let validate = {
        try Task.checkCancellation()
        guard self.processingAllowed, self.epoch == currentEpoch else { throw AnalysisFailure.cancelled }
        try self.consent.validate(lease)
      }
      var failed = Set<HealthDataType>()
      while !pendingTypes.isEmpty {
        try validate()
        activeTypes = pendingTypes
        pendingTypes.removeAll()
        var batches: [HealthAnchorBatch] = []
        var failures: [HealthDataType: Date] = [:]
        for type in HealthDataType.allCases where activeTypes.contains(type) {
          try validate()
          do {
            let batch = try await client.changes(type: type,
              anchor: cache.state.anchors[type.rawValue], since: cache.state.syncStart)
            guard batch.type == type else { throw AnalysisFailure.invalidInput }
            batches.append(batch)
            failed.remove(type)
          } catch {
            failures[type] = clock()
            failed.insert(type)
          }
        }
        try validate()
        do { try await cache.commitRefresh(batches, failed: failures, validate: validate) }
        catch {
          if epoch == currentEpoch { lastFailure = .storageFailed }
          throw error
        }
      }
      lastFailure = failed.isEmpty ? nil : .readFailed
      if !failed.isEmpty { throw AnalysisFailure.readFailed }
    }
    syncTask = task
    try await task.value
  }
  // Keep assistance ephemeral. Never change the stored name, invent sets, or persist an AI label.
  @ObservationIgnored private var matchingTask: Task<Void, Never>?
  private var matchGeneration = UUID()
  private var assisted: [String: String] = [:]
  private var attempted = Set<String>()

  func clearMovementMatches() {
    matchGeneration = UUID()
    matchingTask?.cancel()
    matchingTask = nil
    assisted.removeAll()
    attempted.removeAll()
  }

  func matchMovements(using runtime: any OnDeviceModelRuntime) async {
    guard matchingTask == nil, processingAllowed, let lease = try? healthLease() else { return }
    let time = clock()
    let snapshot = cache.snapshot(window: .init(start: time.addingTimeInterval(-90 * 86400), end: time), at: time)
    guard snapshot.statuses.contains(where: { $0.type == .workout && $0.state == .samplesAvailable }) else { return }
    let names = snapshot.samples.filter { $0.type == .workout }.sorted { $0.start > $1.start }.compactMap(\.exerciseName)
    let current = matchGeneration
    let task = Task { @MainActor [weak self] in
      guard let self else { return }
      var budget = 2
      for name in names {
        guard budget > 0, !Task.isCancelled, current == self.matchGeneration else { return }
        guard self.attempted.insert(name).inserted, WorkoutLinker.match(name) == nil,
              !MovementNameMatcher.candidates(for: name).isEmpty else { continue }
        budget -= 1
        let result = try? await MovementNameMatcher.resolve(name, runtime: runtime)
        guard !Task.isCancelled, current == self.matchGeneration, self.processingAllowed,
          (try? self.consent.validate(lease)) != nil else { return }
        self.assisted[name] = result
      }
    }
    matchingTask = task
    await task.value
    if current == matchGeneration { matchingTask = nil }
  }

  private func matchingSnapshot(_ snapshot: HealthDataSnapshot) -> HealthDataSnapshot {
    guard !assisted.isEmpty else { return snapshot }
    var result = snapshot
    for i in result.samples.indices where result.samples[i].type == .workout {
      if let name = result.samples[i].exerciseName, let id = assisted[name] { result.samples[i].exerciseName = id }
    }
    return result
  }

  func localSnapshot(window: AnalysisWindow) throws -> HealthDataSnapshot {
    guard processingAllowed, consent.record(for: .healthData)?.isGranted == true else {
      return .disconnected(window: window, asOf: clock())
    }
    guard !cache.requiresReset else { throw AnalysisFailure.storageFailed }
    return matchingSnapshot(cache.snapshot(window: window, at: clock()))
  }
  func freshSnapshot(window: AnalysisWindow, timeZone: TimeZone) async throws -> HealthDataSnapshot
  {
    guard processingAllowed else { throw AnalysisFailure.cancelled }
    let requestEpoch = epoch
    guard window.start < window.end else { throw AnalysisFailure.invalidInput }
    guard consent.record(for: .healthData)?.isGranted == true else {
      return .disconnected(window: window, asOf: clock())
    }
    let lease = try healthLease()
    let preferred = try preferences()
    var samples: [HealthSample] = []
    var statuses: [HealthReadStatus] = []
    var activityFacts: [MetricFact] = []
    for type in HealthDataType.allCases {
      do {
        let current = try await client.samples(type: type, window: window)
        guard processingAllowed, epoch == requestEpoch else { throw AnalysisFailure.cancelled }
        try consent.validate(lease)
        if type == .steps || type == .activeEnergy {
          var facts = try await client.activityFacts(
            type: type, window: window, timeZone: timeZone,
            preferredSources: preferred.preferred(type))
          guard processingAllowed, epoch == requestEpoch else { throw AnalysisFailure.cancelled }
          try consent.validate(lease)
          for index in facts.indices {
            let sources = Set(facts[index].sources.map(\.identifier))
            facts[index].dependencies = current.filter {
              sources.contains($0.source.bundleIdentifier) && $0.start < facts[index].window.end
                && $0.end >= facts[index].window.start
            }.map { .init(kind: .healthSample, id: $0.id.uuidString, healthType: type) }
          }
          activityFacts += facts.filter { !$0.dependencies.isEmpty }
        }
        samples += current
        statuses.append(
          .init(
            type: type, state: current.isEmpty ? .noSamples : .samplesAvailable, queriedAt: clock())
        )
      } catch {
        guard processingAllowed, epoch == requestEpoch else { throw AnalysisFailure.cancelled }
        try consent.validate(lease)
        statuses.append(.init(type: type, state: .failed, queriedAt: clock(), failure: .readFailed))
      }
    }
    try consent.validate(lease)
    guard processingAllowed, epoch == requestEpoch else { throw AnalysisFailure.cancelled }
    return matchingSnapshot(.init(
      window: window, fetchedAt: clock(), isFresh: true,
      samples: samples.sorted { $0.id.uuidString < $1.id.uuidString },
      statuses: statuses, activityFacts: activityFacts))
  }
  func disconnectAndDelete() async throws {
    var failure: Error?
    do { try consent.revoke(.healthData, at: clock()) } catch { failure = error }
    stop()
    do { try cache.clear(syncStart: clock().addingTimeInterval(-90 * 86_400)) } catch {
      failure = failure ?? error
    }
    do { try clearSelections() } catch { failure = failure ?? error }
    for invalidator in invalidators {
      do { try invalidator.deleteHealthDependentData() } catch { failure = failure ?? error }
    }
    if let failure { throw failure }
  }
  private func healthLease() throws -> ConsentLease {
    guard processingAllowed else { throw AnalysisFailure.cancelled }
    guard !cache.requiresReset else { throw AnalysisFailure.storageFailed }
    guard client.isAvailable else { throw AnalysisFailure.unavailable }
    return try consent.lease(for: .healthData, version: LocalConsentStore.healthConsentVersion)
  }
  func setProcessingAllowed(_ allowed: Bool) {
    guard processingAllowed != allowed else { return }
    processingAllowed = allowed
    if !allowed { stop() }
  }
  private func stop() {
    clearMovementMatches()
    epoch = UUID()
    client.stopObserving()
    syncTask?.cancel()
    syncTask = nil
    activeTypes.removeAll()
    pendingTypes.removeAll()
  }
}
