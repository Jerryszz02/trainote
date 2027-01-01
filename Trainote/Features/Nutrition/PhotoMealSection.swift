import AVFoundation
import PhotosUI
import SwiftData
import SwiftUI

struct PhotoMealSection: View {
  @Environment(\.modelContext) private var context
  @AppStorage(FoodLookup.preference) private var enabled = true
  let date: Date
  @Binding var request: Task<Void, Never>?
  let edit: (FoodLogEntry?) -> Void
  @State private var selection: PhotosPickerItem?
  @State private var camera = false
  @State private var failed = false
  @State private var last: FoodLogEntry?

  var body: some View {
    if enabled, PlateEstimator.directory != nil {
      Section {
        if request != nil {
          ProgressView(L10n.text("photo.progress"))
        } else {
          Button(L10n.text("photo.camera"), systemImage: "camera") {
            failed = false
            request = Task {
              defer { request = nil }
              guard UIImagePickerController.isSourceTypeAvailable(.camera),
                await AVCaptureDevice.requestAccess(for: .video)
              else {
                failed = true
                return
              }
              if !Task.isCancelled && enabled { camera = true }
            }
          }
          .accessibilityIdentifier("nutrition.photo.camera")
          PhotosPicker(selection: $selection, matching: .images) {
            Label(L10n.text("photo.pick"), systemImage: "photo")
          }
          .accessibilityIdentifier("nutrition.photo.pick")
          .onChange(of: selection) { _, item in
            guard let item else { return }
            selection = nil
            process { try await item.loadTransferable(type: Data.self) }
          }
        }
        if failed {
          Text(L10n.text("photo.failed")).foregroundStyle(.secondary)
          Button(L10n.text("core.log.food")) { edit(nil) }
        }
        if let last, last.modelContext != nil {
          Button(L10n.text("core.edit.food.record")) {
            edit(last)
            self.last = nil
          }
          .accessibilityIdentifier("nutrition.photo.edit")
          Button(L10n.text("photo.undo"), role: .destructive) {
            context.delete(last)
            do {
              try context.save()
              self.last = nil
            } catch {
              context.rollback()
              failed = true
            }
          }
          .accessibilityIdentifier("nutrition.photo.undo")
        }
      }
      .fullScreenCover(isPresented: $camera) {
        MealCamera { data in
          camera = false
          if let data { process { data } }
        }
      }
      .onChange(of: date) {
        last = nil
        failed = false
      }
    }
  }

  private func process(_ load: @escaping () async throws -> Data?) {
    guard request == nil, let directory = PlateEstimator.directory else { return }
    failed = false
    let timestamp = FoodLogCopier.mergedDate(on: date, preservingTimeOf: .now)
    request = Task {
      defer { request = nil }
      do {
        guard let data = try await load() else { throw PlateEstimator.Failure.invalid }
        try Task.checkCancellation()
        let estimate = try await Self.predict(data, directory)
        try Task.checkCancellation()
        guard enabled else { return }
        let entry = try estimate.entry(at: timestamp)
        context.insert(entry)
        do {
          try context.save()
          last = entry
        } catch {
          context.delete(entry)
          throw error
        }
      } catch { if !Task.isCancelled { failed = true } }
    }
  }

  private nonisolated static func predict(_ data: Data, _ directory: URL) async throws
    -> PlateEstimator.Estimate
  {
    try PlateEstimator(directory: directory).estimate(data: data)
  }
}

private struct MealCamera: UIViewControllerRepresentable {
  let completion: (Data?) -> Void
  func makeCoordinator() -> Coordinator { Coordinator(completion) }
  func makeUIViewController(context: Context) -> UIImagePickerController {
    let picker = UIImagePickerController()
    picker.sourceType = .camera
    picker.delegate = context.coordinator
    return picker
  }
  func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}
  final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate
  {
    let finish: (Data?) -> Void
    init(_ finish: @escaping (Data?) -> Void) { self.finish = finish }
    func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { finish(nil) }
    func imagePickerController(
      _ picker: UIImagePickerController,
      didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
    ) {
      finish((info[.originalImage] as? UIImage)?.jpegData(compressionQuality: 0.95) ?? Data())
    }
  }
}

extension PlateEstimator.Estimate {
  @MainActor
  func entry(at timestamp: Date) throws -> FoodLogEntry {
    let quantity = self.grams / 100
    let values = NutritionValues(
      calories: NutritionMath.calories(
        carbohydrates: self.carbs, protein: self.protein, fat: self.fat),
      carbohydrates: self.carbs, protein: self.protein, fat: self.fat)
    var sources = NutrientSources(all: .estimated)
    sources[.calories] = .computed
    let entry = FoodLogEntry(
      loggedAt: timestamp, mealType: .defaultForTime(timestamp),
      name: L10n.text("photo.meal"), servingDescription: FoodPortionMath.per100gServingDescription,
      quantity: quantity, calories: values.calories, carbohydrates: values.carbohydrates,
      protein: values.protein, fat: values.fat, nutritionSources: sources.raw)
    guard entry.isValid else { throw PlateEstimator.Failure.invalid }
    return entry
  }
}
