import SwiftData
import SwiftUI

struct TodayView: View {
  @Environment(\.modelContext) private var modelContext
  @Environment(\.scenePhase) private var scenePhase
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @State private var currentDate = Date.now
  @State private var saveError: L10n.Message?
  @Query(sort: \Routine.updatedAt, order: .reverse) private var routines: [Routine]

  @Query(sort: \FoodLogEntry.loggedAt, order: .reverse)
  private var foodEntries: [FoodLogEntry]

  @Query(sort: \Workout.startedAt, order: .reverse)
  private var workouts: [Workout]

  @Query(sort: \NutritionGoal.updatedAt, order: .reverse)
  private var goals: [NutritionGoal]
  @Query(sort: \NutritionGoalRevision.effectiveAt, order: .reverse)
  private var goalRevisions: [NutritionGoalRevision]

  let onStartWorkout: () -> Void
  let onLogFood: () -> Void
  var onOpenNutrition: () -> Void = {}
  var onOpenTemplates: () -> Void = {}
  var onOpenRecovery: () -> Void = {}
  var onOpenSettings: () -> Void = {}
  var onOpenCheckIn: (CheckInValue, @escaping () -> Void) -> Void = { _, _ in }
  var recoveryIntegration: HealthRecoveryIntegration? = nil
  var trainingAdvice: TrainingAdviceController? = nil
  var reportIntegration: HealthReportIntegration? = nil

  private var todayEntries: [FoodLogEntry] {
    foodEntries.filter { Calendar.current.isDate($0.loggedAt, inSameDayAs: currentDate) }
  }

  private var todayWorkouts: [Workout] {
    workouts.filter { Calendar.current.isDate($0.startedAt, inSameDayAs: currentDate) }
  }

  private var summary: DailyNutritionSummary {
    DailyNutritionSummary(
      entries: todayEntries,
      historicalTargets: NutritionGoalHistory.targets(
        on: currentDate, history: goalRevisions.map(\.value),
        legacyCurrent: NutritionGoalHistory.targets(from: goals.first)
      )
      .map(TrendNutrition.displayed))
  }

  private func preview(_ input: ReportInput, reports: HealthReportIntegration) -> some View {
    let copy = ReviewCopy(input: input)
    return NavigationLink {
      HealthReportsView(integration: reports, type: input.reportType)
    } label: {
      VStack(alignment: .leading, spacing: 6) {
        Label(L10n.text(copy.weekly ? "review.week" : "review.day"), systemImage: "doc.text")
          .font(.headline)
        Text(copy.lead)
        if !copy.weekly && !copy.factsOnly {
          if let plan = routines.first(where: { $0.id == reports.advice.selectedRoutineID }) {
            Text(L10n.text("review.plan", plan.name))
          }
          if let first = LocalReportGenerator().make(input).recommendations.first {
            Text(copy.action(first))
          }
        }
      }
      .font(.subheadline).multilineTextAlignment(.leading)
      .frame(maxWidth: .infinity, alignment: .leading).padding()
      .background(.background, in: RoundedRectangle(cornerRadius: 16))
    }
    .buttonStyle(.plain)
    .accessibilityIdentifier(copy.weekly ? "today.lastWeek" : "today.brief")
  }

  var body: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 20) {
        header
        quickActions
        Text(L10n.text("interaction.today.recorded")).font(.headline)
        trainingSummary
        Button(action: onOpenNutrition) {
          HStack {
            Label(L10n.text("interaction.today.foodCount", todayEntries.count), systemImage: "fork.knife")
            Spacer()
            Image(systemName: "chevron.right").accessibilityHidden(true)
          }
        }
        .accessibilityIdentifier("today.nutritionSummary")
        nutrientGrid
        routineShortcuts
        if let reports = reportIntegration {
          if let input = reports.shortToday { preview(input, reports: reports) }
          if let input = reports.lastWeek { preview(input, reports: reports) }
        }
      }
      .padding()
    }
    .task(id: currentDate) { reportIntegration?.updatePreviews(at: currentDate) }
    .onReceive(NotificationCenter.default.publisher(for: ModelContext.didSave)) { _ in
      currentDate = .now
    }
    .onChange(of: reportIntegration?.analyzeNotes) { _, _ in currentDate = .now }
    .onChange(of: reportIntegration?.onDeviceAIEnabled) { _, _ in currentDate = .now }
    .background(Color(.systemGroupedBackground))
    .navigationTitle(L10n.text("core.today"))
    .navigationBarTitleDisplayMode(dynamicTypeSize.isAccessibilitySize ? .inline : .large)
    .toolbar {
      ToolbarItem(placement: .topBarTrailing) {
        NavigationLink {
          LibraryView()
        } label: {
          Label(L10n.text("core.library"), systemImage: "books.vertical")
        }
        .accessibilityIdentifier("today.library")
      }
      ToolbarItem(placement: .topBarTrailing) {
        Button(L10n.text("core.settings"), systemImage: "gearshape") {
          onOpenSettings()
        }
        .accessibilityIdentifier("today.settings")
      }
    }
    .onChange(of: scenePhase) { _, phase in
      if phase == .active { currentDate = .now }
    }
    .onReceive(
      NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)
    ) { _ in
      currentDate = .now
      Task { await reportIntegration?.prepareWeekIfNeeded() }
    }
    .alert(
      L10n.text("core.could.not.save"), isPresented: Binding(get: { saveError != nil }, set: { if !$0 { saveError = nil } })
    ) {
      Button(L10n.text("core.ok"), role: .cancel) { saveError = nil }
    } message: {
      Text(saveError?.text ?? L10n.text("core.please.try.again"))
    }
  }

  @ViewBuilder
  private var routineShortcuts: some View {
    if !routines.isEmpty && !workouts.contains(where: { $0.status == .inProgress }) {
      VStack(alignment: .leading, spacing: 12) {
        HStack {
          Text(L10n.text("core.favorite.routines")).font(.headline)
          Spacer()
          Button(L10n.text("core.manage.routines"), action: onOpenTemplates).font(.subheadline)
            .accessibilityIdentifier("today.manageTemplates")
        }
        ForEach(routines.prefix(3)) { routine in
          Button {
            guard routine.exercises.allSatisfy(\.hasValidDefaults) else {
              saveError = L10n.Message(resolving: { L10n.text("core.this.routine.has.invalid.values.edit.it.in.the.library.first") })
              return
            }
            let workout = RoutineFactory.workout(from: routine)
            modelContext.insert(workout)
            do {
              try modelContext.save()
              onStartWorkout()
            } catch {
              modelContext.rollback()
              saveError = L10n.Message(resolving: { L10n.text("core.could.not.start.the.workout.please.try.again" , String(describing: error.localizedDescription)) })
            }
          } label: {
            HStack {
              Image(systemName: "play.circle.fill")
              Text(routine.name).font(.subheadline.weight(.semibold))
              Spacer()
              Text(L10n.text("core.exercises", routine.exercises.count)).font(.caption).foregroundStyle(.secondary)
            }
            .padding().background(.background, in: RoundedRectangle(cornerRadius: 14))
          }
          .buttonStyle(.plain)
          .accessibilityIdentifier("today.routine.\(routine.id.uuidString)")
        }
      }
    }
  }

  private var header: some View {
    Text(currentDate.formatted(.dateTime.weekday(.wide).month().day().locale(L10n.locale)))
      .font(.title2.bold())
  }

  private var nutrientGrid: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Text(L10n.text("core.nutrition.progress"))
          .font(.headline)
        Spacer()
        if goals.first == nil {
          Button(L10n.text("core.set.goals"), action: onOpenSettings)
            .font(.subheadline)
        }
      }

      LazyVGrid(
        columns: Array(
          repeating: GridItem(.flexible()), count: dynamicTypeSize.isAccessibilitySize ? 1 : 2),
        spacing: 12
      ) {
        ForEach(NutrientKind.allCases) { nutrient in
          NutrientProgressCard(nutrient: nutrient, summary: summary)
        }
      }
    }
  }

  private var quickActions: some View {
    VStack(alignment: .leading, spacing: 12) {
      Button(action: onStartWorkout) {
        Label(
          workouts.contains(where: { $0.status == .inProgress }) ? L10n.text("core.continue.workout") : L10n.text("core.start.workout"),
          systemImage: "figure.strengthtraining.traditional"
        )
        .font(.headline)
        .frame(maxWidth: .infinity, minHeight: 44)
      }
      .buttonStyle(.borderedProminent)
      .accessibilityIdentifier("today.startWorkout")
      if let active = workouts.first(where: { $0.status == .inProgress }) {
        Text(L10n.text("interaction.today.progress", WorkoutInsights.completedSets(in: active), active.title))
          .font(.subheadline).foregroundStyle(.secondary)
          .accessibilityIdentifier("today.activeProgress")
      }
      Button(action: onLogFood) {
        Label(L10n.text("core.log.food"), systemImage: "plus.circle")
          .frame(maxWidth: .infinity, minHeight: 44)
      }
      .buttonStyle(.bordered)
      .accessibilityIdentifier("today.logFood")
    }
  }

  private var trainingSummary: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text(L10n.text("core.today.s.training"))
        .font(.headline)

      if todayWorkouts.isEmpty {
        Label(L10n.text("interaction.today.noWorkout"), systemImage: "figure.walk")
          .foregroundStyle(.secondary)
      } else {
        ForEach(todayWorkouts.prefix(3)) { workout in
          NavigationLink {
            if workout.status == .inProgress {
              ActiveWorkoutView(workout: workout)
            } else {
              WorkoutDetailView(workout: workout)
            }
          } label: {
            HStack {
              Image(
                systemName: workout.status == .completed ? "checkmark.circle.fill" : "clock.fill"
              )
              .foregroundStyle(workout.status == .completed ? .green : .orange)
              .accessibilityHidden(true)
              VStack(alignment: .leading) {
                Text(workout.title)
                  .font(.subheadline.weight(.semibold))
                Text(L10n.text("core.exercises.81", workout.exercises.count, String(describing: workout.status.title)))
                  .font(.caption)
                  .foregroundStyle(.secondary)
              }
              Spacer()
              Text(workout.startedAt, style: .time)
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            .padding()
            .background(.background, in: RoundedRectangle(cornerRadius: 14))
          }
          .buttonStyle(.plain)
        }
      }
    }
  }
}

private struct NutrientProgressCard: View {
  let nutrient: NutrientKind
  let summary: DailyNutritionSummary

  private var consumed: Double { summary.consumed.value(for: nutrient) }
  private var target: Double? { summary.goal?.value(for: nutrient) }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        Text(nutrient.title)
          .font(.subheadline.weight(.semibold))
        Spacer()
        Text(nutrient.unit)
          .font(.caption)
          .foregroundStyle(.secondary)
      }

      Text(summary.coverage.has(nutrient) ? NutritionFormatting.number(consumed, fraction: 0) : "—")
        .font(.title2.bold())
        .monospacedDigit()

      if target != nil && summary.coverage.has(nutrient) {
        ProgressView(value: summary.progress(for: nutrient))
          .tint(remainingIsNegative ? .orange : .accentColor)
      }

      if let target, let remaining = summary.displayedRemaining(for: nutrient) {
        Text(
          remaining >= 0
            ? L10n.text("core.remaining" , String(describing: remaining.formatted(.number.precision(.fractionLength(0)).locale(L10n.locale))), String(describing: target.rounded().formatted(.number.precision(.fractionLength(0)).locale(L10n.locale))))
            : L10n.text("core.over" , String(describing: (-remaining).formatted(.number.precision(.fractionLength(0)).locale(L10n.locale))), String(describing: target.rounded().formatted(.number.precision(.fractionLength(0)).locale(L10n.locale))))
        )
        .font(.caption)
        .foregroundStyle(remaining >= 0 ? Color.secondary : Color.orange)
      } else {
        Text(summary.coverage.has(nutrient) ? L10n.text("core.no.goal.set.yet") : missingText)
          .font(.caption)
          .foregroundStyle(.secondary)
      }
    }
    .padding()
    .background(.background, in: RoundedRectangle(cornerRadius: 16))
    .accessibilityElement(children: .combine)
    .accessibilityLabel(accessibilityText)
    .accessibilityIdentifier("today.nutrient.\(nutrient.rawValue)")
  }

  private var remainingIsNegative: Bool {
    (summary.displayedRemaining(for: nutrient) ?? 0) < 0
  }

  private var missingText: String {
    guard let target else { return L10n.text("core.nutrition.not.recorded") }
    let number = target.rounded().formatted(.number.precision(.fractionLength(0)).locale(L10n.locale))
    return L10n.text("food.unknownWithTarget", number)
  }

  private var accessibilityText: String {
    guard summary.coverage.has(nutrient) else { return nutrient.title + " · " + missingText }
    if let target, let remaining = summary.displayedRemaining(for: nutrient) {
      return
        L10n.text("core.consumed.goal" , String(describing: nutrient.title), String(describing: consumed.rounded().formatted(.number.precision(.fractionLength(0)).locale(L10n.locale))), String(describing: nutrient.unit), String(describing: target.rounded().formatted(.number.precision(.fractionLength(0)).locale(L10n.locale))), String(describing: remaining >= 0 ? L10n.text("core.remaining.word") : L10n.text("core.over.word")), String(describing: abs(remaining).formatted(.number.precision(.fractionLength(0)).locale(L10n.locale))))
    }
    return
      L10n.text("core.consumed.no.goal.set.yet" , String(describing: nutrient.title), String(describing: consumed.rounded().formatted(.number.precision(.fractionLength(0)).locale(L10n.locale))), String(describing: nutrient.unit))
  }
}
