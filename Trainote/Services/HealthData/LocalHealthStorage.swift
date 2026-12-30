import Foundation

/// Local reconstructible/imported state, explicitly excluded from system and JSON backups.
enum LocalHealthStorage {
  static var directory: URL {
    URL.applicationSupportDirectory.appendingPathComponent("HealthLocal", isDirectory: true)
  }
  static func prepare(_ directory: URL) throws {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    var directory = directory
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try directory.setResourceValues(values)
  }
  static func removeFileIfPresent(_ url: URL) throws {
    do {
      // Never recursively delete a directory that happens to occupy a file path.
      guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
        throw AnalysisFailure.storageFailed
      }
      try FileManager.default.removeItem(at: url)
    } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {}
  }
  static func write(_ data: Data, to url: URL) throws {
    try prepare(url.deletingLastPathComponent())
    try data.write(
      to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    var url = url
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try url.setResourceValues(values)
  }
}

struct HealthAnchorBatch: Equatable, Sendable {
  var type: HealthDataType
  var added: [HealthSample]
  var deletedIDs: [UUID]
  var newAnchor: Data
  var queriedAt: Date
}
struct HealthCacheState: Codable, Equatable, Sendable {
  var schemaVersion = 1
  /// The anchor predicate is fixed for this cache lifetime, including app restarts.
  var syncStart: Date
  var samples: [String: HealthSample] = [:]
  var anchors: [String: Data] = [:]
  var statuses: [String: HealthReadStatus] = [:]
}

@MainActor
final class HealthCacheStore {
  typealias Writer = (Data, URL) throws -> Void
  private let url: URL
  private let writer: Writer
  private(set) var state: HealthCacheState
  private(set) var requiresReset = false

  init(url: URL, syncStart: Date, allowExplicitReset: Bool = false,
       writer: @escaping Writer = LocalHealthStorage.write) throws {
    self.url = url
    self.writer = writer
    try LocalHealthStorage.prepare(url.deletingLastPathComponent())
    if FileManager.default.fileExists(atPath: url.path) {
      do {
        state = try JSONDecoder().decode(HealthCacheState.self, from: Data(contentsOf: url))
        guard state.schemaVersion == 1 else { throw AnalysisFailure.unsupportedVersion }
      } catch {
        guard allowExplicitReset else { throw error }
        // Do not overwrite unreadable data on startup. Keep disconnect and explicit
        // deletion available, but block further reads/sync until clear() succeeds.
        state = .init(syncStart: syncStart)
        requiresReset = true
      }
    } else {
      state = .init(syncStart: syncStart)
    }
  }
  private struct Update: Sendable {
    let next: HealthCacheState
    let payload: Data?
  }

  /// Stage one transaction for every type in a refresh. Only the last successful
  /// observation timestamp may advance in memory without rewriting the entire file.
  private nonisolated static func stage(
    _ original: HealthCacheState, batches: [HealthAnchorBatch], failed: [HealthDataType: Date]
  ) throws -> Update {
    var next = original
    var changed = false
    for batch in batches {
      guard batch.added.allSatisfy({
        $0.type == batch.type && $0.start <= $0.end && $0.value.map(\.isFinite) != false
      }) else { throw AnalysisFailure.invalidInput }
      for sample in batch.added where next.samples[sample.id.uuidString] != sample {
        next.samples[sample.id.uuidString] = sample
        changed = true
      }
      for id in batch.deletedIDs where next.samples[id.uuidString] != nil {
        next.samples.removeValue(forKey: id.uuidString)
        changed = true
      }
      if next.anchors[batch.type.rawValue] != batch.newAnchor {
        next.anchors[batch.type.rawValue] = batch.newAnchor
        changed = true
      }
    }
    if let latest = batches.map(\.queriedAt).max() {
      let cutoff = latest.addingTimeInterval(-90 * 86_400)
      var available = Set<HealthDataType>()
      var expired: [String] = []
      for (id, sample) in next.samples {
        if sample.end < cutoff { expired.append(id) }
        else { available.insert(sample.type) }
      }
      for id in expired {
        next.samples.removeValue(forKey: id)
        changed = true
      }
      for batch in batches {
        let key = batch.type.rawValue
        let status = HealthReadStatus(type: batch.type,
          state: available.contains(batch.type) ? .samplesAvailable : .noSamples,
          queriedAt: batch.queriedAt)
        if next.statuses[key]?.state != status.state { changed = true }
        next.statuses[key] = status
      }
    }
    for (type, date) in failed {
      if next.statuses[type.rawValue]?.state != .failed { changed = true }
      next.statuses[type.rawValue] = .init(
        type: type, state: .failed, queriedAt: date, failure: .readFailed)
    }
    return Update(next: next, payload: changed ? try JSONEncoder().encode(next) : nil)
  }

  private func apply(_ update: Update) throws {
    guard !requiresReset else { throw AnalysisFailure.storageFailed }
    if let data = update.payload { try writer(data, url) }
    state = update.next
  }

  func commit(_ batch: HealthAnchorBatch) throws {
    try apply(Self.stage(state, batches: [batch], failed: [:]))
  }

  func commitRefresh(_ batches: [HealthAnchorBatch], failed: [HealthDataType: Date],
                     validate: () throws -> Void) async throws {
    // No model objects cross actors. Revalidate consent and the session immediately
    // before writing, in case disconnect or withdrawal ran while encoding.
    let update = try await Task.detached(priority: .utility) { [state] in
      try Self.stage(state, batches: batches, failed: failed)
    }.value
    try Task.checkCancellation()
    try validate()
    try apply(update)
  }
  func snapshot(window: AnalysisWindow, at date: Date) -> HealthDataSnapshot {
    .init(
      window: window, fetchedAt: date, isFresh: false,
      samples: state.samples.values.filter { $0.start < window.end && $0.end >= window.start }
        .sorted { $0.id.uuidString < $1.id.uuidString },
      statuses: HealthDataType.allCases.map {
        state.statuses[$0.rawValue] ?? .init(type: $0, state: .unknown, queriedAt: date)
      })
  }
  func clear(syncStart: Date) throws {
    let next = HealthCacheState(syncStart: syncStart)
    try writer(JSONEncoder().encode(next), url)
    state = next
    requiresReset = false
  }
}
