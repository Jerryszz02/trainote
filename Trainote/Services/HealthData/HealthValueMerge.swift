import Foundation

/// Loss-aware, value-only normalization. Does not copy health values into manual persistence.
enum HealthValueMerge {
  static func weights(
    manual: [ManualWeightValue], health: HealthDataSnapshot,
    preferences: AnalysisPreferencesValue
  ) -> [WeightSample] {
    var values = manual.map {
      WeightSample(
        id: $0.id, measuredAt: $0.measuredAt, kilograms: $0.kilograms,
        timeZoneIdentifier: $0.timeZoneIdentifier, source: .manual)
    }
    let available = !health.statuses.contains {
      $0.type == .bodyMass && [.failed, .noSamples, .disconnected, .unavailable].contains($0.state)
    }
    values += health.samples.compactMap { sample in
      guard available, sample.type == .bodyMass, let value = sample.value, value.isFinite, value > 0 else {
        return nil
      }
      return .init(
        id: sample.id, measuredAt: sample.start, kilograms: value,
        timeZoneIdentifier: sample.timeZoneIdentifier ?? "UTC", source: sample.source.dataSource)
    }
    return values.map { value in
      var copy = value
      copy.isUserSelected = preferences.weightSelections.contains {
        $0.sampleID == value.id && $0.source == value.source
          && $0.localDate
            == AnalysisFingerprint.localDate(
              value.measuredAt,
              timeZone: TimeZone(identifier: $0.timeZoneIdentifier) ?? TimeZone(secondsFromGMT: 0)!)
      }
      return copy
    }.sorted { lhs, rhs in
      lhs.measuredAt == rhs.measuredAt
        ? lhs.id.uuidString < rhs.id.uuidString : lhs.measuredAt < rhs.measuredAt
    }
  }

  static func summary(
    _ snapshot: HealthDataSnapshot, timeZone: TimeZone,
    preferredSources: [String], localWorkouts: [AnalysisWorkout] = [],
    options: AnalysisOptions = .init()
  ) -> HealthSummary {
    func priority(_ type: HealthDataType) -> [String] {
      options.sourceByType[type.rawValue].map { [$0] } ?? preferredSources
    }
    let unavailable = Set(snapshot.statuses.filter {
      [.failed, .disconnected, .unavailable, .noSamples].contains($0.state)
    }.map(\.type))
    let samples = snapshot.samples.filter { !unavailable.contains($0.type) }.sorted { $0.id.uuidString < $1.id.uuidString }
    var facts = snapshot.activityFacts.filter { fact in
      !unavailable.contains { $0.rawValue == fact.metric }
    }
    let sleep = samples.filter { $0.type == .sleep && $0.sleepStage?.isAsleep == true }
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = timeZone
    // Split at local noon before assigning nights, so overlapping stages cannot cross buckets.
    let nights = splitIntervals(
      sleep, window: snapshot.window, calendar: calendar, grouping: .sleepNight)
    for night in nights.keys.sorted() {
      let all = nights[night]!
      let selected = selectSource(all, preferred: priority(.sleep))
      guard let first = selected.first else { continue }
      let intervals = selected.map { AnalysisWindow(start: $0.start, end: $0.end) }
      let duration = unionDuration(intervals)
      var fact = makeFact(
        metric: "sleep.duration", suffix: night, value: duration,
        unit: .seconds, samples: selected, window: snapshot.window)
      fact.sources = [first.source.dataSource]
      if Set(all.map { $0.source.bundleIdentifier }).count > 1 {
        fact.quality.append(.sourceConflict)
      }
      facts.append(fact)
    }
    for type in [HealthDataType.restingHeartRate, .heartRateVariabilitySDNN] {
      let groups = Dictionary(grouping: samples.filter { $0.type == type && $0.value != nil }) {
        sample in
        [
          AnalysisFingerprint.localDate(sample.start, timeZone: timeZone),
          sample.source.bundleIdentifier,
          sample.source.productType ?? "unknown", sample.definition ?? "unknown",
          sample.measurementContext ?? "unspecified",
        ].joined(separator: "|")
      }
      for key in groups.keys.sorted() {
        let group = groups[key]!
        let values = group.compactMap(\.value).filter(\.isFinite)
        guard !values.isEmpty else { continue }
        facts.append(
          makeFact(
            metric: type.rawValue, suffix: key,
            value: values.reduce(0, +) / Double(values.count), unit: group[0].unit,
            samples: group, window: snapshot.window))
      }
    }
    // Local cache fallback uses one source per day and maximum overlapping density, never all-source sums.
    // Fresh snapshots use HealthKit statistics instead (including when statistics return no data).
    if !snapshot.isFresh && snapshot.activityFacts.isEmpty {
      for type in [HealthDataType.steps, .activeEnergy] {
        let groups = splitIntervals(
          samples.filter { $0.type == type }, window: snapshot.window,
          calendar: calendar, grouping: .activityDay)
        for day in groups.keys.sorted() {
          let chosen = selectSource(groups[day]!, preferred: priority(type))
          let total = nonOverlappingActivity(chosen)
          var fact = makeFact(
            metric: type.rawValue, suffix: day, value: total,
            unit: type == .steps ? .count : .kilocalories,
            samples: chosen, window: snapshot.window)
          fact.quality = [.estimated]
          if Set(groups[day]!.map { $0.source.bundleIdentifier }).count > 1 {
            fact.quality.append(.sourceConflict)
          }
          facts.append(fact)
        }
      }
    }
    let external = samples.filter { $0.type == .workout }
    let workouts = WorkoutLinker.reconcile(external, local: localWorkouts,
      preferred: priority(.workout), unlinked: options.unlinkedWorkouts)
    let linked = workouts.filter { $0.linkedTo != nil }
    return .init(
      window: snapshot.window, facts: facts.sorted { $0.id < $1.id },
      externalWorkouts: workouts.filter { $0.linkedTo == nil },
      linkedWorkouts: linked.isEmpty ? nil : linked,
      statuses: snapshot.statuses.sorted { $0.type.rawValue < $1.type.rawValue })
  }

  private enum IntervalGrouping { case sleepNight, activityDay }

  /// Slices retain their original sample IDs and source dependencies. Activity quantities are
  /// apportioned using the original elapsed-time density, before any clipping or deduplication.
  private static func splitIntervals(
    _ samples: [HealthSample], window: AnalysisWindow, calendar: Calendar,
    grouping: IntervalGrouping
  ) -> [String: [HealthSample]] {
    guard window.start < window.end else { return [:] }
    var groups: [String: [HealthSample]] = [:]
    for sample in samples where sample.start < sample.end {
      if grouping == .activityDay && sample.value.map({ $0.isFinite && $0 >= 0 }) != true {
        continue
      }
      var cursor = max(sample.start, window.start)
      let end = min(sample.end, window.end)
      while cursor < end {
        guard let day = calendar.dateInterval(of: .day, for: cursor) else { break }
        let boundary: Date
        let label: Date
        switch grouping {
        case .activityDay:
          boundary = day.end
          label = day.start
        case .sleepNight:
          guard let noon = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: day.start),
            let nextNoon = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: day.end)
          else { return groups }
          boundary = cursor < noon ? noon : nextNoon
          label = boundary  // A noon-to-noon night is named for the day on which it ends.
        }
        let sliceEnd = min(end, boundary)
        guard sliceEnd > cursor else { break }
        var slice = sample
        slice.start = cursor
        slice.end = sliceEnd
        if grouping == .activityDay, let value = sample.value {
          slice.value =
            value / sample.end.timeIntervalSince(sample.start) * sliceEnd.timeIntervalSince(cursor)
        }
        let dayLabel = AnalysisFingerprint.localDate(label, timeZone: calendar.timeZone)
        groups[dayLabel, default: []].append(slice)
        cursor = sliceEnd
      }
    }
    return groups
  }

  static func selectSource(_ samples: [HealthSample], preferred: [String]) -> [HealthSample] {
    let sources = Set(samples.map { $0.source.bundleIdentifier }).sorted {
      let a = preferred.firstIndex(of: $0) ?? Int.max
      let b = preferred.firstIndex(of: $1) ?? Int.max
      return a == b ? $0 < $1 : a < b
    }
    guard let source = sources.first else { return [] }
    return samples.filter { $0.source.bundleIdentifier == source }
  }
  static func unionDuration(_ windows: [AnalysisWindow]) -> Double {
    let sorted = windows.sorted { $0.start < $1.start }
    guard var current = sorted.first else { return 0 }
    var total = 0.0
    for interval in sorted.dropFirst() {
      if interval.start <= current.end {
        current.end = max(current.end, interval.end)
      } else {
        total += current.end.timeIntervalSince(current.start)
        current = interval
      }
    }
    return total + current.end.timeIntervalSince(current.start)
  }
  static func nonOverlappingActivity(_ samples: [HealthSample]) -> Double {
    let valid = samples.filter {
      $0.end > $0.start && $0.value.map { $0.isFinite && $0 >= 0 } == true
    }
    let times = Set(valid.flatMap { [$0.start, $0.end] }).sorted()
    guard times.count > 1 else { return 0 }
    return zip(times, times.dropFirst()).reduce(0) { result, interval in
      let density =
        valid.filter { $0.start <= interval.0 && $0.end >= interval.1 }
        .map { $0.value! / $0.end.timeIntervalSince($0.start) }.max() ?? 0
      return result + density * interval.1.timeIntervalSince(interval.0)
    }
  }
  static func makeFact(
    metric: String, suffix: String, value: Double?, unit: MetricUnit,
    samples: [HealthSample], window: AnalysisWindow
  ) -> MetricFact {
    let observedWindow = AnalysisWindow(
      start: max(samples.map(\.start).min() ?? window.start, window.start),
      end: min(samples.map(\.end).max() ?? window.end, window.end))
    return .init(
      id: "health.\(metric).\(suffix)", metric: metric, value: value, unit: unit,
      window: observedWindow,
      sources: Array(Set(samples.map { $0.source.dataSource })).sorted {
        $0.identifier < $1.identifier
      },
      dependencies: samples.map {
        .init(kind: .healthSample, id: $0.id.uuidString, healthType: $0.type)
      }
      .sorted { $0.id < $1.id })
  }
}
