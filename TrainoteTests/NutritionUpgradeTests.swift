import CoreML
import SwiftData
import XCTest

@testable import Trainote

final class NutritionUpgradeTests: XCTestCase {
  // MARK: - 份量缩放

  func testQuantityScalingUsesStartingPerUnitDensity() {
    var draft = FoodNutritionDraft(
      name: "鸡胸肉",
      inputMode: .perServing,
      amount: 1,
      perUnit: NutritionValues(calories: 165, carbohydrates: 0, protein: 31, fat: 3.6),
      servingDescription: "1 份"
    )

    XCTAssertEqual(draft.totals.calories, 156.4, accuracy: 0.001)
    XCTAssertEqual(draft.totals.protein, 31, accuracy: 0.001)

    draft.amount = 1.5
    XCTAssertEqual(draft.totals.calories, 234.6, accuracy: 0.001)
    XCTAssertEqual(draft.totals.protein, 46.5, accuracy: 0.001)

    draft.amount = 3
    XCTAssertEqual(draft.totals.calories, 469.2, accuracy: 0.001)
  }

  func testManualNutrientCorrectionScalesSubsequentQuantityChange() {
    var draft = FoodNutritionDraft(
      name: "自定义",
      inputMode: .perServing,
      amount: 1,
      perUnit: NutritionValues(calories: 100, carbohydrates: 10, protein: 5, fat: 2),
      servingDescription: "1 份"
    )

    draft.setTotal(.carbohydrates, to: 25)
    XCTAssertEqual(draft.totals.calories, 138, accuracy: 0.001)
    XCTAssertEqual(draft.perUnit.calories, 138, accuracy: 0.001)

    // 直接修正热量，后续保留该密度。
    draft.setTotal(.calories, to: 250)
    XCTAssertEqual(draft.totals.calories, 250, accuracy: 0.001)
    draft.amount = 2
    XCTAssertEqual(draft.totals.calories, 500, accuracy: 0.001)
    XCTAssertEqual(draft.totals.carbohydrates, 50, accuracy: 0.001)
  }

  // MARK: - 每 100 克

  func testPer100gPresetCalculation() {
    let preset = FoodPreset(
      name: "鸡胸肉",
      servingDescription: "100 g",
      caloriesPerServing: 165,
      carbohydratesPerServing: 0,
      proteinPerServing: 31,
      fatPerServing: 3.6
    )

    var draft = FoodNutritionDraft.fromPreset(preset)
    XCTAssertEqual(draft.inputMode, .per100g)
    XCTAssertEqual(draft.canonicalServingDescription, "100 g")
    XCTAssertEqual(draft.canonicalQuantity, 1, accuracy: 0.001)
    XCTAssertEqual(draft.totals.calories, 165, accuracy: 0.001)

    draft.amount = 150
    XCTAssertEqual(draft.canonicalQuantity, 1.5, accuracy: 0.001)
    XCTAssertEqual(draft.totals.calories, 247.5, accuracy: 0.001)
    XCTAssertEqual(draft.totals.protein, 46.5, accuracy: 0.001)

    let entry = draft.makeEntry(loggedAt: .now, mealType: .lunch)
    XCTAssertEqual(entry.servingDescription, "100 g")
    XCTAssertEqual(entry.quantity, 1.5, accuracy: 0.001)
    XCTAssertEqual(entry.calories, 247.5, accuracy: 0.001)
    XCTAssertTrue(entry.isValid)
  }

  func testPer100gSentinelIsExactAndNotFuzzy() {
    XCTAssertTrue(FoodPortionMath.isPer100g("100 g"))
    XCTAssertTrue(FoodPortionMath.isPer100g("100g"))
    XCTAssertTrue(FoodPortionMath.isPer100g("每100克"))
    XCTAssertFalse(FoodPortionMath.isPer100g("100 克"))
    XCTAssertFalse(FoodPortionMath.isPer100g("每 100g 装"))
    XCTAssertFalse(FoodPortionMath.isPer100g("1 份（约 100 克）"))
    XCTAssertFalse(FoodPortionMath.isPer100g("1 碗"))
  }

  // MARK: - 最近记录去重

  func testRecentRecordsDeduplicateByNameAndServingAndKeepLatest() throws {
    let older = FoodLogEntry(
      loggedAt: Date(timeIntervalSince1970: 1_000),
      mealType: .breakfast,
      name: "燕麦",
      servingDescription: "1 份",
      quantity: 1,
      calories: 380,
      carbohydrates: 68,
      protein: 13,
      fat: 7
    )
    let newer = FoodLogEntry(
      loggedAt: Date(timeIntervalSince1970: 5_000),
      mealType: .breakfast,
      name: "燕麦",
      servingDescription: "1 份",
      quantity: 2,
      calories: 760,
      carbohydrates: 136,
      protein: 26,
      fat: 14
    )
    let different = FoodLogEntry(
      loggedAt: Date(timeIntervalSince1970: 3_000),
      mealType: .lunch,
      name: "米饭",
      servingDescription: "1 碗",
      quantity: 1,
      calories: 200,
      carbohydrates: 45,
      protein: 4,
      fat: 0.5
    )

    let items = RecentFoodItem.deduplicated(from: [older, different, newer])

    XCTAssertEqual(items.count, 2)
    let oat = try XCTUnwrap(items.first { $0.name == "燕麦" })
    XCTAssertEqual(oat.quantity, 2, accuracy: 0.001)
    XCTAssertEqual(oat.perUnit.calories, 380, accuracy: 0.001)
    XCTAssertEqual(oat.loggedAt, newer.loggedAt)

    var draft = FoodNutritionDraft.fromRecent(oat)
    XCTAssertEqual(draft.totals.calories, 760, accuracy: 0.001)
    draft.amount = 0.5
    XCTAssertEqual(draft.totals.calories, 190, accuracy: 0.001)
  }

  // MARK: - 复制独立性

  func testCopyCreatesIndependentSnapshotsAndPreservesTargetDate() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current

    let sourceDay = try XCTUnwrap(
      calendar.date(from: DateComponents(year: 2024, month: 3, day: 10, hour: 8, minute: 30)))
    let targetDay = try XCTUnwrap(
      calendar.date(from: DateComponents(year: 2024, month: 3, day: 15, hour: 0, minute: 0)))

    let presetID = UUID()
    let source = FoodLogEntry(
      loggedAt: sourceDay,
      mealType: .dinner,
      name: "牛肉",
      servingDescription: "100 g",
      quantity: 1.5,
      calories: 300,
      carbohydrates: 0,
      protein: 39,
      fat: 15,
      sourcePresetID: presetID
    )

    let copies = FoodLogCopier.entries(
      copying: [source], to: targetDay, mealType: .lunch, calendar: calendar)

    let copy = try XCTUnwrap(copies.first)
    XCTAssertNotEqual(copy.id, source.id)
    XCTAssertEqual(copy.sourcePresetID, presetID)
    XCTAssertEqual(copy.name, source.name)
    XCTAssertEqual(copy.servingDescription, source.servingDescription)
    XCTAssertEqual(copy.quantity, source.quantity, accuracy: 0.001)
    XCTAssertEqual(copy.calories, source.calories, accuracy: 0.001)
    XCTAssertEqual(copy.mealType, .lunch)
    XCTAssertTrue(calendar.isDate(copy.loggedAt, inSameDayAs: targetDay))
    XCTAssertEqual(calendar.component(.hour, from: copy.loggedAt), 8)
    XCTAssertEqual(calendar.component(.minute, from: copy.loggedAt), 30)

    // 原记录完全不变。
    XCTAssertEqual(source.mealType, .dinner)
    XCTAssertEqual(source.loggedAt, sourceDay)
    XCTAssertEqual(source.calories, 300, accuracy: 0.001)
    XCTAssertNotEqual(copy.loggedAt, source.loggedAt)
  }

  // MARK: - 无效与溢出

  func testInvalidAndOverflowValuesAreRejected() {
    var draft = FoodNutritionDraft(
      name: "边界",
      inputMode: .perServing,
      amount: 1,
      perUnit: NutritionValues(calories: 100, carbohydrates: 10, protein: 10, fat: 5),
      servingDescription: "1 份"
    )
    XCTAssertTrue(draft.isValid)

    draft.amount = 0
    XCTAssertFalse(draft.isValid)
    draft.amount = -1
    XCTAssertFalse(draft.isValid)
    draft.amount = 1

    draft.perUnit.protein = -5
    XCTAssertFalse(draft.isValid)
    draft.perUnit.protein = 10

    draft.perUnit.protein = Double.greatestFiniteMagnitude
    draft.amount = 2
    XCTAssertFalse(draft.totals.isFinite)
    XCTAssertFalse(draft.isValid)

    draft.amount = .infinity
    XCTAssertFalse(draft.isValid)

    draft.name = ""
    XCTAssertFalse(draft.isValid)
  }

  func testZeroValuedIndividualNutrientsRemainValid() {
    let draft = FoodNutritionDraft(
      name: "黑咖啡",
      inputMode: .perServing,
      amount: 1,
      perUnit: NutritionValues(calories: 5, carbohydrates: 0, protein: 0, fat: 0),
      servingDescription: "1 杯"
    )
    XCTAssertTrue(draft.isValid)
    XCTAssertTrue(draft.totals.isValidNonnegative)

    let entry = draft.makeEntry(loggedAt: .now, mealType: .snack)
    XCTAssertTrue(entry.isValid)
    XCTAssertTrue(draft.totals.isAllZero)
  }

  // MARK: - 编辑已有记录

  func testEditingEntryPreservesSnapshotIdentityAndCanonicalValues() {
    let presetID = UUID()
    let entry = FoodLogEntry(
      loggedAt: Date(timeIntervalSince1970: 12_345),
      mealType: .lunch,
      name: "鸡胸肉",
      servingDescription: "100 g",
      quantity: 1.5,
      calories: 247.5,
      carbohydrates: 0,
      protein: 46.5,
      fat: 5.4,
      sourcePresetID: presetID
    )

    var draft = FoodNutritionDraft.fromEntry(entry)
    XCTAssertEqual(draft.inputMode, .per100g)
    XCTAssertEqual(draft.amount, 150, accuracy: 0.001)
    XCTAssertEqual(draft.canonicalQuantity, 1.5, accuracy: 0.001)
    XCTAssertEqual(draft.totals.calories, 247.5, accuracy: 0.001)
    XCTAssertEqual(draft.sourcePresetID, presetID)

    // 改份量自动沿用起始密度。
    draft.amount = 200
    XCTAssertEqual(draft.totals.calories, 330, accuracy: 0.001)

    // 未显式改时间时，调用方传入的 loggedAt 原样保留。
    let updated = draft.makeEntry(loggedAt: entry.loggedAt, mealType: entry.mealType)
    XCTAssertEqual(updated.loggedAt, entry.loggedAt)
    XCTAssertEqual(updated.sourcePresetID, presetID)
  }

  // MARK: - 固定餐份量

  func testMealTemplateApplicationUsesAdjustedQuantitiesAndSnapshots() throws {
    let template = MealTemplate(name: "训练后餐")
    let chicken = MealTemplateItem(
      orderIndex: 0,
      nameSnapshot: "鸡胸肉",
      servingDescriptionSnapshot: "100 g",
      quantity: 1,
      caloriesPerServing: 165,
      carbohydratesPerServing: 0,
      proteinPerServing: 31,
      fatPerServing: 3.6
    )
    let rice = MealTemplateItem(
      orderIndex: 1,
      nameSnapshot: "米饭",
      servingDescriptionSnapshot: "1 碗",
      quantity: 1,
      caloriesPerServing: 200,
      carbohydratesPerServing: 45,
      proteinPerServing: 4,
      fatPerServing: 0.5
    )
    chicken.template = template
    rice.template = template
    template.items = [chicken, rice]

    let entries = FoodLogFactory.entries(
      from: template,
      quantities: [chicken.id: 2, rice.id: 0.5],
      mealType: .dinner,
      loggedAt: .now
    )

    XCTAssertEqual(entries.count, 2)
    XCTAssertEqual(entries[0].calories, 330, accuracy: 0.001)
    XCTAssertEqual(entries[1].calories, 100, accuracy: 0.001)
    XCTAssertTrue(entries.allSatisfy { $0.sourceMealTemplateID == template.id })
    XCTAssertTrue(entries.allSatisfy(\.isValid))

    // 快照独立：改模板项不影响已生成记录。
    chicken.proteinPerServing = 99
    XCTAssertEqual(entries[0].protein, 62, accuracy: 0.001)
  }

  func testNewMacroCaloriesPersistAndReopenAtPer100gPortion() throws {
    let container = try ModelContainer(
      for: FoodLogEntry.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
    let context = ModelContext(container)
    var draft = FoodNutritionDraft(name: "新燕麦", inputMode: .per100g, amount: 150)
    draft.perUnit.carbohydrates = 70
    draft.perUnit.protein = 16
    draft.perUnit.fat = 4
    XCTAssertEqual(draft.perUnit.calories, 380)
    XCTAssertEqual(draft.totals.calories, 570)
    draft.setTotal(.protein, to: 30)
    XCTAssertEqual(draft.perUnit.protein, 20)
    XCTAssertEqual(draft.totals.calories, 594)
    draft.amount = 200
    XCTAssertEqual(draft.totals.calories, 792)
    context.insert(draft.makeEntry(loggedAt: .now, mealType: .breakfast))
    try context.save()
    let saved = try XCTUnwrap(ModelContext(container).fetch(FetchDescriptor<FoodLogEntry>()).first)
    let reopened = FoodNutritionDraft.fromEntry(saved)
    XCTAssertEqual(reopened.totals.calories, 792)
    XCTAssertEqual(reopened.amount, 200)
    XCTAssertEqual(reopened.perUnit.protein, 20)
  }

  func testLegacyCaloriesPreservedUntilCleared() {
    let entry = FoodLogEntry(
      loggedAt: .now, mealType: .lunch, name: "标签食物", servingDescription: "1 份",
      quantity: 2, calories: 300, carbohydrates: 20, protein: 10, fat: 4)
    var draft = FoodNutritionDraft.fromEntry(entry)
    draft.name = "标签食物新名称"
    XCTAssertEqual(draft.makeEntry(loggedAt: .now, mealType: .lunch).calories, 300)
    draft.perUnit.protein = 6
    XCTAssertEqual(draft.totals.calories, 300)
    draft.edit(.calories, value: nil)
    XCTAssertEqual(draft.totals.calories, 164)
    XCTAssertEqual(entry.calories, 300)
    let preset = FoodPreset(
      name: "旧常用食物", servingDescription: "1 份", caloriesPerServing: 150,
      carbohydratesPerServing: 10, proteinPerServing: 5, fatPerServing: 2)
    var presetDraft = FoodNutritionDraft.fromPreset(preset)
    XCTAssertEqual(presetDraft.perUnit.calories, 150)
    presetDraft.setTotal(.fat, to: 3)
    XCTAssertEqual(presetDraft.totals.calories, 150)
    presetDraft.edit(.calories, value: nil)
    XCTAssertEqual(presetDraft.totals.calories, 87)
    XCTAssertEqual(preset.caloriesPerServing, 150)
  }

  func testMacroCalculationRejectsNonfiniteAndOverflow() {
    for invalid in [-1.0, Double.nan, Double.infinity, Double.greatestFiniteMagnitude] {
      for nutrient in [NutrientKind.carbohydrates, .protein, .fat] {
        var draft = FoodNutritionDraft(name: "边界")
        draft.perUnit.setValue(invalid, for: nutrient)
        XCTAssertFalse(draft.isValid, "无效宏量不能保存：\(nutrient), \(invalid)")
      }
    }
    var draft = FoodNutritionDraft(
      name: "份量超限", perUnit: .init(fat: 500_000 / 9))
    XCTAssertTrue(draft.isValid)
    draft.amount = 3
    XCTAssertFalse(draft.isValid)
    XCTAssertFalse(FoodNutritionDraft().isValid)
  }

  // MARK: - 默认餐次

  func testDefaultMealTypeUsesClockHour() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current

    func date(hour: Int) throws -> Date {
      try XCTUnwrap(calendar.date(from: DateComponents(year: 2024, month: 1, day: 1, hour: hour)))
    }

    XCTAssertEqual(MealType.defaultForTime(try date(hour: 7), calendar: calendar), .breakfast)
    XCTAssertEqual(MealType.defaultForTime(try date(hour: 12), calendar: calendar), .lunch)
    XCTAssertEqual(MealType.defaultForTime(try date(hour: 18), calendar: calendar), .dinner)
    XCTAssertEqual(MealType.defaultForTime(try date(hour: 23), calendar: calendar), .snack)
  }

  // MARK: - 固定餐本地草稿

  func testMealTemplateDraftDoesNotTouchPersistenceBeforeSave() {
    let existing = MealTemplate(name: "原名称")
    let item = MealTemplateItem(
      orderIndex: 0,
      nameSnapshot: "燕麦",
      servingDescriptionSnapshot: "1 份",
      quantity: 1,
      caloriesPerServing: 380,
      carbohydratesPerServing: 68,
      proteinPerServing: 13,
      fatPerServing: 7
    )
    item.template = existing
    existing.items = [item]

    var draft = MealTemplateDraft(template: existing)
    draft.name = "改过的名称"
    draft.remove(id: item.id)

    // 草稿改变，但底层模型没有变。
    XCTAssertEqual(existing.name, "原名称")
    XCTAssertEqual(existing.items.count, 1)
    XCTAssertFalse(draft.isValid)

    let newDraft = MealTemplateDraft(template: nil)
    XCTAssertTrue(newDraft.isNew)
    XCTAssertTrue(newDraft.isEmptyDraft)
    XCTAssertFalse(newDraft.isValid)

    item.quantity = 10_000
    XCTAssertFalse(item.isValid)
    XCTAssertFalse(MealTemplateDraft(template: existing).isValid)
  }
  func testChangingInputBasisPreservesTotalsAndQuantity() {
    var draft = FoodNutritionDraft(
      name: "米饭", amount: 2,
      perUnit: NutritionValues(calories: 130, carbohydrates: 25, protein: 3, fat: 2))
    let original = draft.totals
    draft.changeInputMode(to: .per100g)
    XCTAssertEqual(draft.amount, 200)
    XCTAssertEqual(draft.totals, original)
    draft.changeInputMode(to: .perServing)
    XCTAssertEqual(draft.amount, 2)
    XCTAssertEqual(draft.totals, original)
  }
}

extension NutritionUpgradeTests {
  @MainActor
  func testPartialNutritionSurvivesCopyReopenAndBackup() throws {
    var draft = FoodNutritionDraft(name: "米饭")
    XCTAssertFalse(draft.isValid)
    draft.edit(.calories, value: 650)
    let entry = draft.makeEntry(loggedAt: .now, mealType: .lunch)
    XCTAssertNil(entry.recorded(.protein))
    let copy = try XCTUnwrap(FoodLogCopier.entries(copying: [entry], to: .now, mealType: .dinner).first)
    var reopened = FoodNutritionDraft.fromEntry(copy)
    reopened.name = "rice"
    reopened.edit(.protein, value: 0)
    XCTAssertEqual(reopened.totals.calories, 650)
    let source = try PersistenceController.makeContainer(inMemory: true)
    let edited = reopened.makeEntry(loggedAt: .now, mealType: .dinner)
    edited.notes = "晚餐较晚"
    source.mainContext.insert(edited)
    try source.mainContext.save()
    let data = try BackupArchiveService.export(context: source.mainContext)
    let destination = try PersistenceController.makeContainer(inMemory: true)
    _ = try BackupArchiveService.importData(data, into: destination)
    let row = try XCTUnwrap(destination.mainContext.fetch(FetchDescriptor<FoodLogEntry>()).first)
    XCTAssertEqual(row.notes, "晚餐较晚")
    XCTAssertEqual(row.recorded(.calories), 650)
    XCTAssertEqual(row.recorded(.protein), 0)
    XCTAssertNil(row.recorded(.fat))
    reopened.edit(.carbohydrates, value: 50)
    reopened.edit(.protein, value: 30)
    reopened.edit(.fat, value: 10)
    XCTAssertEqual(reopened.totals.calories, 650)
    reopened.edit(.calories, value: nil)
    XCTAssertEqual(reopened.totals.calories, 410)
    reopened.edit(.protein, value: nil)
    XCTAssertFalse(reopened.isValid)
  }

  @MainActor
  func testRepeatedPortionsUseTheFoodBasisAndNeverThePreviousTotal() throws {
    var history = [FoodLogEntry]()
    for _ in 0..<3 {
      let draft = try XCTUnwrap(FoodLookup.resolve("米饭2碗", history: history))
      XCTAssertEqual(draft.amount, 300)
      XCTAssertEqual(draft.totals.calories, 3 * draft.perUnit.calories, accuracy: 0.001)
      history.insert(draft.makeEntry(loggedAt: .now, mealType: .lunch), at: 0)
    }
    let custom = try XCTUnwrap(FoodLookup.resolve("米饭 250克"))
    var adjusted = custom
    adjusted.edit(.calories, value: 200)
    history.insert(adjusted.makeEntry(loggedAt: .now, mealType: .lunch), at: 0)
    XCTAssertEqual(FoodLookup.resolve("米饭", history: history)?.amount, 150)
    XCTAssertEqual(FoodLookup.resolve("米饭", history: history, amount: 2)?.amount, 300)
    XCTAssertEqual(FoodLookup.resolve("米饭2碗", history: history)?.totals.calories, 600)
    XCTAssertEqual(FoodLookup.resolve("米饭 240克", history: history, amount: 2)?.amount, 240)
    XCTAssertEqual(FoodLookup.resolve("米饭2碗", history: history, amount: 130, mode: .per100g)?.amount, 130)
    XCTAssertEqual(history.first?.calories, 500)
    let perServing = FoodLogEntry(loggedAt: .now, mealType: .snack, name: "shake",
      servingDescription: "glass", quantity: 2, calories: 400, carbohydrates: 0, protein: 0, fat: 0)
    let repeatDraft = try XCTUnwrap(FoodLookup.resolve("shake", history: [perServing], amount: 2))
    XCTAssertEqual(repeatDraft.totals.calories, 400)
    XCTAssertFalse(repeatDraft.sources.has(.protein))
  }

  func testPortionsAndPersonalPrecedence() throws {
    XCTAssertEqual(FoodLookup.resolve("米饭2碗")?.amount, 300)
    XCTAssertEqual(FoodLookup.resolve("米饭 2碗 240克")?.amount, 240)
    XCTAssertEqual(FoodLookup.resolve("2 packs crisps")?.amount, 90)
    XCTAssertEqual(FoodLookup.resolve("鸡蛋2个")?.amount, 100)
    XCTAssertNil(FoodLookup.resolve("unknown"))
    XCTAssertNotEqual(FoodLookup.resolve("生鸡胸肉")?.perUnit, FoodLookup.resolve("鸡胸肉")?.perUnit)
    let preset = FoodPreset(name: "米饭", caloriesPerServing: 333, carbohydratesPerServing: 0,
                            proteinPerServing: 0, fatPerServing: 0)
    XCTAssertEqual(FoodLookup.resolve("米饭", presets: [preset])?.totals.calories, 333)
    XCTAssertEqual(FoodLookup.resolve("米饭 250克", presets: [preset])?.amount, 250)
    XCTAssertNil(FoodLookup.resolve("米饭1碗2份"))
    for food in FoodLookup.foods {
      XCTAssertTrue(try XCTUnwrap(FoodLookup.resolve(food.aliases[0])).isValid)
    }
  }

  @MainActor
  func testCaloriesOnlyDayAndLegacyNameMustNotLowerAverage() throws {
    let date = Date()
    let row = FoodLogEntry(loggedAt: date, mealType: .lunch, name: "meal", servingDescription: "1",
                           quantity: 1, calories: 2300, carbohydrates: 0, protein: 0, fat: 0)
    let unknown = FoodLogEntry(loggedAt: date, mealType: .lunch, name: "old", servingDescription: "1",
                               quantity: 1, calories: 0, carbohydrates: 0, protein: 0, fat: 0)
    XCTAssertNil(unknown.recorded(.calories))
    let week = WeeklySummary(date: date, workouts: [], food: [row])
    XCTAssertEqual(week.averageCalories, 2300)
    XCTAssertNil(week.averageProtein)
    XCTAssertNil(WeeklySummary(date: date, workouts: [], food: [row, unknown]).averageCalories)
    XCTAssertNotEqual(try AnalysisFingerprint.foodLogs([row]), try AnalysisFingerprint.foodLogs([unknown]))
  }
}

extension NutritionUpgradeTests {
  func testFoodDetectorRejectsMalformedOutputsAndTies() throws {
    let scores = try MLMultiArray(shape: [1, 2], dataType: .float16)
    scores[0] = 1
    scores[1] = 0
    XCTAssertTrue(try PlateEstimator.foodWins(scores))
    scores[1] = 1
    XCTAssertFalse(try PlateEstimator.foodWins(scores))
    scores[1] = 2
    XCTAssertFalse(try PlateEstimator.foodWins(scores))
    scores[1] = NSNumber(value: Float.nan)
    XCTAssertThrowsError(try PlateEstimator.foodWins(scores))
    XCTAssertThrowsError(try PlateEstimator.foodWins(nil))
    XCTAssertThrowsError(try PlateEstimator.foodWins(MLMultiArray(shape: [2, 1], dataType: .float16)))
  }

  @MainActor
  func testPhotoMealCreatesOneEditableSnapshotAndCanBeUndone() throws {
    let estimate = PlateEstimator.Estimate(grams: 250, carbs: 50, protein: 30, fat: 10)
    XCTAssertEqual(try estimate.entry(at: .now).calories, 410)
    try assertPhotoSnapshot(estimate)
  }

  #if DEBUG
  @MainActor
  func testIsolatedOfflinePhotoPipeline() throws {
    guard let plates = Bundle.main.url(forResource: "probe-plates", withExtension: nil) else {
      throw XCTSkip("Requires the public test images in an isolated Debug build.")
    }
    let estimator = try PlateEstimator(directory: XCTUnwrap(PlateEstimator.directory))
    func images(_ folder: URL) throws -> [URL] {
      try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        .filter { ["png", "jpg"].contains($0.pathExtension) }
        .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }
    XCTAssertThrowsError(try estimator.estimate(data: Data([0, 1, 2]))) { error in
      guard case PlateEstimator.Failure.invalid = error else { return XCTFail("Expected a decode failure") }
    }
    let negative = try XCTUnwrap(Bundle.main.url(forResource: "probe-negative", withExtension: nil))
    let controls = try images(negative)
    XCTAssertEqual(controls.count, 26)
    for url in controls {
      let data = try Data(contentsOf: url)
      XCTAssertThrowsError(try estimator.estimate(data: data), url.lastPathComponent) { error in
        guard case PlateEstimator.Failure.noFood = error else { return XCTFail("Expected a non-food rejection") }
      }
    }
    let heldOut = try XCTUnwrap(Bundle.main.url(forResource: "probe-heldout", withExtension: nil))
    for folder in [plates, heldOut] {
      let positives = try images(folder)
      XCTAssertEqual(positives.count, 24)
      var accepted = 0
      for url in positives {
        do {
          let estimate = try autoreleasepool { try estimator.estimate(data: Data(contentsOf: url)) }
          let entry = try estimate.entry(at: .now)
          XCTAssertTrue(entry.calories.isFinite && entry.calories > 0)
          if accepted == 0 { try assertPhotoSnapshot(estimate) }
          print("Public meal probe", url.lastPathComponent, entry.calories)
          accepted += 1
        } catch PlateEstimator.Failure.noFood {
          print("Public meal probe", url.lastPathComponent, "rejected")
        }
      }
      // At least match the original Mac detector's 19/24 coverage on both cohorts.
      XCTAssertGreaterThanOrEqual(accepted, 19, folder.lastPathComponent)
    }
  }
  #endif

  @MainActor
  private func assertPhotoSnapshot(_ estimate: PlateEstimator.Estimate) throws {
    let container = try PersistenceController.makeContainer(inMemory: true)
    let context = ModelContext(container)
    let entry = try estimate.entry(at: .now)
    context.insert(entry)
    try context.save()
    XCTAssertEqual(try context.fetchCount(FetchDescriptor<FoodLogEntry>()), 1)
    var draft = FoodNutritionDraft.fromEntry(entry)
    XCTAssertEqual(draft.totals.calories, entry.calories, accuracy: 0.01)
    draft.edit(.calories, value: 650, total: true)
    XCTAssertEqual(draft.totals.calories, 650, accuracy: 0.01)
    context.delete(entry)
    try context.save()
    XCTAssertEqual(try context.fetchCount(FetchDescriptor<FoodLogEntry>()), 0)
  }
}
