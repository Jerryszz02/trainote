import Foundation

/// Fine-grained IDs are independent of the eleven persisted feedback and body-map IDs.
/// A region with no anatomical equivalent remains visible without borrowing another score.
enum MuscleRegionID: String, Codable, CaseIterable, Identifiable, Sendable {
  case pectorals, upperPectorals, serratus
  case lats, upperBack, traps, spinalErectors
  case anteriorDeltoid, lateralDeltoid, posteriorDeltoid, rotatorCuff
  case biceps, brachialis, triceps, wristFlexors, wristExtensors, forearmRotators
  case abdominals, obliques, gluteusMaximus, hipAbductors, quads, hamstrings
  case gastrocnemius, soleus, hipFlexors, adductors, neck, lowerLeg

  var id: String { rawValue }
  var displayName: String { L10n.text("domain.region.\(rawValue)") }

  var parent: MuscleID? {
    switch self {
    case .pectorals, .upperPectorals, .serratus: .chest
    case .lats, .upperBack, .traps, .spinalErectors: .back
    case .anteriorDeltoid, .lateralDeltoid, .posteriorDeltoid, .rotatorCuff: .shoulders
    case .biceps, .brachialis: .biceps
    case .triceps: .triceps
    case .wristFlexors, .wristExtensors, .forearmRotators: .forearms
    case .abdominals, .obliques: .core
    case .gluteusMaximus, .hipAbductors: .glutes
    case .quads: .quads
    case .hamstrings: .hamstrings
    case .gastrocnemius, .soleus: .calves
    case .hipFlexors, .adductors, .neck, .lowerLeg: nil
    }
  }
}

struct ExerciseMuscleMap: Decodable, Sendable {
  enum Status: String, Decodable, Sendable { case mapped, pendingReview, notApplicable }
  enum LoadType: String, Decodable, Sendable {
    case resistance, isometric, cardio, mobility, stretch, power
  }
  enum Revision { case current, baseline }

  struct Entry: Decodable, Sendable {
    var exerciseID: String
    var status: Status
    var primaryRegions: [MuscleRegionID]
    var secondaryRegions: [MuscleRegionID]
    var loadType: LoadType
    // Only the v0.1 replay uses parent IDs directly. Never infer subregions for old mappings.
    var legacyPrimary: [MuscleID]?
    var legacySecondary: [MuscleID]?

    var isResistance: Bool { status == .mapped && loadType == .resistance }

    var primary: [MuscleID] {
      if let legacyPrimary { return legacyPrimary }
      let parents = Set(primaryRegions.compactMap(\.parent))
      return MuscleID.allCases.filter(parents.contains)
    }

    var secondary: [MuscleID] {
      if let legacySecondary { return legacySecondary }
      let parents = Set(secondaryRegions.compactMap(\.parent)).subtracting(primary)
      return MuscleID.allCases.filter(parents.contains)
    }

    // Compute both resolutions from the same set. Never sum siblings to get a parent.
    var weights: [MuscleID: Double] {
      isResistance ? Self.weights(primary, secondary) : [:]
    }

    var regionWeights: [MuscleRegionID: Double] {
      isResistance ? Self.weights(primaryRegions, secondaryRegions) : [:]
    }

    private static func weights<ID: Hashable>(_ primary: [ID], _ secondary: [ID]) -> [ID: Double] {
      var result: [ID: Double] = [:]
      for muscle in secondary { result[muscle] = 0.5 }
      for muscle in primary { result[muscle] = 1 }
      return result
    }
  }

  struct Baseline: Decodable, Sendable {
    struct Assignment: Decodable, Sendable {
      let primary: [MuscleID]
      let secondary: [MuscleID]
    }
    let mapped: [String: Assignment]
    let notApplicable: Set<String>
  }

  var version: String
  var entries: [Entry]
  private let baseline: Baseline

  var byID: [String: Entry] {
    Dictionary(uniqueKeysWithValues: entries.map { ($0.exerciseID, $0) })
  }

  static func load(bundle: Bundle = .main, revision: Revision = .current) throws -> Self {
    guard let url = bundle.url(forResource: "ExerciseMuscleMap", withExtension: "json"),
      let modesURL = bundle.url(forResource: "ExerciseTrackingModes", withExtension: "json")
    else { throw AnalysisFailure.unavailable }
    let decoder = JSONDecoder()
    var result = try decoder.decode(Self.self, from: Data(contentsOf: url))
    let modes = try decoder.decode([String: String].self, from: Data(contentsOf: modesURL))
    let ids = Set(result.entries.map(\.exerciseID))
    guard result.version == "exercise-muscles-v1.0", result.entries.count == 1324,
      ids.count == result.entries.count, ids == Set(modes.keys),
      result.entries.allSatisfy({ entry in
        let all = entry.primaryRegions + entry.secondaryRegions
        return entry.status == .mapped && !entry.primaryRegions.isEmpty
          && Set(all).count == all.count
          && entry.legacyPrimary == nil && entry.legacySecondary == nil
          && (!entry.isResistance || ["strength", "repetitions"].contains(modes[entry.exerciseID]))
      })
    else { throw AnalysisFailure.invalidInput }
    if revision == .baseline {
      let baseline = result.baseline
      guard baseline.mapped.count == 38, baseline.notApplicable.count == 111,
        Set(baseline.mapped.keys).isSubset(of: ids), baseline.notApplicable.isSubset(of: ids),
        baseline.notApplicable.isDisjoint(with: baseline.mapped.keys)
      else { throw AnalysisFailure.invalidInput }
      result.version = "exercise-muscles-v0.1"
      result.entries = result.entries.map { current in
        let key = current.exerciseID
        let assignment = baseline.mapped[key]
        let fallback: Status = baseline.notApplicable.contains(key) ? .notApplicable : .pendingReview
        return Entry(
          exerciseID: key, status: assignment == nil ? fallback : .mapped,
          primaryRegions: [], secondaryRegions: [], loadType: current.loadType,
          legacyPrimary: assignment?.primary, legacySecondary: assignment?.secondary)
      }
    }
    return result
  }
}
