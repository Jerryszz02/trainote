import SwiftData
import SwiftUI

enum TrainotePublicPage: String {
  case privacy, support

  func url(language: AppLanguage) -> URL {
    let section = language == .simplifiedChinese ? "zh" : "en"
    return URL(string: "https://jerryszz02.github.io/trainote/\(rawValue)/#\(section)")!
  }
}

struct SettingsView: View {
  @Environment(\.dismiss) private var dismiss
  @Environment(\.modelContext) private var modelContext
  @Environment(HealthFeatureAccess.self) private var healthAccess
  @Environment(HealthFoundation.self) private var foundation
  @Environment(FirstUseNoticeStore.self) private var firstUseNotice
  @State private var exportDocument: BackupDocument?
  @AppStorage(FoodLookup.preference) private var automaticFood = true
  @State private var showExporter = false
  @State private var showImporter = false
  @State private var importMessage: L10n.Message?
  @State private var showImportMessage = false
  @State private var showRestoreConfirmation = false
  @State private var showHealthDeletion = false
  @State private var showReportDeletion = false
  @State private var showNoticeWithdrawal = false
  @State private var noticeSaveError = false

  var body: some View {
    NavigationStack {
      Form {
        Section {
          NavigationLink(L10n.text("interaction.help.title")) { HealthHelpView() }
            .accessibilityIdentifier("settings.healthHelp")
          Link(L10n.text("settings.privacy"), destination: TrainotePublicPage.privacy.url(language: L10n.language))
            .accessibilityIdentifier("settings.privacyPolicy")
          Link(L10n.text("settings.support"), destination: TrainotePublicPage.support.url(language: L10n.language))
            .accessibilityIdentifier("settings.supportWebsite")
        }
        Section(L10n.text("language.title")) {
          Picker(L10n.text("language.title"), selection: Binding(
            get: { LanguageSettings.shared.preference },
            set: { LanguageSettings.shared.preference = $0 }
          )) {
            ForEach(AppLanguage.allCases) { language in
              Text(language.title).tag(language)
            }
          }
          .accessibilityIdentifier("settings.language")
        }

        Section(L10n.text("settings.nutrition")) {
          Toggle(L10n.text("food.automatic"), isOn: $automaticFood)
            .accessibilityIdentifier("settings.automaticFood")
          NavigationLink(L10n.text("settings.dailyGoals")) {
            NutritionGoalEditor()
          }
        }

        Section(L10n.text("notice.title")) {
          NavigationLink(L10n.text("notice.view")) { FirstUseNoticeView(readOnly: true) }
            .accessibilityIdentifier("settings.notice")
          LabeledContent(L10n.text("notice.title"), value: FirstUseNoticeStore.currentVersion)
          Toggle(L10n.text("notice.ai"), isOn: Binding(
            get: { firstUseNotice.localAIEnabled },
            set: { enabled in
              if !enabled { healthAccess.reports.cancelPendingRequests() }
              do { try firstUseNotice.setLocalAIEnabled(enabled) }
              catch { noticeSaveError = true }
            }
          ))
          .accessibilityIdentifier("settings.localAI")
          Text(L10n.text("notice.aiHelp")).font(.footnote).foregroundStyle(.secondary)
          if let reports = healthAccess.reports as? HealthReportIntegration {
            Toggle(L10n.text("review.notes"), isOn: Binding(
              get: { reports.analyzeNotes }, set: reports.setNotes))
              .disabled(!firstUseNotice.localAIEnabled).accessibilityIdentifier("settings.notes")
            Toggle(L10n.text("review.autoWeek"), isOn: Binding(
              get: { reports.automaticWeek }, set: reports.setAutomaticWeek))
              .disabled(!firstUseNotice.localAIEnabled).accessibilityIdentifier("settings.autoWeek")
          }
          if firstUseNotice.storageFailed {
            Text(L10n.text("notice.saveError")).font(.footnote).foregroundStyle(.secondary)
          }
          Button(L10n.text("notice.withdraw"), role: .destructive) { showNoticeWithdrawal = true }
            .accessibilityIdentifier("settings.withdrawNotice")
        }

        Section(L10n.text("settings.units")) {
          LabeledContent(L10n.text("settings.weight"), value: L10n.text("settings.kilograms"))
          LabeledContent(L10n.text("settings.distance"), value: L10n.text("settings.kilometers"))
        }

        Section(L10n.text("settings.health")) {
          LabeledContent(L10n.text("settings.appleHealth"), value: healthAccess.healthConnectionLabel)
          if let detail = healthAccess.healthConnectionDetail {
            Text(detail).font(.footnote).foregroundStyle(.secondary)
          }
          NavigationLink(L10n.text("interaction.help.healthPermissions")) { HealthHelpView(topic: .health) }
            .accessibilityIdentifier("settings.healthPermissionHelp")
          Button(healthAccess.healthConnected ? L10n.text("settings.refreshHealth") : L10n.text("settings.connectHealth")) {
            Task { await healthAccess.connectHealth() }
          }
          .accessibilityIdentifier("settings.connectHealth")
          .disabled(healthAccess.isBusy || healthAccess.health == nil || healthAccess.healthDeletionNeedsRetry)
          Button(healthAccess.healthDeletionNeedsRetry ? L10n.text("settings.retryDisconnect") : L10n.text("settings.disconnect"), role: .destructive) {
            showHealthDeletion = true
          }
          .accessibilityIdentifier("settings.disconnectHealth")
          .disabled(healthAccess.isBusy)
          NavigationLink(L10n.text("settings.aiReports")) {
            if healthAccess.reports.isConfigured { AIConsentView() }
            else { HealthHelpView(topic: .ai) }
          }
          .accessibilityIdentifier("settings.aiReports")
          if healthAccess.consent?.record(for: .aiReports)?.isGranted == true
            || healthAccess.aiRevocationNeedsRetry || healthAccess.reports.serverRevocationPending {
            Button(L10n.text("settings.revokeAI")) { Task { await healthAccess.revokeAI() } }
              .accessibilityIdentifier("settings.revokeAI")
              .disabled(healthAccess.isBusy)
          }
          Button(L10n.text("settings.deleteAI"), role: .destructive) { showReportDeletion = true }
            .accessibilityIdentifier("settings.deleteAIReports")
            .disabled(healthAccess.isBusy)
          if let message = healthAccess.statusMessage {
            Text(message).font(.footnote).foregroundStyle(.secondary)
              .accessibilityIdentifier("settings.healthStatus")
          }
        }

        Section(L10n.text("settings.backup")) {
          Button(L10n.text("settings.export")) { exportBackup() }
            .accessibilityIdentifier("backup.export")
          Button(L10n.text("settings.restoreBackup")) { showImporter = true }
            .accessibilityIdentifier("backup.import")
        }

        Section(L10n.text("settings.about")) {
          NavigationLink(L10n.text("settings.sources")) {
            AboutView()
          }
        }
      }
      .navigationTitle(L10n.text("settings.title"))
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button(L10n.text("settings.done")) { dismiss() }
        }
      }
      .fileExporter(
        isPresented: $showExporter, document: exportDocument, contentType: .json,
        defaultFilename: "trainote-backup.json",
        onCompletion: { result in
          if case .failure(let error) = result {
            importMessage = L10n.Message("settings.exportError", error.localizedDescription)
            showImportMessage = true
          } else if exportDocument?.includesRecoveredDrafts == true {
            importMessage = L10n.Message("backup.draftsRecovered")
            showImportMessage = true
          }
        }
      )
      .fileImporter(
        isPresented: $showImporter, allowedContentTypes: [.json], allowsMultipleSelection: false
      ) { result in
        switch result {
        case .success(let urls): if let url = urls.first { restore(from: url) }
        case .failure(let error):
          importMessage = L10n.Message("settings.openError", error.localizedDescription)
          showImportMessage = true
        }
      }
      .alert(L10n.text("settings.backupAlert"), isPresented: $showImportMessage) {
        Button(L10n.text("settings.ok"), role: .cancel) {}
      } message: {
        Text(importMessage?.text ?? "")
      }
      .confirmationDialog(L10n.text("settings.restoreTitle"), isPresented: $showRestoreConfirmation, titleVisibility: .visible)
      {
        Button(L10n.text("settings.restore")) { commitRestore() }
        Button(L10n.text("settings.cancel"), role: .cancel) { pendingRestore = nil }
      } message: {
        Text(importMessage?.text ?? "")
      }
      .confirmationDialog(L10n.text("settings.disconnectQuestion"), isPresented: $showHealthDeletion, titleVisibility: .visible) {
        Button(L10n.text("settings.disconnectConfirm"), role: .destructive) {
          #if DEBUG
            HealthUITestTrace.record("disconnect.confirmationAction")
          #endif
          Task { await healthAccess.disconnectHealth() }
        }
        Button(L10n.text("settings.cancel"), role: .cancel) {}
      } message: {
        Text(L10n.text("settings.disconnectHelp"))
      }
      .confirmationDialog(L10n.text("settings.deleteQuestion"), isPresented: $showReportDeletion, titleVisibility: .visible) {
        Button(L10n.text("settings.deleteReports"), role: .destructive) { healthAccess.deleteReports() }
        Button(L10n.text("settings.cancel"), role: .cancel) {}
      } message: { Text(L10n.text("settings.deleteHelp")) }
      .confirmationDialog(L10n.text("notice.withdraw"), isPresented: $showNoticeWithdrawal, titleVisibility: .visible) {
        Button(L10n.text("notice.withdraw"), role: .destructive) {
          healthAccess.reports.cancelPendingRequests()
          foundation.healthData?.setProcessingAllowed(false)
          do { try firstUseNotice.withdraw() }
          catch { noticeSaveError = true }
        }
        Button(L10n.text("settings.cancel"), role: .cancel) {}
      } message: { Text(L10n.text("notice.withdrawHelp")) }
      .alert(L10n.text("settings.saveFailed"), isPresented: $noticeSaveError) {
        Button(L10n.text("settings.ok"), role: .cancel) {}
      } message: { Text(L10n.text("notice.saveError")) }
      .healthAccessError(healthAccess)
    }
  }

  private func exportBackup() {
    do {
      exportDocument = try BackupArchiveService.exportDocument(context: modelContext)
      showExporter = true
    } catch {
      importMessage = L10n.Message("settings.exportError", error.localizedDescription)
      showImportMessage = true
    }
  }

  private func restore(from url: URL) {
    let accessed = url.startAccessingSecurityScopedResource()
    defer { if accessed { url.stopAccessingSecurityScopedResource() } }
    do {
      let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
      guard size <= BackupArchive.maxBytes else { throw BackupArchiveError.tooLarge }
      let values = try Data(contentsOf: url, options: [.mappedIfSafe])
      guard values.count <= BackupArchive.maxBytes else { throw BackupArchiveError.tooLarge }
      let archive = try BackupArchiveService.decode(values)
      importMessage = L10n.Message("settings.restorePreview", archive.counts.total)
      // Decode once above for a useful preview, then restore after explicit confirmation.
      pendingRestore = values
      showRestoreConfirmation = true
    } catch {
      importMessage = L10n.Message("settings.readError", error.localizedDescription)
      showImportMessage = true
    }
  }

  private func commitRestore() {
    guard let data = pendingRestore else { return }
    do {
      try modelContext.save()
      let result = try BackupArchiveService.importData(data, into: modelContext.container)
      importMessage = L10n.Message("settings.restoreResult", result.inserted, result.skipped)
    } catch { importMessage = L10n.Message("settings.restoreError", error.localizedDescription) }
    pendingRestore = nil
    showImportMessage = true
  }

  @State private var pendingRestore: Data?
}

struct NutritionGoalEditor: View {
  @Environment(HealthFoundation.self) private var foundation
  @Environment(\.dismiss) private var dismiss
  @State private var initialTargets: NutritionTargets?
  @State private var invalidFields = Set<String>()
  @State private var discard = false
  @State private var editing = ManualNutritionGoalEditing()

  private var hasChanges: Bool {
    !invalidFields.isEmpty || editing.initialEligibility != nil ||
      (initialTargets != nil && initialTargets != editing.targets)
  }
  @State private var loadedExistingGoal = false
  @State private var saved = false
  @State private var saveError: L10n.Message?
  @State private var askEligibility = false
  @State private var staleTarget = false

  private var isValid: Bool {
    invalidFields.isEmpty && editing.targets.calories.isValidNonnegativeNumber && editing.targets.calories > 0
      && editing.targets.carbohydrates.isValidNonnegativeNumber
      && editing.targets.protein.isValidNonnegativeNumber
      && editing.targets.fat.isValidNonnegativeNumber
  }

  var body: some View {
    Form {
      if askEligibility {
        Section {
          Picker(L10n.text("health.trendentryforms.eligibility.for.general.suggestions.99a3db"),
                 selection: $editing.initialEligibility) {
            Text(L10n.text("health.trendentryforms.not.confirmed.yet.0cb1a6")).tag(Optional<Bool>.none)
            Text(L10n.text("health.trendentryforms.adult.everyday.fitness.with.no.special.705c61")).tag(Optional(true))
            Text(L10n.text("health.trendentryforms.special.needs.or.unsure.d580ef")).tag(Optional(false))
          }
          .accessibilityIdentifier("goal.eligibility")
          Text(L10n.text("analysis.factsOnly")).font(.footnote)
        }
      }
      Section(L10n.text("settings.dailyTargets")) {
        nutrientField(L10n.text("settings.calories"), value: $editing.targets.calories, unit: "kcal", identifier: "goal.卡路里")
        nutrientField(L10n.text("settings.carbs"), value: $editing.targets.carbohydrates, unit: "g", identifier: "goal.碳水")
        nutrientField(L10n.text("settings.protein"), value: $editing.targets.protein, unit: "g", identifier: "goal.蛋白质")
        nutrientField(L10n.text("settings.fat"), value: $editing.targets.fat, unit: "g", identifier: "goal.脂肪")
      }

    }
    .navigationTitle(L10n.text("settings.goals"))
    .navigationBarBackButtonHidden(hasChanges)
    .interactiveDismissDisabled(hasChanges)
    .toolbar {
      if hasChanges {
        ToolbarItem(placement: .cancellationAction) {
          Button(L10n.text("core.cancel")) { discard = true }
        }
      }
    }
    .alert(L10n.text("analysis.discard"), isPresented: $discard) {
      Button(L10n.text("recording.discard.draft"), role: .destructive) { dismiss() }
      Button(L10n.text("core.keep.editing"), role: .cancel) {}
    }
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      ToolbarItem(placement: .confirmationAction) {
        Button(saved ? L10n.text("settings.saved") : L10n.text("settings.save"), action: save)
          .disabled(!isValid || saved || editing.expectedState == nil)
          .accessibilityIdentifier("goal.save")
      }
    }
    .toolbar { NutritionKeyboardDoneToolbar() }
    .onChange(of: editing.targets) { saved = false }
    .alert(
      L10n.text("settings.saveFailed"), isPresented: Binding(get: { saveError != nil }, set: { if !$0 { saveError = nil } })
    ) {
      Button(L10n.text("settings.ok"), role: .cancel) {}
    } message: {
      Text(saveError?.text ?? "")
    }
    .alert(L10n.text("settings.staleGoal"), isPresented: $staleTarget) {
      Button(L10n.text("settings.reloadGoal")) { loadLatestGoal() }
      Button(L10n.text("settings.keepDraft"), role: .cancel) {}
    } message: {
      Text(L10n.text("settings.staleHelp"))
    }
    .safeAreaInset(edge: .bottom) {
      if loadedExistingGoal && editing.expectedState == nil {
        Button(L10n.text("settings.reloadToEdit"), action: loadLatestGoal)
          .buttonStyle(.borderedProminent).padding()
      }
    }
    .task { loadExistingGoalIfNeeded() }
  }

  private func nutrientField(_ title: String, value: Binding<Double>, unit: String, identifier: String) -> some View {
    LabeledContent(title) {
      HStack(spacing: 6) {
        ValidatedDecimalField(value: value, invalid: $invalidFields, identifier: identifier, precision: 1)
          .keyboardType(.decimalPad)
          .submitLabel(.done)
          .multilineTextAlignment(.trailing)
          .frame(minWidth: 80)
          .accessibilityIdentifier(identifier)
        Text(unit).foregroundStyle(.secondary)
      }
    }
  }

  private func loadExistingGoalIfNeeded() {
    guard !loadedExistingGoal else { return }
    loadedExistingGoal = true
    loadLatestGoal()
  }

  private func loadLatestGoal() {
    do {
      try editing.load(from: foundation.repository)
      initialTargets = editing.targets
      invalidFields.removeAll()
      editing.initialEligibility = nil
      let records = try foundation.repository.manualRecords()
      askEligibility = editing.expectedState?.currentGoal == nil && !records.profiles.contains { $0.isActive }
      saved = false
      saveError = nil
    } catch {
      saveError = L10n.Message("settings.loadGoalError")
    }
  }

  private func save() {
    guard isValid, !saved else { return }
    do {
      try editing.save(to: foundation.repository)
      initialTargets = editing.targets
      askEligibility = false
      saved = true
    } catch GoalRevisionConflict.staleState {
      saved = false
      staleTarget = true
    } catch {
      saved = false
      saveError = L10n.Message("settings.saveGoalError")
    }
  }
}

struct AboutView: View {
  var body: some View { HealthHelpView(topic: .sources) }
}

struct PrivacyView: View {
  var body: some View { HealthHelpView(topic: .health) }
}

struct SupportView: View {
  var body: some View { HealthHelpView(topic: .contact) }
}
