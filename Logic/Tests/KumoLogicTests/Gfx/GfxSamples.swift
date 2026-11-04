import Foundation

/// The committed samples under `TestSamples/`, found from this file so the
/// package needs no bundled resources and the SDK suite can use the same files.
enum GfxSamples {
  static let directory = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()  // Gfx
    .deletingLastPathComponent()  // KumoLogicTests
    .deletingLastPathComponent()  // Tests
    .deletingLastPathComponent()  // Logic
    .deletingLastPathComponent()  // the repository root
    .appendingPathComponent("TestSamples", isDirectory: true)

  /// One sample of every kind the processor claims, with the name the cloud
  /// node carries.
  static let all = [
    "photo.jpg", "photo.png", "photo.heic", "photo.heif", "photo.tiff", "photo.gif",
    "photo.webp", "photo.avif", "photo.bmp", "raw.nef", "page.pdf", "clip.mp4",
  ]

  static func url(_ name: String) -> URL {
    directory.appendingPathComponent(name)
  }

  /// Copies a sample into `staging` under an extensionless 16-hex name, the way
  /// `createItem` and `modifyItem` clone into the upload staging folder
  /// (`Extension/ContentsUploading.swift:185`, `:221`), and returns the clone.
  static func stage(_ name: String, into staging: URL) throws -> URL {
    let domain = staging.appendingPathComponent("domain", isDirectory: true)
    try FileManager.default.createDirectory(at: domain, withIntermediateDirectories: true)
    let clone = domain.appendingPathComponent(cloneName())
    try FileManager.default.copyItem(at: url(name), to: clone)
    return clone
  }

  static func cloneName() -> String {
    let hex = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    return String(hex.prefix(16))
  }

  static func temporaryDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("KumoGfxTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }
}
