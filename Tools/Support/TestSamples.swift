import Foundation

/// The committed samples under `TestSamples/`. The SDK suite and the live suite
/// read them from the checkout, so no target bundles them.
enum TestSamples {
  static var directory: URL {
    URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()  // Support
      .deletingLastPathComponent()  // Tools
      .deletingLastPathComponent()  // the repository root
      .appendingPathComponent("TestSamples", isDirectory: true)
  }

  static func url(_ name: String) -> URL {
    directory.appendingPathComponent(name)
  }

  static func randomBytes(count: Int) -> Data {
    var bytes = [UInt8](repeating: 0, count: count)
    for index in bytes.indices {
      bytes[index] = UInt8.random(in: 0...255)
    }
    return Data(bytes)
  }
}
