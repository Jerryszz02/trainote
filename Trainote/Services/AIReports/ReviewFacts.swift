import Foundation
import SwiftData

/// Date boundaries are local calendar boundaries. The data window is always half-open.
enum ReviewFacts {
  static func window(at date: Date, zone: TimeZone, weekly: Bool) -> AnalysisWindow {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = zone
    calendar.firstWeekday = 2
    calendar.minimumDaysInFirstWeek = 4
    let today = calendar.startOfDay(for: date)
    guard weekly else { return .init(start: today, end: date) }
    let end = calendar.dateInterval(of: .weekOfYear, for: date)!.start
    return .init(start: calendar.date(byAdding: .day, value: -7, to: end)!, end: end)
  }

  /// Match explicit descriptions only. The model never sees raw text, imperative sentences or numbers.
  static func topics(_ notes: [String]) -> [String] {
    let allowed = ["travel": "travel", "旅行": "travel", "出差": "travel", "late dinner": "lateMeal",
                   "晚餐较晚": "lateMeal", "deload": "deload", "减量周": "deload",
                   "rest day": "rest", "休息日": "rest", "疲惫": "tired", "tired": "tired"]
    return Set(notes.compactMap { allowed[$0.trimmed.lowercased()] }).sorted()
  }

  @MainActor
  static func make(context: ModelContext, input: AnalysisInput, trend: TrendResult,
                   recovery: RecoveryResult, period: AnalysisWindow, zone: TimeZone,
                   weekly: Bool, includeNotes: Bool) throws -> [MetricFact] {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = zone
    let end = period.end
    let start = period.start
    let earliest = cal.date(byAdding: .day, value: -28, to: start)!
    let workouts = try context.fetch(FetchDescriptor<Workout>(
      predicate: #Predicate { $0.startedAt < end })).filter { $0.status == .completed && ($0.endedAt ?? $0.startedAt) <= end }
    let food = try context.fetch(FetchDescriptor<FoodLogEntry>(
      predicate: #Predicate { $0.loggedAt >= earliest && $0.loggedAt < end }))
    let currentFood = food.filter { period.contains($0.loggedAt) }.sorted { $0.id.uuidString < $1.id.uuidString }
    let currentWorkouts = workouts.filter { period.contains($0.startedAt) }
    var results: [MetricFact] = []
    func append(_ key: String, _ value: Double?, _ unit: MetricUnit = .count,
                window: AnalysisWindow? = nil, records: [UUID] = [], health: [MetricFact] = []) {
      guard let value else { return }
      let metric = "review." + key
      let manual = records.sorted { $0.uuidString < $1.uuidString }.map {
        SourceDependency(kind: .manualRecord, id: $0.uuidString)
      }
      results.append(.init(id: metric, metric: metric, value: value, unit: unit, window: window ?? period,
        sources: health.isEmpty ? [.manual] : health.flatMap(\.sources),
        dependencies: manual + health.flatMap(\.dependencies)))
    }
    let history = input.goalHistory
    let trainingIDs = currentWorkouts.map(\.id)
    let foodIDs = currentFood.map(\.id)
    if weekly {
      let weeks = (0...4).map { offset in
        WeeklySummary(date: cal.date(byAdding: .day, value: -7 * offset, to: start)!,
                      workouts: workouts, food: food, calendar: cal)
      }
      let current = weeks[0]
      append("training", Double(current.trainingCount), records: trainingIDs)
      if current.completedSetCount > 0 { append("volume", current.volume, records: trainingIDs) }
      append("records", Double(current.personalRecords.count), records: trainingIDs)
      let ext = input.health.externalWorkouts.filter { period.contains($0.start) }
      if !ext.isEmpty {
        let references = ext.map { row in
          MetricFact(id: row.id.uuidString, metric: "workout", value: 1, unit: .count, window: period,
            sources: [row.source], dependencies: [.init(kind: .healthSample, id: row.id.uuidString, healthType: .workout)])
        }
        append("external", Double(ext.count), health: references)
      }
      let previousWindow = AnalysisWindow(start: weeks[1].interval.start, end: start)
      let baseline = AnalysisWindow(start: earliest, end: start)
      func comparison(_ key: String, _ read: (WeeklySummary) -> Double?) {
        let previous = weeks.dropFirst()
        let unit: MetricUnit = key == "calories" ? .kilocalories : .count
        append(key + ".previous", read(weeks[1]), unit, window: previousWindow)
        let usable = previous.compactMap(read)
        if usable.count == 4 { append(key + ".baseline", usable.reduce(0,+)/4, unit, window: baseline) }
      }
      comparison("training") { $0.trainingCount > 0 || $0.nutritionDays > 0 ? Double($0.trainingCount) : nil }
      comparison("volume") { $0.trainingCount > 0 ? $0.volume : nil }
      comparison("calories") { $0.averageCalories }
      let averages: [NutrientKind: Double?] = [.calories: current.averageCalories,
        .carbohydrates: current.averageCarbohydrates, .protein: current.averageProtein, .fat: current.averageFat]
      for key in NutrientKind.allCases {
        guard let value = averages[key] ?? nil else { continue }
        append(key.rawValue, value, key == .calories ? .kilocalories : .grams, records: foodIDs)
        append(key.rawValue + ".days", Double(current.daysByNutrient[key] ?? 0), records: foodIDs)
      }
      var differences = [Double]()
      let groups = Dictionary(grouping: currentFood, by: { cal.startOfDay(for: $0.loggedAt) })
      for date in groups.keys.sorted() {
        let rows = groups[date]!
        guard NutrientSources.common(rows).has(.calories),
          let goal = NutritionGoalHistory.targets(on: date, history: history, calendar: cal) else { continue }
        differences.append(NutritionMath.totals(of: rows).calories - goal.calories)
      }
      if !differences.isEmpty {
        append("goalDifference", differences.reduce(0,+) / Double(differences.count), .kilocalories,
               records: foodIDs + history.filter { $0.effectiveAt < end }.map(\.id))
        append("goalDays", Double(differences.count))
      }
      let points = trend.points.filter { period.contains($0.date) && $0.observedKilograms != nil }
        .sorted { $0.date < $1.date }
      if points.count >= 2, let a = points.first?.observedKilograms, let b = points.last?.observedKilograms {
        let ids = Set(points.flatMap(\.sampleIDs))
        let weights = input.weights.filter { ids.contains($0.id) }
        let sources = weights.map { row in
          MetricFact(id: row.id.uuidString, metric: "weight", value: row.kilograms, unit: .kilograms,
            window: period, sources: [row.source], dependencies: [
              .init(kind: row.source.kind == .healthKit ? .healthSample : .manualRecord,
                    id: row.id.uuidString, healthType: row.source.kind == .healthKit ? .bodyMass : nil)])
        }
        append("weightDelta", b-a, .kilograms, health: sources)
      }
      for row in input.preferences.options.periods where row.start < end && start < row.end {
        let key = "phase." + row.phase.rawValue
        if !results.contains(where: { $0.metric == "review." + key }) { append(key, 1, records: [row.id]) }
      }
      let measurements = input.preferences.options.measurements.filter { period.contains($0.date) }
        .sorted { $0.date < $1.date }
      for (key, path) in [("waist", \AnalysisOptions.Measurement.waist), ("bodyFat", \.bodyFat)] {
        let values = measurements.compactMap { $0[keyPath: path] }
        let unit: MetricUnit = key == "waist" ? .centimeters : .percent
        append(key, values.last, unit, records: measurements.map(\.id))
        if values.count > 1 { append(key + "Delta", values.last! - values.first!, unit, records: measurements.map(\.id)) }
      }
    } else {
      append("today", Double(currentWorkouts.count), records: trainingIDs)
      if let last = workouts.filter({ $0.startedAt < start }).max(by: { $0.startedAt < $1.startedAt }) {
        append("daysSinceTraining", Double(cal.dateComponents([.day], from: cal.startOfDay(for: last.startedAt),
          to: start).day ?? 0), records: [last.id])
      }
    }
    let relevant = recovery.muscles.filter { $0.hasPain || $0.hasMovementLimitation }
    if !relevant.isEmpty { append("restricted", Double(relevant.count)) }
    if let lowest = recovery.muscles.filter({ $0.score != nil }).min(by: { $0.score! < $1.score! }) {
      append("readiness." + lowest.muscleID.rawValue, lowest.score, .score)
    }
    let healthContext = input.health.facts.filter {
      $0.window.end >= earliest && ["sleep.duration", "restingHeartRate", "heartRateVariabilitySDNN"].contains($0.metric)
    }
    append("systemic." + recovery.systemicState.rawValue, 1, health: healthContext)
    if !input.allowsPersonalAdvice { append("factsOnly", 1) }
    for type in [HealthDataType.steps, .activeEnergy] {
      guard let summary = ActivityComparison.make(input: input, type: type, period: period, calendar: cal) else { continue }
      let unit: MetricUnit = type == .steps ? .count : .kilocalories
      append(type.rawValue, summary.mean, unit, health: summary.observed)
      append(type.rawValue + ".days", Double(summary.observed.count), health: summary.observed)
      if weekly, let change = summary.change {
        let span = AnalysisWindow(start: cal.date(byAdding: .day, value: -7, to: start)!, end: end)
        append(type.rawValue + ".change", change, unit, window: span, health: summary.observed + summary.previous)
        append(type.rawValue + ".paired", Double(summary.previous.count), window: span, health: summary.previous)
      }
    }
    if includeNotes {
      let notes = currentWorkouts.flatMap { [$0.notes] + $0.exercises.map(\.notes) } + currentFood.compactMap(\.notes)
      for tag in topics(notes) { append("note." + tag, 1, records: trainingIDs + foodIDs) }
    }
    return results
  }
}

extension ReviewFacts {
  static func weekKey(_ input: ReportInput, notes: Bool) throws -> String {
    struct Key: Encodable {
      var facts: [MetricFact]
      var versions: [String]
      var notes: Bool
      var goal: GoalDirection?
      var preferences: String?
      var zone: String?
      var actions: [String]
    }
    return try AnalysisFingerprint.digest(Key(
      facts: input.facts.filter { $0.metric.hasPrefix("review.") }.sorted { $0.id < $1.id },
      versions: input.calculationVersions + [OnDeviceReportPolicy.promptVersion],
      notes: notes, goal: input.goalDirection, preferences: input.reviewPreferences, zone: input.reviewTimeZone, actions: input.candidates.map {
        // Action IDs contain a timestamped snapshot fingerprint. Compare their semantics instead.
        $0.action.rawValue + "|" + $0.muscleIDs.map(\.rawValue).sorted().joined(separator: ",")
      }.sorted()))
  }
}

struct ActivityComparison {
  var mean: Double
  var change: Double?
  var observed: [MetricFact]
  var previous: [MetricFact]

  static func make(input: AnalysisInput, type: HealthDataType, period: AnalysisWindow,
                   calendar: Calendar) -> Self? {
    var cal = calendar
    cal.timeZone = TimeZone(identifier: input.calendarTimeZone) ?? calendar.timeZone
    let facts = input.health.facts.filter { $0.metric == type.rawValue && $0.value != nil }
    let observed = facts.filter { $0.window.start >= period.start && $0.window.end <= period.end }
    let sources = Set(observed.flatMap(\.sources).map(\.identifier))
    guard !observed.isEmpty, sources.count == 1 else { return nil }
    var previous = [MetricFact]()
    var differences = [Double]()
    for fact in observed {
      let start = cal.startOfDay(for: fact.window.start)
      guard let day = cal.date(byAdding: .day, value: -7, to: start),
        let prior = facts.first(where: {
          cal.startOfDay(for: $0.window.start) == day && Set($0.sources.map(\.identifier)) == sources
        }), let a = fact.value, let b = prior.value else { continue }
      previous.append(prior)
      differences.append(a - b)
    }
    return .init(mean: observed.compactMap(\.value).reduce(0, +) / Double(observed.count),
      change: differences.isEmpty ? nil : differences.reduce(0, +) / Double(differences.count),
      observed: observed, previous: previous)
  }
}
