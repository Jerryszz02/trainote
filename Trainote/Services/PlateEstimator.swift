import CoreML
import Foundation
import ImageIO

// Evaluation only. No model lookup on the network or in a user's photo library.
struct PlateEstimator {
  enum Failure: Error { case unavailable, invalid, noFood }
  struct Estimate {
    let grams: Double
    let carbs: Double
    let protein: Double
    let fat: Double
  }

  private let detector: MLModel
  private let depthModel: MLModel
  private let plateModel: MLModel
  static let detectorName = "FoodGateNextViT"
  static let depthName = "DepthAnythingV2SmallF16P6"
  static let plateName = "DPFNutritionRGBDepth"

  static var directory: URL? {
    #if DEBUG
      guard let url = Bundle.main.resourceURL,
        [detectorName, depthName, plateName].allSatisfy({
          FileManager.default.fileExists(atPath: url.appendingPathComponent($0 + ".mlmodelc").path)
        })
      else { return nil }
      return url
    #else
      return nil
    #endif
  }

  init(directory: URL) throws {
    let configuration = MLModelConfiguration()
    #if targetEnvironment(simulator)
      configuration.computeUnits = .cpuOnly
    #endif
    detector = try MLModel(
      contentsOf: directory.appendingPathComponent(Self.detectorName + ".mlmodelc"), configuration: configuration)
    depthModel = try MLModel(
      contentsOf: directory.appendingPathComponent(Self.depthName + ".mlmodelc"), configuration: configuration)
    plateModel = try MLModel(
      contentsOf: directory.appendingPathComponent(Self.plateName + ".mlmodelc"), configuration: configuration)
  }

  private func decode(_ data: Data) throws -> CGImage {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
      let image = CGImageSourceCreateThumbnailAtIndex(
        source, 0,
        [
          kCGImageSourceCreateThumbnailFromImageAlways: true,
          kCGImageSourceCreateThumbnailWithTransform: true,
          kCGImageSourceThumbnailMaxPixelSize: 1536,
        ] as CFDictionary)
    else { throw Failure.invalid }
    return image
  }

  func estimate(data: Data) throws -> Estimate {
    try Task.checkCancellation()
    let image = try decode(data)
    guard try containsFood(image) else { throw Failure.noFood }
    return try nutrition(for: image)
  }

  // NextViT expects a square central crop. The converted model normalizes RGB internally.
  // Check both orientations to reject unstable decisions. Only the full original goes to DPF.
  private func containsFood(_ image: CGImage) throws -> Bool {
    let side = min(image.width, image.height)
    let rect = CGRect(x: (image.width - side) / 2, y: (image.height - side) / 2,
                      width: side, height: side)
    guard let center = image.cropping(to: rect) else { throw Failure.invalid }
    for mirrored in [false, true] {
      try Task.checkCancellation()
      let buffer = try scaled(center, 384, 384, mirrored: mirrored)
      let input = try MLDictionaryFeatureProvider(dictionary: [
        "image": MLFeatureValue(pixelBuffer: buffer)
      ])
      let prediction = try detector.prediction(from: input)
      guard try Self.foodWins(prediction.featureValue(for: "logits")?.multiArrayValue)
      else { return false }
    }
    return true
  }

  static func foodWins(_ logits: MLMultiArray?) throws -> Bool {
    guard let logits, logits.shape == [1, 2] else { throw Failure.invalid }
    let food = logits[0].doubleValue
    let other = logits[1].doubleValue
    guard food.isFinite, other.isFinite else { throw Failure.invalid }
    return food > other
  }

  private func nutrition(for image: CGImage) throws -> Estimate {
    try Task.checkCancellation()
    let input = try MLDictionaryFeatureProvider(dictionary: [
      "image": MLFeatureValue(pixelBuffer: try scaled(image, 518, 392))
    ])
    guard
      let depth = try depthModel.prediction(from: input).featureValue(for: "depth")?
        .imageBufferValue
    else { throw Failure.invalid }
    try Task.checkCancellation()
    let pair = try MLDictionaryFeatureProvider(dictionary: [
      "rgb": MLFeatureValue(multiArray: try rgb(image)),
      "depth": MLFeatureValue(multiArray: try depthArray(depth)),
    ])
    guard
      let outputs = try plateModel.prediction(from: pair).featureValue(for: "nutrition")?
        .multiArrayValue,
      outputs.count == 5
    else { throw Failure.invalid }
    let values = (0..<5).map { outputs[$0].doubleValue }
    guard values.allSatisfy({ $0.isFinite && $0 >= 0 }), values[1] >= 10,
      values[1] <= 5000, values[2...].reduce(0, +) <= values[1],
      values[2...].contains(where: { $0 > 0 })
    else { throw Failure.noFood }
    return Estimate(grams: values[1], carbs: values[3], protein: values[4], fat: values[2])
  }

  private func scaled(_ image: CGImage, _ w: Int, _ h: Int, mirrored: Bool = false) throws -> CVPixelBuffer {
    var buffer: CVPixelBuffer?
    guard
      CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_32BGRA, nil, &buffer) == kCVReturnSuccess,
      let b = buffer
    else { throw Failure.invalid }
    CVPixelBufferLockBaseAddress(b, [])
    defer { CVPixelBufferUnlockBaseAddress(b, []) }
    guard
      let ctx = CGContext(
        data: CVPixelBufferGetBaseAddress(b), width: w, height: h, bitsPerComponent: 8,
        bytesPerRow: CVPixelBufferGetBytesPerRow(b), space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue
          | CGBitmapInfo.byteOrder32Little.rawValue)
    else { throw Failure.invalid }
    ctx.interpolationQuality = .high
    if mirrored {
      ctx.translateBy(x: CGFloat(w), y: 0)
      ctx.scaleBy(x: -1, y: 1)
    }
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    return b
  }
  let w = 448, h = 336, n = 448 * 336
  private func rgb(_ image: CGImage) throws -> MLMultiArray {
    let result = try MLMultiArray(shape: [1, 3, 336, 448], dataType: .float16)
    let dest = result.dataPointer.bindMemory(to: Float16.self, capacity: 3 * n)
    let b = try scaled(image, w, h)
    let stride = CVPixelBufferGetBytesPerRow(b)
    CVPixelBufferLockBaseAddress(b, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(b, .readOnly) }
    guard let address = CVPixelBufferGetBaseAddress(b) else { throw Failure.invalid }
    let src = address.assumingMemoryBound(to: UInt8.self)
    let mean: [Float] = [0.485, 0.456, 0.406]
    let std: [Float] = [0.229, 0.224, 0.225]
    for c in 0..<3 {
      for y in 0..<h {
        for x in 0..<w {
          let raw = Float(src[y * stride + x * 4 + (2 - c)]) / 255
          dest[c * n + y * w + x] = Float16((raw - mean[c]) / std[c])
        }
      }
    }
    return result
  }
  private func depthArray(_ b: CVPixelBuffer) throws -> MLMultiArray {
    guard CVPixelBufferGetPixelFormatType(b) == kCVPixelFormatType_OneComponent16Half,
      CVPixelBufferGetWidth(b) >= w, CVPixelBufferGetHeight(b) >= h
    else { throw Failure.invalid }
    let sw = CVPixelBufferGetWidth(b)
    let sh = CVPixelBufferGetHeight(b)
    let stride = CVPixelBufferGetBytesPerRow(b) / 2
    let result = try MLMultiArray(shape: [1, 1, 336, 448], dataType: .float16)
    let dest = result.dataPointer.bindMemory(to: Float16.self, capacity: n)
    CVPixelBufferLockBaseAddress(b, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(b, .readOnly) }
    guard let address = CVPixelBufferGetBaseAddress(b) else { throw Failure.invalid }
    let src = address.assumingMemoryBound(to: Float16.self)
    var lo: Float = .infinity
    var hi: Float = -.infinity
    for y in 0..<sh {
      for x in 0..<sw {
        let v = Float(src[y * stride + x])
        guard v.isFinite else { throw Failure.invalid }
        lo = min(lo, v)
        hi = max(hi, v)
      }
    }
    guard hi > lo else { throw Failure.invalid }
    for y in 0..<h {
      let j = (Float(y) + 0.5) * Float(sh) / Float(h) - 0.5
      let y0 = Int(j)
      let y1 = min(sh - 1, y0 + 1)
      let dy = j - Float(y0)
      for x in 0..<w {
        let i = (Float(x) + 0.5) * Float(sw) / Float(w) - 0.5
        let x0 = Int(i)
        let x1 = min(sw - 1, x0 + 1)
        let dx = i - Float(x0)
        let a = Float(src[y0 * stride + x0]) * (1 - dx) + Float(src[y0 * stride + x1]) * dx
        let b = Float(src[y1 * stride + x0]) * (1 - dx) + Float(src[y1 * stride + x1]) * dx
        dest[y * w + x] = Float16((a * (1 - dy) + b * dy - lo) / (hi - lo))
      }
    }
    return result
  }
}
