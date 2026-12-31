import Foundation

let engine = try PlateEstimator(directory: URL(fileURLWithPath: CommandLine.arguments[1]))
for path in CommandLine.arguments.dropFirst(2) {
  autoreleasepool {
    do {
      let result = try engine.estimate(data: Data(contentsOf: URL(fileURLWithPath: path)))
      let energy = 4 * result.protein + 4 * result.carbs + 9 * result.fat
      print(URL(fileURLWithPath: path).lastPathComponent, energy)
    } catch {
      print(URL(fileURLWithPath: path).lastPathComponent, "skipped", error)
    }
  }
}
