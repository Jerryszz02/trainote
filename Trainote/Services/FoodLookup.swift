import Foundation

/// Three bits per field. The optional column is absent on old stores and backups.
/// Keep original numeric columns untouched, including zeroes of uncertain origin.
struct NutrientSources: Equatable, Sendable {
  enum Source: Int, CaseIterable { case missing, manual, computed, estimated, legacy }
  static let macros: [NutrientKind] = [.carbohydrates, .protein, .fat]
  private(set) var raw = 0

  init(all: Source = .missing) {
    for key in NutrientKind.allCases { self[key] = all }
  }

  init(raw: Int?, legacy: NutritionValues) {
    if let raw { self.raw = raw }
    else if !legacy.isAllZero {
      if legacy.calories > 0 { self[.calories] = .legacy }
      if Self.macros.contains(where: { legacy.value(for: $0) > 0 }) {
        for key in Self.macros { self[key] = .legacy }
      }
    }
  }

  private func shift(_ key: NutrientKind) -> Int {
    switch key {
    case .calories: 0
    case .carbohydrates: 3
    case .protein: 6
    case .fat: 9
    }
  }

  subscript(key: NutrientKind) -> Source {
    get { Source(rawValue: (raw >> shift(key)) & 7) ?? .missing }
    set { raw = (raw & ~(7 << shift(key))) | (newValue.rawValue << shift(key)) }
  }

  func has(_ key: NutrientKind) -> Bool { self[key] != .missing }

  static func common(_ entries: [FoodLogEntry]) -> Self {
    var result = Self(all: .legacy)
    for entry in entries {
      let sources = entry.sources
      for key in NutrientKind.allCases where !sources.has(key) { result[key] = .missing }
    }
    return result
  }
}

extension FoodLogEntry {
  var sources: NutrientSources {
    NutrientSources(raw: nutritionSources, legacy: .init(
      calories: calories, carbohydrates: carbohydrates, protein: protein, fat: fat))
  }
  func recorded(_ key: NutrientKind) -> Double? {
    guard sources.has(key) else { return nil }
    switch key {
    case .calories: return calories
    case .carbohydrates: return carbohydrates
    case .protein: return protein
    case .fat: return fat
    }
  }
}

enum FoodLookup {
  static let preference = "nutrition.autoEstimate"
  struct Standard {
    let fdcID: Int
    let grams: Double
    let aliases: [String]
    let values: NutritionValues
    init(_ id: Int, _ grams: Double, _ names: String, _ c: Double, _ p: Double, _ f: Double) {
      fdcID = id
      self.grams = grams
      aliases = names.components(separatedBy: "|")
      values = .init(calories: NutritionMath.calories(carbohydrates: c, protein: p, fat: f),
                     carbohydrates: c, protein: p, fat: f)
    }
  }

  // USDA FoodData Central, SR Legacy April 2018 (CC0). Columns 1005/1003/1004
  // per 100 g. Portion defaults and bilingual aliases are app conventions.
  static let foods: [Standard] = [
    .init(168878, 150, "米饭|白米饭|熟米饭|rice|white rice|cooked rice", 28.17, 2.69, 0.28),
    .init(168877, 75, "生米|大米|raw rice", 79.95, 7.13, 0.66),
    .init(169704, 150, "糙米饭|糙米|brown rice", 25.58, 2.74, 0.97),
    .init(171477, 150, "鸡胸肉|熟鸡胸肉|鸡胸|chicken breast|cooked chicken breast", 0, 31.02, 3.57),
    .init(171077, 150, "生鸡胸肉|raw chicken breast", 0, 22.5, 2.62),
    .init(173424, 50, "鸡蛋|水煮蛋|煮鸡蛋|egg|eggs|boiled egg", 1.12, 12.58, 10.61),
    .init(172183, 33, "蛋清|egg white", 0.73, 10.9, 0.17),
    .init(173904, 40, "燕麦|燕麦片|干燕麦|oats|rolled oats", 67.7, 13.15, 6.52),
    .init(171675, 230, "燕麦粥|oatmeal", 12, 2.54, 1.52),
    .init(173944, 118, "香蕉|banana", 22.84, 1.09, 0.33),
    .init(171688, 180, "苹果|apple", 13.81, 0.26, 0.17),
    .init(170894, 150, "希腊酸奶|无脂希腊酸奶|greek yogurt|greek yoghurt", 3.6, 10.19, 0.39),
    .init(171265, 250, "牛奶|全脂牛奶|milk|whole milk", 4.8, 3.15, 3.25),
    .init(172446, 250, "豆浆|豆奶|soy milk|soymilk", 6.28, 3.27, 1.75),
    .init(173180, 30, "乳清蛋白粉|蛋白粉|whey protein|protein powder|whey", 6.25, 78.13, 1.56),
    .init(173177, 30, "分离乳清蛋白粉|whey isolate", 29.07, 58.14, 1.16),
    .init(174852, 330, "可乐|cola|coke", 10.36, 0, 0.25),
    .init(171890, 240, "美式咖啡|黑咖啡|咖啡|coffee|black coffee", 0, 0.12, 0.02),
    .init(169677, 45, "薯片|potato chips|crisps", 53.83, 6.39, 33.98),
    .init(170273, 25, "黑巧克力|dark chocolate", 45.9, 7.79, 42.63),
    .init(170567, 28, "杏仁|巴旦木|almonds", 21.55, 21.15, 49.93),
    .init(172470, 16, "花生酱|peanut butter", 22.31, 22.21, 51.36),
    .init(174924, 28, "白面包|吐司|面包|bread|white bread|toast", 49.42, 8.85, 3.33),
    .init(170317, 110, "披萨|芝士披萨|pizza|cheese pizza", 29.02, 10.36, 12.28),
    .init(171793, 100, "牛肉饼|beef patty", 0, 25.21, 10.68),
    .init(175168, 150, "三文鱼|烤三文鱼|salmon", 0, 22.1, 12.35),
    .init(171971, 100, "虾仁|熟虾|shrimp", 1.52, 22.78, 1.7),
    .init(172475, 120, "北豆腐|豆腐|tofu|firm tofu", 2.78, 17.27, 8.72),
    .init(169967, 120, "西兰花|broccoli", 7.18, 2.38, 0.41),
    .init(170440, 150, "水煮土豆|土豆|boiled potato|potato", 20.01, 1.71, 0.1),
    .init(168483, 150, "红薯|烤红薯|sweet potato", 20.71, 2.01, 0.15),
    .init(167667, 75, "春卷|egg roll", 27.29, 8.28, 11.94),
    .init(167668, 250, "炒饭|素炒饭|fried rice", 32.79, 4.05, 2.96),
    .init(167674, 200, "柠檬鸡|lemon chicken", 20.61, 11.87, 13.55),
    .init(167676, 200, "宫保鸡丁|kung pao chicken", 6.87, 9.76, 6.98),
    .init(167677, 250, "蔬菜捞面|素捞面|vegetable lo mein", 20.16, 4.77, 2.35),
    .init(167678, 200, "蔬菜炒鸡肉|chicken and vegetables", 5.38, 8.18, 4.56),
    .init(167679, 200, "陈皮鸡|orange chicken", 22.46, 14.46, 12.68),
    .init(168072, 200, "蔬菜炒牛肉|beef and vegetables", 7.29, 7.08, 5.3),
    .init(168080, 200, "蔬菜炒虾仁|shrimp and vegetables", 4.52, 5.9, 4.05),
    .init(168081, 200, "糖醋鸡|sweet and sour chicken", 23.86, 10.1, 12.65),
    .init(168082, 200, "咕咾肉|糖醋肉|sweet and sour pork", 23.34, 8.91, 15.66),
    .init(168083, 250, "鸡肉炒面|chicken chow mein", 8.29, 6.76, 2.8),
    .init(168087, 200, "芝麻鸡|sesame chicken", 26.88, 14.33, 14.25),
    .init(169392, 120, "芥蓝|chinese broccoli", 3.81, 1.14, 0.72),
  ]

  static func resolve(_ input: String, presets: [FoodPreset] = [], meals: [MealTemplate] = [],
                      history: [FoodLogEntry] = [], amount: Double = 1,
                      mode: PortionInputMode = .perServing) -> FoodNutritionDraft? {
    guard amount.isFinite, amount > 0 else { return nil }
    let normalized = input.trimmed.lowercased()
    let parts = normalized.replacingOccurrences(of: "一", with: "1")
      .replacingOccurrences(of: "两", with: "2")
    let pattern = #"([0-9]+(?:[.,][0-9]+)?)\s*(克|g\b|碗|份|个|包|袋|瓶|罐|盒|片|杯|勺|servings?\b|bowls?\b|packs?\b|cans?\b|pieces?\b)"#
    let regex = try? NSRegularExpression(pattern: pattern)
    let range = NSRange(parts.startIndex..., in: parts)
    let matches = regex?.matches(in: parts, range: range) ?? []
    var grams: Double?
    var count: Double?
    for match in matches {
      let text = parts as NSString
      guard let value = Double(text.substring(with: match.range(at: 1))
        .replacingOccurrences(of: ",", with: ".")), value > 0 else { return nil }
      if ["克", "g"].contains(text.substring(with: match.range(at: 2))) {
        guard grams == nil else { return nil }
        grams = value
      } else {
        guard count == nil else { return nil }
        count = value
      }
    }
    let key = (regex?.stringByReplacingMatches(in: parts, range: range, withTemplate: "") ?? parts).trimmed
    guard !key.isEmpty else { return nil }
    if mode == .per100g { grams = amount }
    let servings = count ?? amount
    let standard = foods.first { $0.aliases.contains(key) }
    func same(_ name: String) -> Bool { [key, normalized].contains(name.trimmed.lowercased()) }
    var draft: FoodNutritionDraft
    if let preset = presets.first(where: { same($0.name) && (grams == nil || FoodPortionMath.isPer100g($0.servingDescription)) && FoodNutritionDraft.fromPreset($0).isValid }) {
      draft = .fromPreset(preset)
    } else if let meal = meals.first(where: { same($0.name) && $0.isValid }), grams == nil {
      let rows = FoodLogFactory.entries(from: meal, mealType: .snack, loggedAt: .now)
      var sources = NutrientSources.common(rows)
      for key in NutrientKind.allCases where sources.has(key) { sources[key] = .estimated }
      draft = .init(name: meal.name, perUnit: NutritionMath.totals(of: rows), sourceMealTemplateID: meal.id,
                    preservingRecordedCalories: true, nutritionSources: sources.raw)
    } else if let entry = history.first(where: { same($0.name) && (grams == nil || FoodPortionMath.isPer100g($0.servingDescription)) && $0.sources.has(.calories) }) {
      draft = .fromEntry(entry)
    } else if let food = standard {
      var sources = NutrientSources(all: .estimated)
      sources[.calories] = .computed
      draft = .init(name: key, inputMode: .per100g, perUnit: food.values,
                    preservingRecordedCalories: true, nutritionSources: sources.raw)
    } else { return nil }
    // Personal records supply density. Their last total amount is not a serving size.
    switch draft.inputMode {
    case .per100g:
      draft.amount = grams ?? (standard?.grams ?? 100) * servings
    case .perServing:
      guard grams == nil else { return nil }
      draft.amount = servings
    }
    return draft.isValid ? draft : nil
  }
}
