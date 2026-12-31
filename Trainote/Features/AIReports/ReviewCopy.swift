import Foundation

/// Both report cards and home previews use the same values, without parsing model prose.
struct ReviewCopy {
  let input: ReportInput

  private func value(_ key: String) -> Double? {
    input.facts.first { $0.metric == "review." + key }?.value
  }

  private func number(_ key: String, digits: Int = 1) -> String {
    NutritionFormatting.number(value(key), fraction: digits)
  }

  private var status: String {
    let state = RecoveryState.allCases.first { value("systemic." + $0.rawValue) != nil } ?? .unknown
    return L10n.text("review.status.\(state.rawValue)")
  }

  private var muscle: String? {
    for muscle in MuscleID.allCases {
      let key = "readiness." + muscle.rawValue
      if value(key) != nil { return L10n.text("review.muscle", muscle.displayName, number(key, digits: 0)) }
    }
    return nil
  }

  var weekly: Bool { value("training") != nil }
  var available: Bool { weekly || value("today") != nil }
  var factsOnly: Bool { value("factsOnly") != nil }

  var lead: String {
    if let week = input.facts.first(where: { $0.metric == "review.training" })?.window {
      var style = Date.FormatStyle(date: .abbreviated, time: .omitted).locale(L10n.locale)
      style.timeZone = input.reviewTimeZone.flatMap(TimeZone.init(identifier:)) ?? .current
      let dates = week.start.formatted(style) + " – " + week.end.addingTimeInterval(-1).formatted(style)
      let energy = value("calories") == nil ? L10n.text("review.noData") : number("calories", digits: 0) + " kcal"
      return L10n.text("review.weekLead", dates, number("training"), energy)
    }
    var parts = [value("restricted") != nil ? L10n.text("review.limits") : status]
    if let muscle { parts.append(muscle) }
    if value("today") ?? 0 > 0 { parts.append(L10n.text("review.todayCount", number("today"))) }
    else if value("daysSinceTraining") != nil { parts.append(L10n.text("review.since", number("daysSinceTraining"))) }
    return parts.joined(separator: " · ")
  }

  func action(_ item: ReportRecommendation) -> String {
    let muscles = input.candidates.first { $0.actionID == item.actionID }?.muscleIDs.map(\.displayName) ?? []
    return ([ReportPresentation.recommendation(item.text)] + muscles).joined(separator: " · ")
  }

  var rows: [String] {
    var result = [String]()
    func add(_ key: String, label: String? = nil, unit: String = "") {
      guard value(key) != nil else { return }
      var row = [(label ?? L10n.text("review.\(key)")) + " " + number(key) + unit]
      if value(key + ".days") != nil { row.append(L10n.text("review.days", number(key + ".days"))) }
      if value(key + ".previous") != nil { row.append(L10n.text("review.previous", number(key + ".previous") + unit)) }
      if value(key + ".baseline") != nil { row.append(L10n.text("review.baseline", number(key + ".baseline") + unit)) }
      if value(key + ".change") != nil {
        row.append(L10n.text("review.activityChange", number(key + ".paired"), number(key + ".change") + unit))
      }
      result.append(row.joined(separator: " · "))
    }
    if weekly {
      result.append(L10n.text("review.work"))
      for key in ["training", "volume", "records", "external"] { add(key) }
      result.append(L10n.text("review.diet"))
      if value("calories") == nil { result.append(L10n.text("review.noData")) }
      for nutrient in NutrientKind.allCases { add(nutrient.rawValue, label: nutrient.title, unit: " " + nutrient.unit) }
      if value("goalDays") != nil {
        result.append(L10n.text("review.goal", number("goalDifference")) + " · " + L10n.text("review.days", number("goalDays")))
      }
      result.append(L10n.text("review.body"))
      let before = result.count
      add("weightDelta", unit: " kg")
      add("bodyFat", unit: "%")
      add("bodyFatDelta")
      add("waist", unit: " cm")
      add("waistDelta", unit: " cm")
      if result.count == before { result.append(L10n.text("review.noData")) }
      for phase in AnalysisOptions.Phase.allCases where value("phase." + phase.rawValue) != nil {
        result.append(L10n.text("phase.\(phase.rawValue)"))
      }
      result.append(L10n.text("review.recovery"))
      if value("restricted") != nil { result.append(L10n.text("review.limits")) }
      result.append(status)
      if let muscle { result.append(muscle) }
    }
    add("steps")
    add("activeEnergy", unit: " kcal")
    return result
  }
}

extension ReviewCopy {
  static func evidenceLabel(_ fact: MetricFact) -> String? {
    guard fact.metric.hasPrefix("review.") else { return nil }
    let path = fact.metric.split(separator: ".").dropFirst().map(String.init)
    guard let key = path.first else { return nil }
    let suffix = path.count > 1 ? path[1] : ""
    let name: String
    if let nutrient = NutrientKind(rawValue: key) {
      name = nutrient.title
    } else {
      switch key {
      case "readiness":
        return MuscleID(rawValue: suffix)?.displayName
      case "systemic":
        return RecoveryState(rawValue: suffix).map { L10n.text("review.status.\($0.rawValue)") }
      case "phase": return AnalysisOptions.Phase(rawValue: suffix).map { L10n.text("phase.\($0.rawValue)") }
      case "note": return WeeklyCoach.phrases[fact.metric] != nil ? L10n.text(fact.metric) : nil
      case "factsOnly": return L10n.text("analysis.factsOnly")
      case "restricted": return L10n.text("review.limits")
      case "today": return L10n.text("review.training")
      case "goalDays", "goalDifference": return L10n.text("review.goalLabel")
      case "daysSinceTraining": return L10n.text("review.sinceLabel")
      case "training", "volume", "records", "external", "steps", "activeEnergy", "weightDelta",
           "waist", "waistDelta", "bodyFat", "bodyFatDelta":
        name = L10n.text("review.\(key)")
      default: return nil
      }
    }
    switch suffix {
    case "days", "paired": return name + " · " + L10n.text("review.dayCount")
    case "previous": return name + " · " + L10n.text("review.prior")
    case "baseline": return name + " · " + L10n.text("review.mean")
    case "change": return name + " · " + L10n.text("review.delta")
    default: return name
    }
  }
}
