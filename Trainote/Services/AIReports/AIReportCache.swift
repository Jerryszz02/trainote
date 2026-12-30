import Foundation

struct AIReportContent: Codable, Equatable, Identifiable {
  var report: ReportResult
  var input: ReportInput
  var dependsOnHealth: Bool
  var id: String { report.reportID }
  func isExpired(at date: Date) -> Bool { report.validUntil <= date }
}

@MainActor
final class AIReportCache: HealthDerivedDataInvalidating {
  private struct State: Codable { var version = 1; var reports: [String: AIReportContent] = [:] }
  static let byteLimit = 4 * 1024 * 1024
  private static let countLimit = 20
  private var state: State
  private let url: URL
  private let writer: HealthCacheStore.Writer
  init(url: URL, allowHealthHistory: Bool, writer: @escaping HealthCacheStore.Writer = LocalHealthStorage.write) throws {
    self.url = url
    self.writer = writer
    try LocalHealthStorage.prepare(url.deletingLastPathComponent())
    if FileManager.default.fileExists(atPath: url.path) {
      // Earlier versions capped only the count. Recover bounded legacy files without
      // accepting arbitrary-sized input, and make the next read obey the same ceiling.
      let handle = try FileHandle(forReadingFrom: url)
      defer { try? handle.close() }
      let recoveryLimit = 2 * Self.byteLimit
      let bytes = try handle.read(upToCount: recoveryLimit + 1) ?? Data()
      guard bytes.count <= recoveryLimit else { throw AIReportFailure.storage }
      state = try AIReportPolicy.decoder().decode(State.self, from: bytes)
      guard state.version == 1, state.reports.count <= Self.countLimit else { throw AIReportFailure.storage }
      if bytes.count > Self.byteLimit {
        var recovered = state
        let data = try Self.boundedData(&recovered, keeping: nil)
        try writer(data, url)
        state = recovered
      }
    } else { state = .init() }
    if !allowHealthHistory && state.reports.values.contains(where: \.dependsOnHealth) {
      try deleteHealthDependentData()
    }
  }
  static func key(_ input: ReportInput, model: String = AIReportPolicy.model,
    promptVersion: String = AIReportPolicy.promptVersion) throws -> String {
    let data: Data
    if model == OnDeviceReportPolicy.model {
      try ReportWireInput.validateLocal(input)
      data = try AIReportPolicy.encoder().encode(input)
    } else {
      data = try AIReportPolicy.encoder().encode(ReportWireInput(input))
    }
    return AIReportPolicy.digest(data + Data("|\(model)|\(promptVersion)".utf8))
  }
  func current(_ input: ReportInput, now: Date) throws -> AIReportContent? {
    guard let content = state.reports[try Self.key(input)] else { return nil }
    // Revalidate persisted content against fresh facts, not the saved snapshot.
    guard (try? ReportResultValidator.validate(content.report, input: input, now: now)) != nil else { return nil }
    return content
  }
  func currentOnDevice(_ input: ReportInput, now: Date) throws -> AIReportContent? {
    guard let content = state.reports[try Self.key(input, model: OnDeviceReportPolicy.model,
      promptVersion: OnDeviceReportPolicy.promptVersion)],
      (try? ReportResultValidator.validateOnDevice(content.report, input: input, now: now)) != nil
    else { return nil }
    return content
  }
  // Always retain the newly generated report ahead of older entries with tied timestamps.
  // All edits happen on a copy until the atomic write succeeds.
  private static func boundedData(_ next: inout State, keeping key: String?) throws -> Data {
    let evictionOrder = next.reports.keys.filter { $0 != key }.sorted { lhs, rhs in
      let a = next.reports[lhs]!.report.generatedAt
      let b = next.reports[rhs]!.report.generatedAt
      return a == b ? lhs < rhs : a < b
    }
    var evict = evictionOrder.makeIterator()
    while true {
      if next.reports.count <= countLimit {
        let data = try AIReportPolicy.encoder().encode(next)
        if data.count <= byteLimit { return data }
      }
      guard let victim = evict.next() else { throw AIReportFailure.storage }
      next.reports.removeValue(forKey: victim)
    }
  }
  func save(_ content: AIReportContent) throws {
    guard !content.report.isLocalFallback else { return }
    var next = state
    try ReportResultValidator.validateStored(content.report, input: content.input, now: content.report.generatedAt)
    let key = try Self.key(content.input, model: content.report.model,
      promptVersion: content.report.promptVersion)
    next.reports[key] = content
    let data = try Self.boundedData(&next, keeping: key)
    try writer(data, url)
    state = next
  }
  func history() -> [AIReportContent] {
    state.reports.values.filter {
      // History may be expired; validate at generation time before exposing persisted text.
      (try? ReportResultValidator.validateStored($0.report, input: $0.input, now: $0.report.generatedAt)) != nil
    }.sorted { $0.report.generatedAt > $1.report.generatedAt }
  }
  func deleteHealthDependentData() throws {
    state.reports = state.reports.filter { !$0.value.dependsOnHealth }
    try writer(AIReportPolicy.encoder().encode(state), url)
  }
  func deleteAll() throws {
    state = .init() // Fail closed in memory, even when disk deletion must be retried.
    try writer(AIReportPolicy.encoder().encode(state), url)
  }
  func delete(reportID: String) throws {
    var next = state
    next.reports = next.reports.filter { $0.value.id != reportID }
    try writer(AIReportPolicy.encoder().encode(next), url)
    state = next
  }
}
