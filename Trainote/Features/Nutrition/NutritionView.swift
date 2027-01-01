import SwiftData
import SwiftUI
import UIKit

private enum NutritionSheet: Identifiable {
  case entry(FoodLogEntry?)
  case recentPicker
  case presetPicker
  case mealPicker
  case copyPicker

  var id: String {
    switch self {
    case .entry(let entry): "entry-\(entry?.id.uuidString ?? "new")"
    case .recentPicker: "recent-picker"
    case .presetPicker: "preset-picker"
    case .mealPicker: "meal-picker"
    case .copyPicker: "copy-picker"
    }
  }
}

/// 数字键盘上的“收起键盘”按钮，Nutrition 与资料库表单共用。
struct NutritionKeyboardDoneToolbar: ToolbarContent {
  var body: some ToolbarContent {
    ToolbarItemGroup(placement: .keyboard) {
      Spacer()
      Button(L10n.text("core.dismiss.keyboard")) {
        UIApplication.shared.sendAction(
          #selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
      }
    }
  }
}

struct NutritionView: View {
  @Environment(\.modelContext) private var modelContext

  @Query(sort: \FoodLogEntry.loggedAt, order: .reverse)
  private var entries: [FoodLogEntry]
  @Query private var dietConfirmations: [DietLogCompleteness]

  @State private var selectedDate = Date.now
  @State private var presentedSheet: NutritionSheet?
  @State private var pendingDeletion: FoodLogEntry?
  @State private var actionErrorMessage: L10n.Message?
  @State private var showEmptyDietConfirmation = false
  @State private var photoRequest: Task<Void, Never>?

  let addRequest: Int
  let showTodayRequest: Int

  private var dayEntries: [FoodLogEntry] {
    entries.filter { Calendar.current.isDate($0.loggedAt, inSameDayAs: selectedDate) }
  }

  private var dayTotals: NutritionValues {
    NutritionMath.totals(of: dayEntries)
  }

  private var selectedDayKey: String {
    AnalysisFingerprint.localDate(selectedDate, timeZone: .current)
  }

  private var confirmedToday: Bool {
    guard NutrientSources.common(dayEntries).has(.calories), let fingerprint = try? AnalysisFingerprint.foodLogs(dayEntries) else { return false }
    return dietConfirmations.contains {
      $0.localDate == selectedDayKey && $0.timeZoneIdentifier == TimeZone.current.identifier
        && $0.foodLogFingerprint == fingerprint
    }
  }

  var body: some View {
    List {
      Section {
        NavigationLink(L10n.text("core.favorite.foods.and.saved.meals"), destination: LibraryView(initialSection: .foods))
          .accessibilityIdentifier("nutrition.library")
      }
      Section {
        DatePicker(
          L10n.text("core.record.date"),
          selection: $selectedDate,
          displayedComponents: .date
        )
        .datePickerStyle(.compact)
        .accessibilityIdentifier("nutrition.date")
        .accessibilityValue(selectedDayKey)
      }

      PhotoMealSection(date: selectedDate, request: $photoRequest) { presentedSheet = .entry($0) }
      daySummarySection

      ForEach(MealType.allCases) { mealType in
        mealSection(mealType)
      }

      if dayEntries.isEmpty {
        ContentUnavailableView(
          L10n.text("core.no.food.records.on.this.day"),
          systemImage: "fork.knife.circle",
          description: Text(L10n.text("recording.first.meal"))
        )
        .frame(maxWidth: .infinity)
      }
    }
    .localizationTestControls()
    .navigationTitle(L10n.text("tab.nutrition"))
    // The picker row disappears when it becomes a progress indicator.
    // Only leaving the screen or switching dates should cancel the estimate.
    .onDisappear { photoRequest?.cancel() }
    .onChange(of: selectedDate) { photoRequest?.cancel() }
    .onChange(of: showTodayRequest, initial: true) { _, newValue in
      if newValue > 0 {
        selectedDate = .now
      }
    }
    .onChange(of: addRequest, initial: true) { _, newValue in
      if newValue > 0 {
        selectedDate = .now
        presentedSheet = .entry(nil)
      }
    }
    .toolbar {
      ToolbarItem(placement: .topBarTrailing) {
        Button {
          presentedSheet = .entry(nil)
        } label: {
          Label(L10n.text("core.add.food"), systemImage: "plus")
        }
        .accessibilityIdentifier("nutrition.add")
        .accessibilityLabel(L10n.text("core.add.food"))
      }
    }
    .sheet(
      isPresented: Binding(
        get: { presentedSheet != nil },
        set: { if !$0 { presentedSheet = nil } }
      )
    ) {
      if let sheet = presentedSheet {
        switch sheet {
        case .entry(let entry):
          FoodEntryEditor(date: selectedDate, entry: entry, onSaved: { selectedDate = $0 })
        case .recentPicker:
          RecentFoodPickerSheet(selectedDate: selectedDate)
        case .presetPicker:
          FoodPresetLogSheet(selectedDate: selectedDate)
        case .mealPicker:
          MealTemplateLogSheet(selectedDate: selectedDate)
        case .copyPicker:
          CopyMealSheet(selectedDate: selectedDate)
        }
      }
    }
    .alert(L10n.text("core.delete.this.food.record"), isPresented: deletionAlertBinding, presenting: pendingDeletion) { entry in
      Button(L10n.text("core.delete"), role: .destructive) {
        delete(entry)
      }
      Button(L10n.text("core.cancel"), role: .cancel) { pendingDeletion = nil }
    } message: { _ in
      Text(L10n.text("core.nutrition.totals.for.this.day.will.update.immediately"))
    }
    .alert(L10n.text("core.action.failed"), isPresented: actionErrorBinding) {
      Button(L10n.text("core.ok.201"), role: .cancel) { actionErrorMessage = nil }
    } message: {
      Text(actionErrorMessage?.text ?? "")
    }
    .confirmationDialog(
      L10n.text("core.no.food.records.on.this.day.279"), isPresented: $showEmptyDietConfirmation, titleVisibility: .visible
    ) {
      Button(L10n.text("core.confirm.no.intake.and.mark.complete")) { confirmSelectedDay() }
      Button(L10n.text("core.keep.logging"), role: .cancel) {}
    } message: {
      Text(L10n.text("core.missing.records.are.not.automatically.treated.as.0.kcal.use.this.only.when.you.confir"))
    }
  }

  private var displayedDayCoverage: NutrientSources {
    dayEntries.isEmpty && !confirmedToday ? .init() : .common(dayEntries)
  }

  private var daySummarySection: some View {
    Section(L10n.text("core.daily.nutrition")) {
      summaryRow(L10n.text("core.calories.284"), value: displayedDayCoverage.has(.calories) ? dayTotals.calories : nil, unit: "kcal")
      summaryRow(L10n.text("core.carbs"), value: displayedDayCoverage.has(.carbohydrates) ? dayTotals.carbohydrates : nil, unit: "g")
      summaryRow(L10n.text("core.protein"), value: displayedDayCoverage.has(.protein) ? dayTotals.protein : nil, unit: "g")
      summaryRow(L10n.text("core.fat"), value: displayedDayCoverage.has(.fat) ? dayTotals.fat : nil, unit: "g")
      if !dayEntries.isEmpty && !NutrientSources.common(dayEntries).has(.calories) {
        Text(L10n.text("core.no.nutrition.values.in.this.day.s.records"))
          .font(.caption)
          .foregroundStyle(.secondary)
      }
      if confirmedToday {
        Label(L10n.text("core.food.records.for.this.date.confirmed.complete"), systemImage: "checkmark.circle.fill")
          .foregroundStyle(.green)
          .accessibilityIdentifier("nutrition.dietComplete")
      } else {
        Button(L10n.text("core.confirm.food.records.for.this.date.are.complete")) {
          if dayEntries.isEmpty { showEmptyDietConfirmation = true } else { confirmSelectedDay() }
        }
        .disabled(!NutrientSources.common(dayEntries).has(.calories) || selectedDayKey > AnalysisFingerprint.localDate(.now, timeZone: .current))
        .accessibilityIdentifier("nutrition.confirmDiet")
      }
    }
  }

  private func summaryRow(_ title: String, value: Double?, unit: String) -> some View {
    LabeledContent(title) {
      Text("\(NutritionFormatting.number(value)) \(unit)")
        .monospacedDigit()
        .foregroundStyle(value == 0 ? .secondary : .primary)
    }
  }

  @ViewBuilder
  private func mealSection(_ mealType: MealType) -> some View {
    let mealEntries = dayEntries.filter { $0.mealType == mealType }
    if !mealEntries.isEmpty {
      let totals = NutritionMath.totals(of: mealEntries)
      Section {
        ForEach(mealEntries) { entry in
          Button {
            presentedSheet = .entry(entry)
          } label: {
            FoodLogRow(entry: entry)
              .frame(maxWidth: .infinity, alignment: .leading)
              .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .swipeActions {
            Button(L10n.text("core.delete"), role: .destructive) { pendingDeletion = entry }
          }
        }
      } header: {
        HStack {
          Label(mealType.title, systemImage: mealType.systemImage)
          Spacer()
          if !NutrientSources.common(mealEntries).has(.calories) {
            Text(L10n.text("core.nutrition.values.not.entered"))
          } else {
            Text("\(NutritionFormatting.number(totals.calories, fraction: 0)) kcal")
              .monospacedDigit()
          }
        }
      }
    }
  }

  private var deletionAlertBinding: Binding<Bool> {
    Binding(get: { pendingDeletion != nil }, set: { if !$0 { pendingDeletion = nil } })
  }

  private var actionErrorBinding: Binding<Bool> {
    Binding(get: { actionErrorMessage != nil }, set: { if !$0 { actionErrorMessage = nil } })
  }

  private func delete(_ entry: FoodLogEntry) {
    modelContext.delete(entry)
    do {
      try modelContext.save()
      pendingDeletion = nil
    } catch {
      modelContext.rollback()
      pendingDeletion = nil
      actionErrorMessage = L10n.Message(resolving: { L10n.text("core.delete.failed.please.try.again" , String(describing: error.localizedDescription)) })
    }
  }

  private func confirmSelectedDay() {
    do {
      let fingerprint = try AnalysisFingerprint.foodLogs(dayEntries)
      let zone = TimeZone.current.identifier
      let existing = dietConfirmations.first {
        $0.localDate == selectedDayKey && $0.timeZoneIdentifier == zone
      }
      let value = DietCompletenessValue(
        id: existing?.id ?? UUID(), localDate: selectedDayKey,
        timeZoneIdentifier: zone, confirmedAt: .now, foodLogFingerprint: fingerprint)
      try ManualRecordValidation.validate(value)
      if let existing {
        existing.apply(value)
      } else {
        modelContext.insert(DietLogCompleteness(value: value))
      }
      try modelContext.save()
    } catch {
      modelContext.rollback()
      actionErrorMessage = L10n.Message(resolving: { L10n.text("core.could.not.confirm.complete.food.records.please.try.again") })
    }
  }
}

private struct FoodLogRow: View {
  let entry: FoodLogEntry

  var body: some View {
    VStack(alignment: .leading, spacing: 5) {
      HStack {
        Text(entry.name).font(.body.weight(.medium))
        Spacer()
        Text("\(NutritionFormatting.number(entry.recorded(.calories), fraction: 0)) kcal")
          .font(.subheadline.monospacedDigit())
      }
      Text(
        "\(NutritionFormatting.number(entry.quantity, fraction: 2)) × \(entry.servingDescription)"
      )
      .font(.caption)
      .foregroundStyle(.secondary)
      if !entry.sources.has(.calories) {
        Text(L10n.text("core.nutrition.values.not.entered"))
          .font(.caption2)
          .foregroundStyle(.orange)
      } else {
        Text(
          L10n.text("core.carbs.g.protein.g.fat.g" , String(describing: NutritionFormatting.number(entry.recorded(.carbohydrates))), String(describing: NutritionFormatting.number(entry.recorded(.protein))), String(describing: NutritionFormatting.number(entry.recorded(.fat))))
        )
        .font(.caption2)
        .foregroundStyle(.tertiary)
      }
    }
    .contentShape(Rectangle())
    .accessibilityElement(children: .combine)
  }
}

private struct FoodEntryEditor: View {
  @Environment(\.dismiss) private var dismiss
  @Environment(\.modelContext) private var modelContext

  let entry: FoodLogEntry?
  let onSaved: (Date) -> Void
  @State private var initialDraft: FoodNutritionDraft
  @State private var initialMeal: MealType
  @State private var initialDate: Date
  @State private var sourceSheet: NutritionSheet?
  @State private var sourceSavedDate: Date?
  @State private var showDiscard = false
  @State private var editTotals = false

  @State private var draft: FoodNutritionDraft
  @State private var mealType: MealType
  @State private var loggedAt: Date
  @State private var notes: String
  @State private var saveAsPreset = false
  @State private var errorMessage: L10n.Message?

  init(date: Date, entry: FoodLogEntry?, onSaved: @escaping (Date) -> Void = { _ in }) {
    self.entry = entry
    _notes = State(initialValue: entry?.notes ?? "")
    self.onSaved = onSaved
    let seedDraft = entry.map(FoodNutritionDraft.fromEntry) ?? FoodNutritionDraft()
    let seedMeal = entry?.mealType ?? MealType.defaultForTime()
    let seedDate = entry?.loggedAt ?? date.withCurrentTime()
    _initialDraft = State(initialValue: seedDraft)
    _initialMeal = State(initialValue: seedMeal)
    _initialDate = State(initialValue: seedDate)
    _draft = State(initialValue: seedDraft)
    _mealType = State(initialValue: seedMeal)
    _loggedAt = State(initialValue: seedDate)
  }

  @AppStorage(FoodLookup.preference) private var automatic = true
  @Query(sort: \FoodPreset.updatedAt, order: .reverse) private var presets: [FoodPreset]
  @Query(sort: \MealTemplate.updatedAt, order: .reverse) private var meals: [MealTemplate]
  @Query(sort: \FoodLogEntry.loggedAt, order: .reverse) private var history: [FoodLogEntry]
  @State private var saved = false
  @State private var invalidFields = Set<String>()
  private var resolved: FoodNutritionDraft {
    guard automatic, entry == nil, draft.sources.raw == 0 else { return draft }
    return FoodLookup.resolve(draft.name, presets: presets, meals: meals, history: history,
                              amount: draft.amount, mode: draft.inputMode) ?? draft
  }
  private var isValid: Bool { !saved && invalidFields.isEmpty && resolved.isValid }
  private var hasChanges: Bool {
    !invalidFields.isEmpty || notes != (entry?.notes ?? "") || draft != initialDraft || mealType != initialMeal || loggedAt != initialDate || saveAsPreset
  }

  var body: some View {
    NavigationStack {
      Form {
        if entry == nil {
          Section {
            Menu(L10n.text("recording.food.sources")) {
              Button(L10n.text("core.recent.records")) { sourceSheet = .recentPicker }
                .accessibilityIdentifier("nutrition.add.recent")
              Button(L10n.text("core.favorite.foods")) { sourceSheet = .presetPicker }
                .accessibilityIdentifier("nutrition.add.preset")
              Button(L10n.text("core.saved.meals")) { sourceSheet = .mealPicker }
                .accessibilityIdentifier("nutrition.add.meal")
              Button(L10n.text("core.copy.a.meal")) { sourceSheet = .copyPicker }
                .accessibilityIdentifier("nutrition.add.copy")
            }
            .accessibilityIdentifier("nutrition.entry.sources")
            if sourceSavedDate != nil {
              Text(L10n.text("recording.food.draft.retained"))
                .accessibilityIdentifier("nutrition.entry.draftRetained")
            }
          }
        }
        Section(L10n.text("core.food")) {
          TextField(L10n.text("core.name"), text: $draft.name)
            .accessibilityIdentifier("nutrition.entry.name")
          Picker(
            L10n.text("core.nutrition.basis"),
            selection: Binding(get: { draft.inputMode }, set: { draft.changeInputMode(to: $0) })
          ) {
            ForEach(PortionInputMode.allCases) { Text($0.title).tag($0) }
          }
          .modifier(CoreAdaptivePickerStyle())
          .accessibilityIdentifier("nutrition.entry.basis")
          if draft.inputMode == .perServing {
            TextField(L10n.text("core.portion.description"), text: $draft.servingDescription)
              .accessibilityIdentifier("nutrition.entry.serving")
          } else {
            LabeledContent(L10n.text("core.portion.description")) {
              Text(FoodPortionMath.per100gServingDescription)
                .foregroundStyle(.secondary)
            }
          }
          LabeledContent(draft.inputMode.amountTitle) {
            ValidatedDecimalField(value: $draft.amount, invalid: $invalidFields,
              identifier: "nutrition.entry.amount", precision: 2)
              .multilineTextAlignment(.trailing)
          }
          Picker(L10n.text("core.meal"), selection: $mealType) {
            ForEach(MealType.allCases) { Text($0.title).tag($0) }
          }
          DatePicker(
            L10n.text("core.record.time"),
            selection: $loggedAt,
            displayedComponents: [.date, .hourAndMinute]
          )
          .accessibilityIdentifier("nutrition.entry.loggedAt")
        }

        Section {
          perUnitField(L10n.text("core.calories"), nutrient: .calories, unit: "kcal")
          perUnitField(L10n.text("core.carbs"), nutrient: .carbohydrates, unit: "g")
          perUnitField(L10n.text("core.protein"), nutrient: .protein, unit: "g")
          perUnitField(L10n.text("core.fat"), nutrient: .fat, unit: "g")
        } header: {
          Text(draft.inputMode.nutrientSectionTitle)
        }

        Section {
          if resolved.sources.raw != draft.sources.raw {
            Text("\(resolved.name) · \(NutritionFormatting.number(resolved.canonicalQuantity, fraction: 2)) × \(resolved.canonicalServingDescription)")
            Button(L10n.text("food.adjust")) { draft = resolved }
          } else if !draft.sources.has(.calories) {
            Text(L10n.text("food.incomplete")).foregroundStyle(.secondary)
          }
          if editTotals {
            totalField(L10n.text("core.calories"), nutrient: .calories, unit: "kcal")
            totalField(L10n.text("settings.carbs"), nutrient: .carbohydrates, unit: "g")
            totalField(L10n.text("settings.protein"), nutrient: .protein, unit: "g")
            totalField(L10n.text("settings.fat"), nutrient: .fat, unit: "g")
          } else {
            Text(previewText).monospacedDigit()
          }
          Button(editTotals ? L10n.text("recording.hide.totals") : L10n.text("recording.edit.totals")) { editTotals.toggle() }
            .accessibilityIdentifier("nutrition.entry.editTotals")
        } header: {
          Text(L10n.text("recording.entry.totals"))
        }

        TextField(L10n.text("review.mealNote"), text: $notes, axis: .vertical)
          .accessibilityIdentifier("nutrition.entry.notes")
        if entry == nil {
          Section {
            Toggle(L10n.text("core.also.save.as.a.favorite.food"), isOn: $saveAsPreset)
              .accessibilityIdentifier("nutrition.entry.savePreset")
          }
        }
      }
      .localizationTestControls()
    .navigationTitle(entry == nil ? L10n.text("core.log.food") : L10n.text("core.edit.food.record"))
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button(L10n.text("settings.cancel")) { if hasChanges { showDiscard = true } else { dismiss() } }
        }
        ToolbarItem(placement: .confirmationAction) {
          Button(L10n.text("core.save"), action: save)
            .disabled(!isValid)
            .accessibilityIdentifier("nutrition.entry.save")
        }
        NutritionKeyboardDoneToolbar()
      }
      .interactiveDismissDisabled(hasChanges)
      .alert(L10n.text("recording.discard.food.draft.question"), isPresented: $showDiscard) {
        Button(L10n.text("recording.discard.draft"), role: .destructive) { dismiss() }
        Button(L10n.text("core.keep.editing"), role: .cancel) {}
      }
      .sheet(
        item: $sourceSheet,
        onDismiss: {
          if let date = sourceSavedDate, !hasChanges {
            onSaved(date)
            dismiss()
          }
        }
      ) { source in
        switch source {
        case .recentPicker:
          RecentFoodPickerSheet(selectedDate: loggedAt, onSaved: { sourceSavedDate = $0 })
        case .presetPicker:
          FoodPresetLogSheet(selectedDate: loggedAt, onSaved: { sourceSavedDate = $0 })
        case .mealPicker:
          MealTemplateLogSheet(selectedDate: loggedAt, onSaved: { sourceSavedDate = $0 })
        case .copyPicker: CopyMealSheet(selectedDate: loggedAt, onSaved: { sourceSavedDate = $0 })
        default: EmptyView()
        }
      }
      .alert(L10n.text("settings.saveFailed"), isPresented: errorBinding) {
        Button(L10n.text("settings.ok"), role: .cancel) { errorMessage = nil }
      } message: {
        Text(errorMessage?.text ?? "")
      }
    }
  }

  private var previewText: String {
    let totals = resolved.totals
    guard totals.isFinite else { return L10n.text("core.totals.preview.values.are.out.of.range.check.your.input") }
    return
      L10n.text("core.totals.preview.kcal.carbs.g.protein.g.fat.g" , String(describing: NutritionFormatting.number(resolved.sources.has(.calories) ? totals.calories : nil)), String(describing: NutritionFormatting.number(resolved.sources.has(.carbohydrates) ? totals.carbohydrates : nil)), String(describing: NutritionFormatting.number(resolved.sources.has(.protein) ? totals.protein : nil)), String(describing: NutritionFormatting.number(resolved.sources.has(.fat) ? totals.fat : nil)))
  }

  private func perUnitField(_ title: String, nutrient: NutrientKind, unit: String) -> some View {
    NutrientEditor(title: title, key: nutrient, draft: $draft, invalid: $invalidFields,
                   identifier: "nutrition.entry.perUnit.\(nutrient.rawValue)")
  }

  private func totalField(_ title: String, nutrient: NutrientKind, unit: String) -> some View {
    NutrientEditor(title: title, key: nutrient, draft: $draft, invalid: $invalidFields,
                   identifier: "nutrition.entry.total.\(nutrient.rawValue)", total: true)
  }

  private var errorBinding: Binding<Bool> {
    Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })
  }

  private func save() {
    guard isValid else {
      errorMessage = L10n.Message(resolving: { L10n.text("core.check.the.name.portion.and.nutrition.values.values.must.be.finite.and.nonnegative.and") })
      return
    }
    let draft = resolved
    saved = true
    let totals = draft.totals
    let quantity = draft.canonicalQuantity

    if let entry {
      let original = FoodLogEditorSnapshot(entry: entry)
      entry.notes = notes.trimmed.isEmpty ? nil : notes.trimmed
      entry.loggedAt = loggedAt
      entry.mealType = mealType
      entry.name = draft.name.trimmed
      entry.servingDescription = draft.canonicalServingDescription
      entry.quantity = quantity
      entry.calories = totals.calories
      entry.carbohydrates = totals.carbohydrates
      entry.protein = totals.protein
      entry.fat = totals.fat
      entry.nutritionSources = draft.sources.raw
      do {
        try modelContext.save()
        onSaved(loggedAt)
        dismiss()
      } catch {
        saved = false
        original.restore(into: entry)
        errorMessage = L10n.Message(resolving: { L10n.text("core.save.failed.your.changes.are.still.in.the.form.please.try.again" , String(describing: error.localizedDescription)) })
      }
    } else {
      let newEntry = draft.makeEntry(loggedAt: loggedAt, mealType: mealType)
      newEntry.notes = notes.trimmed.isEmpty ? nil : notes.trimmed
      modelContext.insert(newEntry)
      var insertedPreset: FoodPreset?
      if saveAsPreset {
        let preset = FoodPreset(
          name: draft.name.trimmed,
          servingDescription: draft.canonicalServingDescription,
          caloriesPerServing: draft.perUnit.calories,
          carbohydratesPerServing: draft.perUnit.carbohydrates,
          proteinPerServing: draft.perUnit.protein,
          fatPerServing: draft.perUnit.fat, nutritionSources: draft.sources.raw
        )
        modelContext.insert(preset)
        insertedPreset = preset
      }
      do {
        try modelContext.save()
        onSaved(loggedAt)
        dismiss()
      } catch {
        saved = false
        modelContext.delete(newEntry)
        if let insertedPreset { modelContext.delete(insertedPreset) }
        errorMessage = L10n.Message(resolving: { L10n.text("core.save.failed.your.input.is.still.in.the.form.please.try.again" , String(describing: error.localizedDescription)) })
      }
    }
  }
}

private struct FoodLogEditorSnapshot {
  let loggedAt: Date
  let mealTypeRaw: String
  let name: String
  let servingDescription: String
  let quantity: Double
  let calories: Double
  let carbohydrates: Double
  let protein: Double
  let fat: Double
  let notes: String?
  let nutritionSources: Int?

  init(entry: FoodLogEntry) {
    loggedAt = entry.loggedAt
    mealTypeRaw = entry.mealTypeRaw
    name = entry.name
    servingDescription = entry.servingDescription
    quantity = entry.quantity
    calories = entry.calories
    carbohydrates = entry.carbohydrates
    protein = entry.protein
    fat = entry.fat
    notes = entry.notes
    nutritionSources = entry.nutritionSources
  }

  func restore(into entry: FoodLogEntry) {
    entry.loggedAt = loggedAt
    entry.mealTypeRaw = mealTypeRaw
    entry.name = name
    entry.servingDescription = servingDescription
    entry.quantity = quantity
    entry.calories = calories
    entry.carbohydrates = carbohydrates
    entry.protein = protein
    entry.fat = fat
    entry.notes = notes
    entry.nutritionSources = nutritionSources
  }
}

/// 预设 / 最近记录共用的份量表单。
private struct FoodPortionFields: View {
  @Binding var draft: FoodNutritionDraft
  @Binding var mealType: MealType
  @Binding var loggedAt: Date

  var body: some View {
    Section(L10n.text("core.record.details")) {
      LabeledContent(L10n.text("core.nutrition.basis")) {
        Text(draft.inputMode == .per100g ? L10n.text("core.per.100.grams") : draft.canonicalServingDescription)
          .foregroundStyle(.secondary)
      }
      LabeledContent(draft.inputMode.amountTitle) {
        StableNumberField("0", value: $draft.amount, format: .number.precision(.fractionLength(0...2)).locale(L10n.locale))
          .keyboardType(.decimalPad)
          .multilineTextAlignment(.trailing)
          .accessibilityIdentifier("nutrition.portion.amount")
      }
      Picker(L10n.text("core.meal"), selection: $mealType) {
        ForEach(MealType.allCases) { Text($0.title).tag($0) }
      }
      DatePicker(
        L10n.text("core.record.time"),
        selection: $loggedAt,
        displayedComponents: [.date, .hourAndMinute]
      )
    }
    Section(L10n.text("core.nutrition.totals.preview")) {
      previewRow(L10n.text("core.calories.284"), value: draft.sources.has(.calories) ? draft.totals.calories : nil, unit: "kcal")
      previewRow(L10n.text("core.carbs"), value: draft.sources.has(.carbohydrates) ? draft.totals.carbohydrates : nil, unit: "g")
      previewRow(L10n.text("core.protein"), value: draft.sources.has(.protein) ? draft.totals.protein : nil, unit: "g")
      previewRow(L10n.text("core.fat"), value: draft.sources.has(.fat) ? draft.totals.fat : nil, unit: "g")
    }
  }

  private func previewRow(_ title: String, value: Double?, unit: String) -> some View {
    LabeledContent(title) {
      Text("\(NutritionFormatting.number(value)) \(unit)")
        .monospacedDigit()
    }
  }
}

/// Search belongs to food selection; the quantity editor keeps its primary action visible.
private struct FoodSelectionSearch: ViewModifier {
  @Binding var query: String
  let isSelecting: Bool
  let prompt: String

  @ViewBuilder
  func body(content: Content) -> some View {
    if isSelecting {
      content.searchable(text: $query, prompt: prompt)
    } else {
      content
    }
  }
}

private struct FoodPresetLogSheet: View {
  @Environment(\.dismiss) private var dismiss
  @Environment(\.modelContext) private var modelContext

  @Query(sort: \FoodPreset.name)
  private var presets: [FoodPreset]

  let selectedDate: Date
  var onSaved: (Date) -> Void = { _ in }

  @State private var searchText = ""
  @State private var activePreset: FoodPreset?
  @State private var draft = FoodNutritionDraft()
  @State private var mealType = MealType.defaultForTime()
  @State private var loggedAt = Date.now
  @State private var errorMessage: L10n.Message?

  private var filteredPresets: [FoodPreset] {
    let normalized = searchText.trimmed.lowercased()
    guard !normalized.isEmpty else { return presets }
    return presets.filter {
      $0.name.lowercased().contains(normalized)
        || $0.servingDescription.lowercased().contains(normalized)
    }
  }

  var body: some View {
    NavigationStack {
      List {
        if let preset = activePreset {
          Section(L10n.text("core.selected.food")) {
            VStack(alignment: .leading, spacing: 3) {
              Text(preset.name)
              Text(preset.servingDescription)
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Button(L10n.text("core.choose.again")) {
              activePreset = nil
            }
            .accessibilityIdentifier("nutrition.preset.reselect")
          }
          FoodPortionFields(draft: $draft, mealType: $mealType, loggedAt: $loggedAt)
        } else {
          Section(L10n.text("core.favorite.foods")) {
            if presets.isEmpty {
              Text(L10n.text("core.no.favorite.foods.yet.create.one.in.the.library"))
                .foregroundStyle(.secondary)
            } else if filteredPresets.isEmpty {
              Text(L10n.text("core.no.matching.favorite.foods.320"))
                .foregroundStyle(.secondary)
            } else {
              ForEach(filteredPresets) { preset in
                Button {
                  select(preset)
                } label: {
                  VStack(alignment: .leading, spacing: 3) {
                    Text(preset.name)
                    Text(
                      "\(preset.servingDescription) · \(NutritionFormatting.number(preset.caloriesPerServing, fraction: 0)) kcal"
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                  }
                  .frame(maxWidth: .infinity, alignment: .leading)
                  .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("foodPreset.log.\(preset.id.uuidString)")
              }
            }
          }
        }
      }
      .modifier(
        FoodSelectionSearch(query: $searchText, isSelecting: activePreset == nil, prompt: L10n.text("core.search.favorite.foods"))
      )
      .accessibilityIdentifier("nutrition.preset.search")
      .localizationTestControls()
    .navigationTitle(activePreset == nil ? L10n.text("core.favorite.foods") : L10n.text("core.log.favorite.food"))
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button(L10n.text("settings.cancel")) { dismiss() }
            .accessibilityIdentifier("nutrition.source.cancel")
        }
        if let preset = activePreset {
          ToolbarItem(placement: .confirmationAction) {
            Button(L10n.text("core.log")) { log(preset) }
              .disabled(!draft.isValid)
              .accessibilityIdentifier("nutrition.preset.log")
          }
        }
        NutritionKeyboardDoneToolbar()
      }
      .alert(L10n.text("core.save.failed"), isPresented: errorBinding) {
        Button(L10n.text("core.ok.201"), role: .cancel) { errorMessage = nil }
      } message: {
        Text(errorMessage?.text ?? "")
      }
    }
  }

  private var errorBinding: Binding<Bool> {
    Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })
  }

  private func select(_ preset: FoodPreset) {
    activePreset = preset
    draft = .fromPreset(preset)
    mealType = .defaultForTime()
    loggedAt = selectedDate.withCurrentTime()
  }

  private func log(_ preset: FoodPreset) {
    guard draft.isValid else {
      errorMessage = L10n.Message(resolving: { L10n.text("core.check.the.portion.it.must.be.finite.and.greater.than.0") })
      return
    }
    let entry = draft.makeEntry(loggedAt: loggedAt, mealType: mealType)
    modelContext.insert(entry)
    do {
      try modelContext.save()
      onSaved(loggedAt)
      dismiss()
    } catch {
      modelContext.delete(entry)
      errorMessage = L10n.Message(resolving: { L10n.text("core.save.failed.please.try.again" , String(describing: error.localizedDescription)) })
    }
  }
}

private struct RecentFoodPickerSheet: View {
  @Environment(\.dismiss) private var dismiss
  @Environment(\.modelContext) private var modelContext

  @Query(sort: \FoodLogEntry.loggedAt, order: .reverse)
  private var entries: [FoodLogEntry]

  let selectedDate: Date
  var onSaved: (Date) -> Void = { _ in }

  @State private var searchText = ""
  @State private var activeItem: RecentFoodItem?
  @State private var draft = FoodNutritionDraft()
  @State private var mealType = MealType.defaultForTime()
  @State private var loggedAt = Date.now
  @State private var errorMessage: L10n.Message?

  private var recentItems: [RecentFoodItem] {
    RecentFoodItem.deduplicated(from: entries.filter { $0.sources.has(.calories) }).filter { $0.matches(searchText) }
  }

  var body: some View {
    NavigationStack {
      List {
        if let item = activeItem {
          Section(L10n.text("core.selected.food")) {
            VStack(alignment: .leading, spacing: 3) {
              Text(item.name)
              Text(item.servingDescription)
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Button(L10n.text("core.choose.again")) { activeItem = nil }
              .accessibilityIdentifier("nutrition.recent.reselect")
          }
          FoodPortionFields(draft: $draft, mealType: $mealType, loggedAt: $loggedAt)
        } else {
          Section(L10n.text("core.recent.records")) {
            if recentItems.isEmpty {
              Text(L10n.text("core.no.reusable.historical.records.yet"))
                .foregroundStyle(.secondary)
            } else {
              ForEach(recentItems) { item in
                Button {
                  select(item)
                } label: {
                  VStack(alignment: .leading, spacing: 3) {
                    Text(item.name)
                    Text(
                      L10n.text("core.approx.kcal" , item.servingDescription, String(describing: NutritionFormatting.number(item.perUnit.calories, fraction: 0)), String(describing: FoodPortionMath.isPer100g(item.servingDescription) ? L10n.text("core.100") : L10n.text("core.servings")))
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                  }
                  .frame(maxWidth: .infinity, alignment: .leading)
                  .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("nutrition.recent.item.\(item.id)")
              }
            }
          }
        }
      }
      .modifier(
        FoodSelectionSearch(query: $searchText, isSelecting: activeItem == nil, prompt: L10n.text("core.search.recent.records"))
      )
      .accessibilityIdentifier("nutrition.recent.search")
      .localizationTestControls()
    .navigationTitle(activeItem == nil ? L10n.text("core.recent.records") : L10n.text("core.log.recent.food"))
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button(L10n.text("settings.cancel")) { dismiss() }
            .accessibilityIdentifier("nutrition.source.cancel")
        }
        if let item = activeItem {
          ToolbarItem(placement: .confirmationAction) {
            Button(L10n.text("core.log")) { log(item) }
              .disabled(!draft.isValid)
              .accessibilityIdentifier("nutrition.recent.log")
          }
        }
        NutritionKeyboardDoneToolbar()
      }
      .alert(L10n.text("core.save.failed"), isPresented: errorBinding) {
        Button(L10n.text("core.ok.201"), role: .cancel) { errorMessage = nil }
      } message: {
        Text(errorMessage?.text ?? "")
      }
    }
  }

  private var errorBinding: Binding<Bool> {
    Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })
  }

  private func select(_ item: RecentFoodItem) {
    activeItem = item
    draft = .fromRecent(item)
    mealType = .defaultForTime()
    loggedAt = selectedDate.withCurrentTime()
  }

  private func log(_ item: RecentFoodItem) {
    guard draft.isValid else {
      errorMessage = L10n.Message(resolving: { L10n.text("core.check.the.portion.it.must.be.finite.and.greater.than.0") })
      return
    }
    let entry = draft.makeEntry(loggedAt: loggedAt, mealType: mealType)
    modelContext.insert(entry)
    do {
      try modelContext.save()
      onSaved(loggedAt)
      dismiss()
    } catch {
      modelContext.delete(entry)
      errorMessage = L10n.Message(resolving: { L10n.text("core.save.failed.please.try.again" , String(describing: error.localizedDescription)) })
    }
  }
}

private struct MealTemplateLogSheet: View {
  @ScaledMetric(relativeTo: .body) private var quantityWidth = 72.0
  @Environment(\.dismiss) private var dismiss
  @Environment(\.modelContext) private var modelContext

  @Query(sort: \MealTemplate.name)
  private var templates: [MealTemplate]

  let selectedDate: Date
  var onSaved: (Date) -> Void = { _ in }

  @State private var activeTemplate: MealTemplate?
  @State private var quantities: [UUID: Double] = [:]
  @State private var mealType = MealType.defaultForTime()
  @State private var loggedAt = Date.now
  @State private var errorMessage: L10n.Message?

  var body: some View {
    NavigationStack {
      List {
        if let template = activeTemplate {
          Section(L10n.text("core.record.details")) {
            Picker(L10n.text("core.meal"), selection: $mealType) {
              ForEach(MealType.allCases) { Text($0.title).tag($0) }
            }.accessibilityIdentifier("nutrition.meal.type")
            DatePicker(
              L10n.text("core.record.time"),
              selection: $loggedAt,
              displayedComponents: [.date, .hourAndMinute]
            )
          }

          Section(L10n.text("core.food.portions.adjust.separately")) {
            ForEach(template.sortedItems) { item in
              HStack {
                VStack(alignment: .leading, spacing: 3) {
                  Text(item.nameSnapshot)
                  Text(item.servingDescriptionSnapshot)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                Spacer()
                StableNumberField(
                  L10n.text("core.quantity"),
                  value: quantityBinding(
                    for: item.id, fallback: item.quantity,
                    unitFactor: FoodPortionMath.isPer100g(item.servingDescriptionSnapshot) ? 100 : 1
                  ),
                  format: .number.precision(.fractionLength(0...2)).locale(L10n.locale)
                )
                .keyboardType(.decimalPad)
                .multilineTextAlignment(.trailing)
                .frame(maxWidth: quantityWidth)
                .accessibilityIdentifier("nutrition.meal.quantity.\(item.id.uuidString)")
                Text(FoodPortionMath.isPer100g(item.servingDescriptionSnapshot) ? "g" : L10n.text("core.servings"))
                  .font(.caption).foregroundStyle(.secondary)
              }
            }
          }

          Section(L10n.text("core.nutrition.totals.preview.for.this.entry")) {
            let coverage = NutrientSources.common(FoodLogFactory.entries(
              from: template, mealType: mealType, loggedAt: loggedAt))
            previewRow(L10n.text("core.calories.284"), value: coverage.has(.calories) ? totals(for: template).calories : nil, unit: "kcal")
            previewRow(L10n.text("core.carbs"), value: coverage.has(.carbohydrates) ? totals(for: template).carbohydrates : nil, unit: "g")
            previewRow(L10n.text("core.protein"), value: coverage.has(.protein) ? totals(for: template).protein : nil, unit: "g")
            previewRow(L10n.text("core.fat"), value: coverage.has(.fat) ? totals(for: template).fat : nil, unit: "g")
          }

          Section {
            Button(L10n.text("core.log.this.meal")) { apply(template) }
              .accessibilityIdentifier("nutrition.meal.apply")
            Button(L10n.text("core.choose.a.different.saved.meal")) { activeTemplate = nil }
              .accessibilityIdentifier("nutrition.meal.reselect")
          }
        } else {
          Section(L10n.text("core.saved.meals")) {
            if templates.isEmpty {
              Text(L10n.text("core.no.saved.meals.yet.create.one.in.the.library"))
                .foregroundStyle(.secondary)
            } else {
              ForEach(templates) { template in
                Button {
                  select(template)
                } label: {
                  VStack(alignment: .leading, spacing: 3) {
                    Text(template.name)
                    Text(L10n.text("core.foods", template.items.count))
                      .font(.caption)
                      .foregroundStyle(.secondary)
                  }
                  .frame(maxWidth: .infinity, alignment: .leading)
                  .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(template.items.isEmpty)
                .accessibilityIdentifier("nutrition.meal.template.\(template.id.uuidString)")
              }
            }
          }
        }
      }
      .localizationTestControls()
    .navigationTitle(activeTemplate == nil ? L10n.text("core.log.saved.meal") : L10n.text("core.adjust.saved.meal.portions"))
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button(L10n.text("settings.cancel")) { dismiss() }
            .accessibilityIdentifier("nutrition.source.cancel")
        }
        NutritionKeyboardDoneToolbar()
      }
      .alert(L10n.text("core.save.failed"), isPresented: errorBinding) {
        Button(L10n.text("core.ok.201"), role: .cancel) { errorMessage = nil }
      } message: {
        Text(errorMessage?.text ?? "")
      }
    }
  }

  private var errorBinding: Binding<Bool> {
    Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })
  }

  private func select(_ template: MealTemplate) {
    activeTemplate = template
    quantities = Dictionary(
      uniqueKeysWithValues: template.sortedItems.map { ($0.id, $0.quantity) })
    mealType = .defaultForTime()
    loggedAt = selectedDate.withCurrentTime()
  }

  private func quantityBinding(for id: UUID, fallback: Double, unitFactor: Double) -> Binding<
    Double
  > {
    Binding(
      get: { (quantities[id] ?? fallback) * unitFactor },
      set: { quantities[id] = $0 / unitFactor }
    )
  }

  private func totals(for template: MealTemplate) -> NutritionValues {
    template.sortedItems.reduce(into: NutritionValues()) { result, item in
      let quantity = quantities[item.id] ?? item.quantity
      result =
        result
        + NutritionValues(
          calories: item.caloriesPerServing * quantity,
          carbohydrates: item.carbohydratesPerServing * quantity,
          protein: item.proteinPerServing * quantity,
          fat: item.fatPerServing * quantity
        )
    }
  }

  private func previewRow(_ title: String, value: Double?, unit: String) -> some View {
    LabeledContent(title) {
      Text("\(NutritionFormatting.number(value)) \(unit)")
        .monospacedDigit()
    }
  }

  private func apply(_ template: MealTemplate) {
    let entries = FoodLogFactory.entries(
      from: template,
      quantities: quantities,
      mealType: mealType,
      loggedAt: loggedAt
    )
    guard !entries.isEmpty, entries.allSatisfy({ $0.isValid && $0.sources.has(.calories) }) else {
      errorMessage = L10n.Message(resolving: { L10n.text("core.a.food.has.an.invalid.quantity.check.and.try.again.quantities.must.be.finite.and.grea") })
      return
    }
    for entry in entries { modelContext.insert(entry) }
    do {
      try modelContext.save()
      onSaved(loggedAt)
      dismiss()
    } catch {
      for entry in entries { modelContext.delete(entry) }
      errorMessage = L10n.Message(resolving: { L10n.text("core.save.failed.please.try.again" , String(describing: error.localizedDescription)) })
    }
  }
}

private struct CopyMealSheet: View {
  @Environment(\.dismiss) private var dismiss
  @Environment(\.modelContext) private var modelContext

  @Query(sort: \FoodLogEntry.loggedAt, order: .reverse)
  private var entries: [FoodLogEntry]

  let selectedDate: Date
  var onSaved: (Date) -> Void = { _ in }

  @State private var sourceDate = Calendar.current.date(byAdding: .day, value: -1, to: .now) ?? .now
  @State private var sourceMeal: MealType = .dinner
  @State private var targetMeal = MealType.defaultForTime()
  @State private var showConfirmation = false
  @State private var errorMessage: L10n.Message?

  private var sourceEntries: [FoodLogEntry] {
    entries.filter {
      Calendar.current.isDate($0.loggedAt, inSameDayAs: sourceDate) && $0.mealType == sourceMeal
    }
  }

  private var sourceTotals: NutritionValues {
    NutritionMath.totals(of: sourceEntries)
  }

  var body: some View {
    NavigationStack {
      List {
        Section(L10n.text("core.source.meal.to.copy")) {
          DatePicker(L10n.text("core.date"), selection: $sourceDate, displayedComponents: .date)
            .accessibilityIdentifier("nutrition.copy.sourceDate")
          HStack {
            Button(L10n.text("core.yesterday")) {
              sourceDate = Calendar.current.date(byAdding: .day, value: -1, to: .now) ?? .now
            }
            Spacer()
            Button(L10n.text("core.today.340")) { sourceDate = .now }.accessibilityIdentifier("nutrition.copy.today")
          }.buttonStyle(.borderless)
          Picker(L10n.text("core.meal"), selection: $sourceMeal) {
            ForEach(MealType.allCases) { Text($0.title).tag($0) }
          }.accessibilityIdentifier("nutrition.copy.sourceMeal")
        }

        Section(L10n.text("core.destination")) {
          LabeledContent(L10n.text("core.date")) {
            Text(selectedDate.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted).locale(L10n.locale)))
              .foregroundStyle(.secondary)
          }
          Picker(L10n.text("core.meal"), selection: $targetMeal) {
            ForEach(MealType.allCases) { Text($0.title).tag($0) }
          }.accessibilityIdentifier("nutrition.copy.targetMeal")
        }

        Section(L10n.text("core.preview")) {
          if sourceEntries.isEmpty {
            Text(L10n.text("core.no.records.to.copy.for.this.date.and.meal"))
              .foregroundStyle(.secondary)
          } else {
            LabeledContent(L10n.text("core.number.of.records")) {
              Text(L10n.text("core.entries", sourceEntries.count)).monospacedDigit()
            }
            previewRow(L10n.text("settings.calories"), value: NutrientSources.common(sourceEntries).has(.calories) ? sourceTotals.calories : nil, unit: "kcal")
            previewRow(L10n.text("settings.carbs"), value: NutrientSources.common(sourceEntries).has(.carbohydrates) ? sourceTotals.carbohydrates : nil, unit: "g")
            previewRow(L10n.text("settings.protein"), value: NutrientSources.common(sourceEntries).has(.protein) ? sourceTotals.protein : nil, unit: "g")
            previewRow(L10n.text("settings.fat"), value: NutrientSources.common(sourceEntries).has(.fat) ? sourceTotals.fat : nil, unit: "g")
          }
        }

        Section {
          Button(L10n.text("core.copy.to.destination.meal")) { showConfirmation = true }
            .disabled(sourceEntries.isEmpty)
            .accessibilityIdentifier("nutrition.copy.confirm")
        }
      }
      .localizationTestControls()
    .navigationTitle(L10n.text("core.copy.a.meal"))
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button(L10n.text("settings.cancel")) { dismiss() }
            .accessibilityIdentifier("nutrition.source.cancel")
        }
      }
      .confirmationDialog(
        L10n.text("core.copy.records", sourceEntries.count),
        isPresented: $showConfirmation,
        titleVisibility: .visible
      ) {
        Button(L10n.text("core.copy")) { performCopy() }
        Button(L10n.text("core.cancel"), role: .cancel) {}
      } message: {
        Text(
          L10n.text("core.copy.to" , String(describing: selectedDate.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted).locale(L10n.locale))), String(describing: targetMeal.title))
        )
      }
      .alert(L10n.text("core.save.failed"), isPresented: errorBinding) {
        Button(L10n.text("core.ok.201"), role: .cancel) { errorMessage = nil }
      } message: {
        Text(errorMessage?.text ?? "")
      }
    }
  }

  private func previewRow(_ title: String, value: Double?, unit: String) -> some View {
    LabeledContent(title) {
      Text("\(NutritionFormatting.number(value)) \(unit)")
        .monospacedDigit()
    }
  }

  private var errorBinding: Binding<Bool> {
    Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })
  }

  private func performCopy() {
    let copies = FoodLogCopier.entries(
      copying: sourceEntries,
      to: selectedDate,
      mealType: targetMeal
    )
    guard !copies.isEmpty, copies.allSatisfy({ $0.isValid && $0.sources.has(.calories) }) else {
      errorMessage = L10n.Message(resolving: { L10n.text("core.a.record.has.invalid.data.and.cannot.be.copied") })
      return
    }
    for entry in copies { modelContext.insert(entry) }
    do {
      try modelContext.save()
      onSaved(selectedDate)
      dismiss()
    } catch {
      for entry in copies { modelContext.delete(entry) }
      errorMessage = L10n.Message(resolving: { L10n.text("core.save.failed.please.try.again" , String(describing: error.localizedDescription)) })
    }
  }
}

extension Date {
  fileprivate func withCurrentTime(calendar: Calendar = .current) -> Date {
    FoodLogCopier.mergedDate(on: self, preservingTimeOf: .now, calendar: calendar)
  }
}

struct NutrientEditor: View {
  let title: String
  let key: NutrientKind
  @Binding var draft: FoodNutritionDraft
  @Binding var invalid: Set<String>
  let identifier: String
  var total = false
  @State private var locale = L10n.locale
  @State private var raw: String?
  @FocusState private var focused: Bool

  var body: some View {
    let values = total ? draft.totals : draft.perUnit
    let display = draft.sources.has(key)
      ? values.value(for: key).formatted(.number.grouping(.never).precision(.fractionLength(0...4)).locale(locale)) : ""
    LabeledContent(title) {
      HStack {
        TextField("—", text: Binding(get: { raw ?? display }, set: { text in
          raw = text
          let value = DecimalInput.parse(text, locale: locale)
          guard text.isEmpty || value?.isValidNonnegativeNumber == true else {
            invalid.insert(identifier)
            return
          }
          invalid.remove(identifier)
          draft.edit(key, value: value, total: total)
        }))
        .focused($focused)
        .onChange(of: focused) { _, active in
          if !active && !invalid.contains(identifier) { raw = nil }
        }
        .keyboardType(.decimalPad)
        .foregroundStyle(invalid.contains(identifier) ? Color.red : .primary)
        .multilineTextAlignment(.trailing)
        .accessibilityIdentifier(identifier)
        Text(key.unit).foregroundStyle(.secondary)
      }
    }
  }
}
