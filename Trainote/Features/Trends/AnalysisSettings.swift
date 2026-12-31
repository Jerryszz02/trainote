import SwiftUI

struct AnalysisSettings: View {
  @Environment(\.dismiss) private var dismiss
  let model: TrendViewModel
  @State private var draft: AnalysisOptions
  @State private var original: AnalysisOptions
  @State private var preview = false
  @State private var discard = false

  init(model: TrendViewModel) {
    self.model = model
    _draft = State(initialValue: model.records.preferences.options)
    _original = State(initialValue: model.records.preferences.options)
  }

  private var previewValues: NutritionTargets? {
    guard let input = model.input, input.allowsPersonalAdvice,
          let weight = input.weights.filter({ $0.measuredAt <= input.asOf }).max(by: { $0.measuredAt < $1.measuredAt }),
          let calories = input.currentManualTargets?.calories ?? model.result?.proposal?.targets.calories,
          let direction = input.profile?.goalDirection else { return nil }
    let coefficient = draft.proteinFactor ?? TrendRules().proteinPerKilogram(direction)
    return TrendNutrition.targets(calories: calories, protein: weight.kilograms * coefficient,
      fatFraction: draft.fatFraction ?? TrendRules().fatFraction)
  }

  var body: some View {
    Form {
      Section(L10n.text("analysis.measurements")) {
        ForEach($draft.measurements) { $row in
          DatePicker(L10n.text("core.date"), selection: $row.date, in: ...model.now(), displayedComponents: .date)
          optionalNumber("analysis.waist", $row.waist, 20...300, 80, 0.5)
          optionalNumber("analysis.fat", $row.bodyFat, 1...80, 20, 0.1)
        }.onDelete { draft.measurements.remove(atOffsets: $0) }
        Button(L10n.text("analysis.addMeasurement")) {
          draft.measurements.append(.init(date: model.now()))
        }
      }
      Section(L10n.text("analysis.phases")) {
        ForEach($draft.periods) { $period in
          Picker(L10n.text("analysis.phases"), selection: $period.phase) {
            ForEach(AnalysisOptions.Phase.allCases, id: \.self) { phase in
              Text(L10n.text("phase.\(phase.rawValue)")).tag(phase)
            }
          }
          DatePicker(L10n.text("analysis.start"), selection: $period.start, displayedComponents: .date)
          DatePicker(L10n.text("analysis.resume"), selection: $period.end, displayedComponents: .date)
          Toggle(L10n.text("analysis.pause"), isOn: $period.pause)
        }.onDelete { draft.periods.remove(atOffsets: $0) }
        Button(L10n.text("analysis.addPhase")) {
          let start = model.calendar.start(model.now())
          draft.periods.append(.init(phase: .travel, start: start,
            end: model.calendar.adding(days: 7, to: start), pause: false))
        }
      }
      Section(L10n.text("analysis.macros")) {
        optionalNumber("analysis.proteinFactor", $draft.proteinFactor, 1...2.5, 1.8, 0.1)
        optionalNumber("analysis.fatShare", $draft.fatFraction, 0.20...0.35, 0.25, 0.01, percent: true)
        if let values = previewValues {
          Text(L10n.text("analysis.preview", NutritionFormatting.number(values.carbohydrates),
            NutritionFormatting.number(values.protein), NutritionFormatting.number(values.fat)))
        } else { Text(L10n.text("analysis.noPreview")).foregroundStyle(.secondary) }
        Button(L10n.text("analysis.reset")) { draft.proteinFactor = nil; draft.fatFraction = nil }
      }
      sources
      if let message = model.errorMessage { Text(message).foregroundStyle(.red) }
      Button(L10n.text("core.save")) { preview = true }
        .disabled(draft == original || !draft.valid || (previewValues == nil &&
          (draft.proteinFactor != nil || draft.fatFraction != nil) &&
          (draft.proteinFactor != original.proteinFactor || draft.fatFraction != original.fatFraction)))
    }
    .navigationTitle(L10n.text("analysis.settings"))
    .navigationBarBackButtonHidden(draft != original)
    .toolbar {
      if draft != original {
        ToolbarItem(placement: .cancellationAction) {
          Button(L10n.text("core.cancel")) { discard = true }
        }
      }
    }
    .confirmationDialog(L10n.text("recording.discard.food.draft.question"), isPresented: $discard) {
      Button(L10n.text("recording.discard.draft"), role: .destructive) { dismiss() }
    }
    .confirmationDialog(L10n.text("analysis.confirm"), isPresented: $preview, titleVisibility: .visible) {
      Button(L10n.text("core.save")) { if model.saveOptions(draft) { original = draft; dismiss() } }
    }
  }

  @ViewBuilder private var sources: some View {
    Section(L10n.text("analysis.sources")) {
      ForEach(HealthDataType.allCases.filter { $0 != .bodyMass }, id: \.self) { type in
        if let sources = model.availableSources[type], !sources.isEmpty {
          Picker(L10n.text("source.\(type.rawValue)"), selection: $draft.sourceByType[type.rawValue]) {
            Text(L10n.text("analysis.default")).tag(Optional<String>.none)
            ForEach(sources, id: \.bundleIdentifier) { source in
              Text(source.name).tag(Optional(source.bundleIdentifier))
            }
          }
        }
      }
      Button(L10n.text("analysis.reset")) { draft.sourceByType = [:] }
    }
    let rows = (model.input?.health.linkedWorkouts ?? []) + (model.input?.health.externalWorkouts ?? [])
    let matches = rows.filter { !$0.possibleDuplicateIDs.isEmpty || draft.unlinkedWorkouts.contains($0.id) }
    if !matches.isEmpty {
      Section(L10n.text("analysis.linked")) {
        ForEach(matches) { row in
          Toggle(row.start.formatted(.dateTime.month().day().hour().minute().locale(L10n.locale)),
            isOn: Binding(get: { !draft.unlinkedWorkouts.contains(row.id) }, set: { linked in
              draft.unlinkedWorkouts.removeAll { $0 == row.id }
              if !linked { draft.unlinkedWorkouts.append(row.id) }
            }))
        }
      }
    }
  }

  @ViewBuilder private func optionalNumber(_ key: String, _ value: Binding<Double?>,
      _ range: ClosedRange<Double>, _ initial: Double, _ step: Double, percent: Bool = false) -> some View {
    Toggle(L10n.text(key), isOn: Binding(get: { value.wrappedValue != nil },
      set: { value.wrappedValue = $0 ? initial : nil }))
    if let number = value.wrappedValue {
      Stepper(value: Binding(get: { number }, set: { value.wrappedValue = ($0 * 100).rounded() / 100 }),
              in: range, step: step) {
        Text(NutritionFormatting.number(percent ? 100 * number : number) + (percent ? "%" : ""))
      }.accessibilityLabel(L10n.text(key))
    }
  }
}
