import Foundation

enum OnDeviceReportPolicy {
  // The identity is also the cache namespace; changing weights or prompts invalidates current results.
  static let model = "qwen3-0.6b-c1899de-Q4_K_M-llama-b11912"
  static let promptVersion = "on-device-selection-v1"
  static let maximumTokens = 256
  static let maximumPromptBytes = 12_000
  static let maximumFacts = 20
}

/// A bounded, value-only selection task. Notes, source identifiers and raw samples stay outside it.
struct OnDeviceReportRequest {
  let input: ReportInput
  let facts: [MetricFact]
  let candidates: [RecommendationCandidate]
  let prompt: String
  let grammar: String

  init(_ input: ReportInput, maximumFacts: Int = OnDeviceReportPolicy.maximumFacts) throws {
    try ReportWireInput.validateLocal(input)
    self.input = input
    candidates = input.candidates.filter { input.reportType != .trend || $0.action == .reviewNutrition }
      .sorted { $0.actionID < $1.actionID }
    let reasons = Set(candidates.flatMap(\.reasonFactIDs))
    guard (1...OnDeviceReportPolicy.maximumFacts).contains(maximumFacts) else { throw AIReportFailure.invalidInput }
    func belongsToScope(_ fact: MetricFact) -> Bool {
      // Trend reports never offer unrelated recovery facts, even when the record is sparse.
      input.reportType != .trend || ["weight.", "diet.", "energy.", "recommendation.goal."].contains { fact.metric.hasPrefix($0) }
    }
    let highlights = ReportFactSelection.highlights(input).filter(belongsToScope)
    // Keep every candidate's evidence, then one recent summary per metric. Never cut a reason set.
    let summaries = Dictionary(grouping: ReportFactSelection.facts(input).filter(belongsToScope), by: \.metric)
      .values.compactMap { values in
        values.sorted {
          if $0.window.end != $1.window.end { return $0.window.end > $1.window.end }
          if $0.metric == "recovery.readiness", let a = $0.value, let b = $1.value, a != b { return a < b }
          return $0.id < $1.id
        }.first
      }.sorted { $0.id < $1.id }
    var chosen = input.facts.filter { reasons.contains($0.id) }.sorted { $0.id < $1.id }
    guard chosen.count <= maximumFacts else { throw AIReportFailure.invalidInput }
    for fact in highlights + summaries where !chosen.contains(where: { $0.id == fact.id }) {
      if chosen.count < maximumFacts { chosen.append(fact) }
    }
    facts = chosen
    let aliases = Dictionary(uniqueKeysWithValues: chosen.enumerated().map { ($0.element.id, "f\($0.offset)") })
    let factRows: [[String: Any]] = chosen.enumerated().map { index, fact in
      ["id": "f\(index)", "metric": fact.metric, "value": fact.value as Any? ?? NSNull(),
       "unit": fact.unit.rawValue, "quality": fact.quality.map(\.rawValue)]
    }
    let actionRows: [[String: Any]] = try candidates.enumerated().map { index, candidate in
      ["id": "a\(index)", "action": candidate.action.rawValue,
       "facts": try candidate.reasonFactIDs.map { id -> String in
         guard let alias = aliases[id] else { throw AIReportFailure.invalidInput }
         return alias
       }]
    }
    let payload: [String: Any] = ["scope": input.reportType.rawValue, "facts": factRows,
      "actions": actionRows, "missing": input.missingData]
    let json = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys, .withoutEscapingSlashes])
    let text = String(decoding: json, as: UTF8.self)
    prompt = """
    <|im_start|>system
    Select useful facts and approved actions for a fitness report. Return only JSON with factIDs and actionIDs, each at most 3 unique IDs. Prioritize pain, limitations, poor recovery and missing evidence before routine positive facts. Match the report scope. Unknown is not zero; uncertain facts remain uncertain. Select only IDs from the supplied lists. Actions are already approved by code; do not create actions, numbers or advice. If no relevant item exists, return an empty array. /no_think
    <|im_end|>
    <|im_start|>user
    \(text)
    <|im_end|>
    <|im_start|>assistant
    <think>

    </think>

    """
    guard prompt.utf8.count <= OnDeviceReportPolicy.maximumPromptBytes else { throw AIReportFailure.invalidInput }
    func arrayRule(_ name: String, ids: [String]) -> String {
      guard !ids.isEmpty else { return "\(name) ::= \"[\" ws \"]\"" }
      let values = ids.map { "\"\\\"\($0)\\\"\"" }.joined(separator: " | ")
      return "\(name)-id ::= \(values)\n\(name) ::= \"[\" ws (\(name)-id (ws \",\" ws \(name)-id (ws \",\" ws \(name)-id)?)?)? ws \"]\""
    }
    grammar = """
    root ::= "{" ws "\\\"factIDs\\\"" ws ":" ws facts ws "," ws "\\\"actionIDs\\\"" ws ":" ws actions ws "}" ws
    ws ::= [ \\t\\n\\r]*
    \(arrayRule("facts", ids: chosen.indices.map { "f\($0)" }))
    \(arrayRule("actions", ids: candidates.indices.map { "a\($0)" }))
    """
  }

  func result(from output: String, now: Date) throws -> ReportResult {
    let data = Data(output.utf8)
    guard data.count <= 4096,
      let value = try JSONSerialization.jsonObject(with: data) as? [String: Any],
      Set(value.keys) == ["factIDs", "actionIDs"],
      let factIDs = value["factIDs"] as? [String], let actionIDs = value["actionIDs"] as? [String],
      factIDs.count <= 3, actionIDs.count <= 3,
      Set(factIDs).count == factIDs.count, Set(actionIDs).count == actionIDs.count
    else { throw AIReportFailure.invalidResponse }
    let factMap = Dictionary(uniqueKeysWithValues: facts.enumerated().map { ("f\($0.offset)", $0.element) })
    let actionMap = Dictionary(uniqueKeysWithValues: candidates.enumerated().map { ("a\($0.offset)", $0.element) })
    let observations = try factIDs.map { alias -> ReportObservation in
      guard let fact = factMap[alias] else { throw AIReportFailure.invalidResponse }
      return .init(text: ReportText.observation(fact), evidenceIDs: [fact.id])
    }
    let recommendations = try actionIDs.map { alias -> ReportRecommendation in
      guard let candidate = actionMap[alias] else { throw AIReportFailure.invalidResponse }
      return .init(text: ReportText.action(candidate.action), actionID: candidate.actionID)
    }
    let result = ReportResult(reportID: UUID().uuidString, inputFingerprint: input.inputFingerprint,
      model: OnDeviceReportPolicy.model, promptVersion: OnDeviceReportPolicy.promptVersion,
      summary: ReportText.summary(input), observations: observations, recommendations: recommendations,
      generatedAt: now, validUntil: min(now.addingTimeInterval(AIReportPolicy.reportLifetime),
        input.asOf.addingTimeInterval(AIReportPolicy.maximumInputAge)), isLocalFallback: false)
    try ReportResultValidator.validateOnDevice(result, input: input, now: now)
    return result
  }
}

struct OnDeviceReportGenerator: ReportGenerating {
  let runtime: any OnDeviceModelRuntime
  var clock: @Sendable () -> Date = { .now }

  func generate(_ input: ReportInput) async throws -> ReportResult {
    try Task.checkCancellation()
    var request = try OnDeviceReportRequest(input)
    let output: String
    do {
      output = try await runtime.generate(prompt: request.prompt, grammar: request.grammar,
        maximumTokens: OnDeviceReportPolicy.maximumTokens)
    } catch OnDeviceRuntimeError.inputTooLong {
      // One bounded retry may remove optional summaries, never candidate reasons.
      // If the required evidence itself does not fit, construction fails back to rules.
      try Task.checkCancellation()
      request = try OnDeviceReportRequest(input, maximumFacts: 12)
      output = try await runtime.generate(prompt: request.prompt, grammar: request.grammar,
        maximumTokens: OnDeviceReportPolicy.maximumTokens)
    }
    try Task.checkCancellation()
    var result = try request.result(from: output, now: clock())
    result.coach = try? await WeeklyCoach.compose(input, runtime: runtime)
    try Task.checkCancellation()
    try ReportResultValidator.validateOnDevice(result, input: input, now: clock())
    return result
  }
}

/// The grammar allows one or two independent sentences. Only the corresponding localization
/// keys are persisted, so changing languages cannot change the evidence or invent new claims.
enum WeeklyCoach {
  static let phrases = [
    "review.coach.record": "A personal record stands out in your training log.",
    "review.coach.consistent": "Your meal log covers the whole week.",
    "review.coach.more": "You logged more workouts than the week before.",
    "review.coach.less": "You logged fewer workouts than the week before.",
    "review.coach.partial": "Your energy average covers only part of the week.",
    "review.coach.focus": "Pain or limited movement stands out in your log.",
    "review.note.travel": "Your notes mention travel.",
    "review.note.lateMeal": "You noted a late dinner.",
    "review.note.deload": "You described a lighter training week.",
    "review.note.rest": "You marked a rest day in your notes.",
    "review.note.tired": "You noted feeling tired."
  ]

  static func allowed(_ input: ReportInput) -> [String] {
    func value(_ key: String) -> Double? { input.facts.first { $0.metric == "review." + key }?.value }
    guard input.reportType == .weekly, value("factsOnly") == nil, let count = value("training") else { return [] }
    if value("restricted") != nil { return ["review.coach.focus"] }
    var keys = [String]()
    if value("records") ?? 0 > 0 { keys.append("review.coach.record") }
    if let prior = value("training.previous"), prior != count {
      keys.append(count > prior ? "review.coach.more" : "review.coach.less")
    }
    if let days = value("calories.days"), days > 0 {
      keys.append(days == 7 ? "review.coach.consistent" : "review.coach.partial")
    }
    for key in phrases.keys.sorted() where key.hasPrefix("review.note.") && input.facts.contains(where: { $0.metric == key }) {
      keys.append(key)
    }
    return keys
  }

  static func valid(_ keys: [String], input: ReportInput) -> Bool {
    let allowed = allowed(input)
    return (1...2).contains(keys.count) && Set(keys).count == keys.count && keys.allSatisfy(allowed.contains)
  }

  static func compose(_ input: ReportInput, runtime: any OnDeviceModelRuntime) async throws -> [String]? {
    let keys = allowed(input)
    guard !keys.isEmpty else { return nil }
    let choices = keys.compactMap { phrases[$0] }
    // Constrain the second sentence to a different fact, even with a one-fact report.
    var alternatives = choices
    for first in choices {
      for second in choices where second != first { alternatives.append(first + " " + second) }
    }
    let grammar = "root ::= " + alternatives.map { "\"\($0)\"" }.joined(separator: " | ")
    let prompt = """
    <|im_start|>system
    Write a concise weekly coaching note. Use one or two distinct supported sentences verbatim. Prefer personal context. No extra advice. /no_think
    <|im_end|>
    <|im_start|>user
    \(choices.joined(separator: "\n"))
    <|im_end|>
    <|im_start|>assistant
    <think>

    </think>

    """
    let output = try await runtime.generate(prompt: prompt, grammar: grammar, maximumTokens: 72).trimmed
    guard output.utf8.count <= 200 else { return nil }
    for a in keys {
      if phrases[a] == output { return [a] }
      for b in keys where a != b && output == phrases[a]! + " " + phrases[b]! { return [a, b] }
    }
    return nil
  }
}
