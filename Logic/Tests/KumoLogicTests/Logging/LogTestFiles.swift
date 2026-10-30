import Foundation
import Testing

/// Helpers shared by the logging tests. They read the files the production
/// pipeline wrote, never the pipeline's own state.
enum LogTestFiles {
  static func makeDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("kumo-logs-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }

  static func lines(in directory: URL) throws -> [[String: Any]] {
    let urls = try FileManager.default.contentsOfDirectory(
      at: directory,
      includingPropertiesForKeys: nil
    ).filter { $0.pathExtension == "jsonl" }
    var result: [[String: Any]] = []
    for url in urls.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
      let text = try String(contentsOf: url, encoding: .utf8)
      for line in text.split(separator: "\n") {
        let object = try JSONSerialization.jsonObject(with: Data(line.utf8))
        result.append(try #require(object as? [String: Any]))
      }
    }
    return result
  }

  static func allText(in directory: URL) throws -> String {
    let urls = try FileManager.default.contentsOfDirectory(
      at: directory,
      includingPropertiesForKeys: nil
    ).filter { $0.pathExtension == "jsonl" }
    return try urls.map { try String(contentsOf: $0, encoding: .utf8) }.joined()
  }

  static func readGzip(_ url: URL) throws -> String {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/gunzip")
    process.arguments = ["-c", url.path]
    let output = Pipe()
    let errors = Pipe()
    process.standardOutput = output
    process.standardError = errors
    try process.run()
    let data = output.fileHandleForReading.readDataToEndOfFile()
    let errorData = errors.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
      throw GzipCheckFailure(
        description:
          "gunzip -c \(url.path) failed: \(String(bytes: errorData, encoding: .utf8) ?? "")")
    }
    return String(bytes: data, encoding: .utf8) ?? ""
  }

  static func testGzip(_ url: URL) throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/gzip")
    process.arguments = ["-t", url.path]
    let errors = Pipe()
    process.standardError = errors
    try process.run()
    let errorData = errors.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
      throw GzipCheckFailure(
        description:
          "gzip -t \(url.path) failed: \(String(bytes: errorData, encoding: .utf8) ?? "")")
    }
  }

  struct GzipCheckFailure: Error, CustomStringConvertible {
    let description: String
  }
}

final class MutableClock: @unchecked Sendable {
  private let lock = NSLock()
  private var date: Date

  init(_ date: Date) {
    self.date = date
  }

  var now: Date {
    lock.lock()
    defer { lock.unlock() }
    return date
  }

  func set(_ date: Date) {
    lock.lock()
    self.date = date
    lock.unlock()
  }
}
