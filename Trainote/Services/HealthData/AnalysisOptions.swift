import Foundation
import HealthKit

struct AnalysisOptions: Codable, Equatable, Sendable {
  enum Phase: String, CaseIterable, Codable, Sendable { case travel, illness, period, creatine }
  struct Period: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var phase: Phase
    var start: Date
    var end: Date
    var pause: Bool
  }
  struct Measurement: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var date: Date
    var waist: Double?
    var bodyFat: Double?
  }
  var periods: [Period] = []
  var measurements: [Measurement] = []
  var proteinFactor: Double?
  var fatFraction: Double?
  var sourceByType: [String: String] = [:]
  var unlinkedWorkouts: [UUID] = []

  func paused(at date: Date) -> Bool {
    periods.contains { $0.pause && $0.start <= date && date < $0.end }
  }
  var valid: Bool {
    (proteinFactor.map { (1...2.5).contains($0) } ?? true)
      && (fatFraction.map { (0.20...0.35).contains($0) } ?? true)
      && periods.count <= 1000 && Set(periods.map(\.id)).count == periods.count
      && periods.allSatisfy { $0.start < $0.end && $0.end.timeIntervalSince($0.start) <= 366 * 86400 }
      && measurements.count <= 10000 && Set(measurements.map(\.id)).count == measurements.count
      && measurements.allSatisfy {
        ($0.waist != nil || $0.bodyFat != nil) && ($0.waist.map { (20...300).contains($0) } ?? true)
          && ($0.bodyFat.map { (1...80).contains($0) } ?? true)
      }
      && sourceByType.allSatisfy { HealthDataType(rawValue: $0.key) != nil && (1...255).contains($0.value.count) }
      && unlinkedWorkouts.count <= 10000
  }
}

extension AnalysisPreferencesValue {
  var options: AnalysisOptions {
    get { analysisOptions ?? .init() }
    set { analysisOptions = newValue == .init() ? nil : newValue }
  }
  func preferred(_ type: HealthDataType) -> [String] {
    if let id = options.sourceByType[type.rawValue] { return [id] }
    return preferredHealthSourceIDs
  }
}

extension AnalysisInput {
  var allowsPersonalAdvice: Bool {
    guard let profile, profile.isActive, profile.isAdultGeneralFitness == true,
          let zone = TimeZone(identifier: calendarTimeZone) else { return false }
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = zone
    if let age = profile.ageYears ?? profile.birthYear.map({ calendar.component(.year, from: asOf) - $0 }),
       !TrendRules().formulaAgeRange.contains(age) { return false }
    if let height = profile.heightCentimeters, let weight = weights.filter({ $0.measuredAt <= asOf })
        .max(by: { $0.measuredAt < $1.measuredAt })?.kilograms,
       !TrendRules().generalFitnessBMI.contains(weight / pow(height / 100, 2)) { return false }
    return true
  }
}

enum WorkoutLinker {
  fileprivate static let index: [String: String] = {
    guard let url = Bundle.main.url(forResource: "ExerciseCatalog", withExtension: "json"),
          let data = try? Data(contentsOf: url),
          let catalog = try? JSONDecoder().decode(ExerciseCatalogDocument.self, from: data)
    else { return [:] }
    let pairs = catalog.exercises.flatMap { item in
      [item.nameEn, item.nameZh, item.id].map { ($0.trimmed.lowercased(), item.id) }
    }
    return Dictionary(grouping: pairs, by: { $0.0 }).compactMapValues {
      Set($0.map { $0.1 }).count == 1 ? $0.first?.1 : nil
    }
  }()
  static func match(_ name: String?) -> String? {
    guard let name, !name.trimmed.isEmpty else { return nil }
    return index[name.trimmed.lowercased()]
  }
  static func same(_ a: Date, _ b: Date, _ x: Date, _ y: Date) -> Bool {
    let shorter = min(b.timeIntervalSince(a), y.timeIntervalSince(x))
    let longer = max(b.timeIntervalSince(a), y.timeIntervalSince(x))
    return shorter > 0 && shorter >= longer * 0.8 &&
      min(b,y).timeIntervalSince(max(a,x)) >= longer * 0.8 &&
      abs(a.timeIntervalSince(x)) <= 300 && abs(b.timeIntervalSince(y)) <= 300
  }
  // Match a Watch activity to logged cardio only when the catalogue identifies its modality.
  // Generic durations and calisthenics are insufficient evidence of running or cycling.
  private static let cardioTypes: [String: HKWorkoutActivityType] = [
    "0685": .running, "0684": .running, "3656": .running,
    "2138": .cycling, "0798": .cycling, "2141": .elliptical,
    "3666": .walking, "2311": .stairClimbing, "2331": .elliptical
  ]

  static func compatible(_ local: AnalysisWorkout, _ sample: HealthSample) -> Bool {
    guard local.isCompleted, let end = local.endedAt, let code = sample.workoutActivityCode,
          same(local.startedAt, end, sample.start, sample.end) else { return false }
    if let exercise = match(sample.exerciseName) {
      if let modality = cardioTypes[exercise], modality.rawValue != code { return false }
      return local.exercises.contains { $0.sourceExerciseID == exercise }
    }
    if !local.exercises.isEmpty && local.exercises.allSatisfy({ $0.trackingMode == "cardio" }) {
      return local.exercises.allSatisfy { cardioTypes[$0.sourceExerciseID]?.rawValue == code }
    }
    let strength = [HKWorkoutActivityType.traditionalStrengthTraining, .functionalStrengthTraining]
    if strength.contains(where: { $0.rawValue == code }) {
      return local.exercises.contains { ["strength", "repetitions"].contains($0.trackingMode) }
    }
    return false
  }

  static func reconcile(_ samples: [HealthSample], local: [AnalysisWorkout],
                        preferred: [String], unlinked: [UUID]) -> [ExternalWorkoutSummary] {
    var retained: [HealthSample] = []
    var results: [ExternalWorkoutSummary] = []
    let excluded = Set(unlinked)
    var seen = Set<UUID>()
    let ordered = samples.sorted {
      let a = preferred.firstIndex(of: $0.source.bundleIdentifier) ?? Int.max
      let b = preferred.firstIndex(of: $1.source.bundleIdentifier) ?? Int.max
      return a == b ? $0.id.uuidString < $1.id.uuidString : a < b
    }
    for sample in ordered where seen.insert(sample.id).inserted {
      let matches = local.filter { compatible($0, sample) }.map(\.id)
      let peers = retained.filter {
        $0.source != sample.source && $0.workoutActivityCode != nil &&
        $0.workoutActivityCode == sample.workoutActivityCode &&
        same($0.start, $0.end, sample.start, sample.end)
      }.map(\.id)
      let linked = excluded.contains(sample.id) ? nil : (matches.count == 1 ? matches.first : peers.first)
      if linked == nil { retained.append(sample) }
      results.append(.init(id: sample.id, start: sample.start, end: sample.end,
        activityCode: sample.workoutActivityCode, source: sample.source.dataSource,
        possibleDuplicateIDs: (matches + peers).sorted { $0.uuidString < $1.uuidString },
        matchedExerciseID: match(sample.exerciseName), linkedTo: linked))
    }
    return results
  }
}

/// A constrained second pass for specific movement names. Generic activity types, numbers,
/// unknown words and very ambiguous matches never enter inference.
enum MovementNameMatcher {
  struct Choice: Equatable {
    let id: String
    let name: String
  }

  static func candidates(for name: String) -> [Choice] {
    let text = name.trimmed.lowercased()
    guard text.count <= 60, text.count >= 3, WorkoutLinker.match(text) == nil,
      text.allSatisfy({ $0.isLetter || $0 == " " || $0 == "-" }) else { return [] }
    let chinese = text.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) }
    func words(_ string: String) -> Set<String> {
      if chinese { return Set(string.filter(\.isLetter).map(String.init)) }
      return Set(string.split(whereSeparator: { !$0.isLetter }).map(String.init))
    }
    let query = words(text)
    guard query.count >= 2 else { return [] }
    var ranked: [(Choice, Int)] = []
    for (title, id) in WorkoutLinker.index {
      let tokens = words(title)
      guard query.isSubset(of: tokens) else { continue }
      ranked.append((Choice(id: id, name: title), tokens.count - query.count))
    }
    let sorted = ranked.sorted { $0.1 == $1.1 ? $0.0.id < $1.0.id : $0.1 < $1.1 }
    guard let best = sorted.first, best.1 == 0, sorted.filter({ $0.1 == 0 }).count == 1 else { return [] }
    return sorted.prefix(6).map(\.0)
  }

  static func resolve(_ name: String, runtime: any OnDeviceModelRuntime) async throws -> String? {
    if let exact = WorkoutLinker.match(name) { return exact }
    let options = candidates(for: name)
    guard !options.isEmpty else { return nil }
    let ids = options.map(\.id)
    let grammar = "root ::= " + (ids + ["unknown"]).map { "\"\($0)\"" }.joined(separator: " | ")
    let prompt = """
    <|im_start|>system
    Match the movement to one exact equivalent exercise. Return its ID or unknown. Never infer missing equipment, angle or variation. /no_think
    <|im_end|>
    <|im_start|>user
    \(name.trimmed.lowercased())
    \(options.map { $0.id + " " + $0.name }.joined(separator: "\n"))
    <|im_end|>
    <|im_start|>assistant
    <think>

    </think>

    """
    let selection = try await runtime.generate(prompt: prompt, grammar: grammar, maximumTokens: 16).trimmed
    try Task.checkCancellation()
    guard ids.contains(selection), let selected = options.first(where: { $0.id == selection }),
      options.first == selected else { return nil }
    return selection
  }
}
