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
  private static let index: [String: String] = {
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
  static func compatible(_ local: AnalysisWorkout, _ sample: HealthSample) -> Bool {
    guard local.isCompleted, let end = local.endedAt, let code = sample.workoutActivityCode,
          same(local.startedAt, end, sample.start, sample.end) else { return false }
    let strength = [HKWorkoutActivityType.traditionalStrengthTraining, .functionalStrengthTraining]
    if strength.contains(where: { $0.rawValue == code }) {
      return local.exercises.contains { ["strength", "repetitions"].contains($0.trackingMode) }
    }
    if let id = match(sample.exerciseName) { return local.exercises.contains { $0.sourceExerciseID == id } }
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
