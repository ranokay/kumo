import Foundation
import Testing

@testable import KumoLogic

/// DIAG-4: logs roll at midnight and at 10 MB, rolled files are valid gzip, and
/// the app's tidy deletes files past 14 days or 200 MB.
@Suite("DIAG-4: rolling, gzip and tidy")
struct LogFilesTests {
  private func date(_ text: String) -> Date {
    let formatter = ISO8601DateFormatter()
    return formatter.date(from: text) ?? .distantPast
  }

  @Test("midnight rolls the file")
  func midnightRolls() throws {
    let directory = try LogTestFiles.makeDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let clock = MutableClock(date("2026-10-30T23:59:00Z"))
    let destination = FileLogDestination(
      directory: directory,
      process: "test",
      pid: 1,
      clock: { clock.now }
    )

    try destination.write("day one\n")
    clock.set(date("2026-10-31T00:00:01Z"))
    try destination.write("day two\n")

    let files = try FileManager.default.contentsOfDirectory(
      at: directory,
      includingPropertiesForKeys: nil
    )
    let rolled = try #require(files.first { $0.pathExtension == "gz" })
    try LogTestFiles.testGzip(rolled)
    let text = try LogTestFiles.readGzip(rolled)
    #expect(text == "day one\n")

    let active = try #require(files.first { $0.pathExtension == "jsonl" })
    #expect(try String(contentsOf: active, encoding: .utf8) == "day two\n")
    #expect(files.count == 2)
  }

  @Test("10 MB rolls the file")
  func tenMegabytesRoll() throws {
    let directory = try LogTestFiles.makeDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let destination = FileLogDestination(directory: directory, process: "test", pid: 2)
    let line = String(repeating: "x", count: 1_000_000) + "\n"

    for _ in 0..<11 {
      try destination.write(line)
    }

    let files = try FileManager.default.contentsOfDirectory(
      at: directory,
      includingPropertiesForKeys: nil
    )
    let rolled = try #require(files.first { $0.pathExtension == "gz" })
    try LogTestFiles.testGzip(rolled)
    let text = try LogTestFiles.readGzip(rolled)
    #expect(text.count == 10 * 1_000_001)
    let active = try #require(files.first { $0.pathExtension == "jsonl" })
    #expect(try String(contentsOf: active, encoding: .utf8).count == 1_000_001)
  }

  @Test("two destinations opened in the same second never truncate each other")
  func destinationsDoNotTruncate() throws {
    let directory = try LogTestFiles.makeDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let clock = MutableClock(date("2026-10-30T12:00:00Z"))
    let first = FileLogDestination(
      directory: directory,
      process: "extension",
      pid: 7,
      clock: { clock.now }
    )
    let second = FileLogDestination(
      directory: directory,
      process: "extension",
      pid: 7,
      clock: { clock.now }
    )

    try first.write("first\n")
    try second.write("second\n")

    let files = try FileManager.default.contentsOfDirectory(
      at: directory,
      includingPropertiesForKeys: nil
    )
    let text = try files.map { try String(contentsOf: $0, encoding: .utf8) }.joined()
    #expect(files.count == 2)
    #expect(text.contains("first\n"))
    #expect(text.contains("second\n"))
  }

  @Test("tidy deletes past 14 days")
  func tidyDeletesOldFiles() throws {
    let directory = try LogTestFiles.makeDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let now = date("2026-10-30T12:00:00Z")
    let old = directory.appendingPathComponent("old.jsonl.gz")
    let fresh = directory.appendingPathComponent("fresh.jsonl")
    try Data("old".utf8).write(to: old)
    try Data("fresh".utf8).write(to: fresh)
    try FileManager.default.setAttributes(
      [.modificationDate: now.addingTimeInterval(-15 * 24 * 60 * 60)],
      ofItemAtPath: old.path
    )
    try FileManager.default.setAttributes(
      [.modificationDate: now.addingTimeInterval(-60)],
      ofItemAtPath: fresh.path
    )

    try LogHousekeeping.tidy(directory: directory, now: now)

    #expect(!FileManager.default.fileExists(atPath: old.path))
    #expect(FileManager.default.fileExists(atPath: fresh.path))
  }

  @Test("tidy deletes the oldest files past 200 MB")
  func tidyDeletesPastByteLimit() throws {
    let directory = try LogTestFiles.makeDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let now = date("2026-10-30T12:00:00Z")
    let size = 80 * 1024 * 1024
    var urls: [URL] = []
    for index in 0..<3 {
      let url = directory.appendingPathComponent("part-\(index).jsonl")
      FileManager.default.createFile(atPath: url.path, contents: nil)
      let handle = try FileHandle(forWritingTo: url)
      try handle.truncate(atOffset: UInt64(size))
      try handle.close()
      try FileManager.default.setAttributes(
        [.modificationDate: now.addingTimeInterval(TimeInterval(-3 + index) * 3600)],
        ofItemAtPath: url.path
      )
      urls.append(url)
    }

    try LogHousekeeping.tidy(directory: directory, now: now)

    #expect(!FileManager.default.fileExists(atPath: urls[0].path))
    #expect(FileManager.default.fileExists(atPath: urls[1].path))
    #expect(FileManager.default.fileExists(atPath: urls[2].path))
  }
}
