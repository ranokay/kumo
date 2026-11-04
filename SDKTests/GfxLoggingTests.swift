import Foundation
import KumoGfx
import KumoLogic
import Testing

/// ADR-0011 and ADR-0019: a file the processor gives up on leaves a line in
/// Kumo's log with its reason and no name or path, so a Diagnostics export can
/// show why an upload carries no images.
@Suite("GFX: processor failures reach Kumo's log")
struct GfxLoggingTests {
  @Test("a render that gives up logs its reason, and no path")
  func failuresAreLogged() throws {
    let directory = try TemporaryDirectory()
    defer { directory.remove() }
    let logs = directory.url.appendingPathComponent("logs", isDirectory: true)
    let logger = KumoLogger(process: "app", directory: logs)
    let staging = directory.url.appendingPathComponent("Uploads", isDirectory: true)
    try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)

    let hanging = MegaGfxBridge(
      renderer: GfxRenderer(
        uploadStagingDirectory: staging,
        deadline: 0.1,
        rendering: HangForContentTypeRendering(hanging: .jpeg)
      ),
      logger: logger
    )

    let outside = directory.url.appendingPathComponent("outside.jpg")
    try Data("outside".utf8).write(to: outside)
    #expect(!hanging.readFileNamed("photo.jpg", atPath: outside.path))

    let notes = staging.appendingPathComponent("notes.txt")
    try Data("notes".utf8).write(to: notes)
    #expect(!hanging.readFileNamed("notes.txt", atPath: notes.path))

    let clone = staging.appendingPathComponent("0123456789abcdef")
    try Data("photo".utf8).write(to: clone)
    #expect(!hanging.readFileNamed("photo.jpg", atPath: clone.path))

    // A real QuickLook failure, with its domain and code.
    let broken = staging.appendingPathComponent("fedcba9876543210")
    try Data("not an image".utf8).write(to: broken)
    let quickLook = MegaGfxBridge(
      renderer: GfxRenderer(uploadStagingDirectory: staging),
      logger: logger
    )
    #expect(!quickLook.readFileNamed("broken.jpg", atPath: broken.path))

    logger.flush()
    let text = try logText(in: logs)
    #expect(
      text.contains("the graphics processor refused a file outside the upload staging folder"))
    #expect(text.contains("the graphics processor refused a file it doesn't render"))
    #expect(text.contains("the graphics processor gave up on a file at its deadline"))
    #expect(text.contains("QuickLook could not render a file"))
    #expect(!text.contains(outside.path))
    #expect(!text.contains(clone.path))
    #expect(!text.contains(broken.path))

    let lines = try logLines(in: logs)
    let line = try #require(
      lines.first { ($0["message"] as? String) == "QuickLook could not render a file" })
    let fields = try #require(line["fields"] as? [String: Any])
    let error = try #require(fields["error"] as? [String: Any])
    #expect(error["domain"] as? String == "QLThumbnailErrorDomain")
    #expect(error["code"] is Int)
    #expect(error["description"] as? String == "")
  }
}

/// The JSON Lines the logger wrote, one dictionary per line.
func logLines(in directory: URL) throws -> [[String: Any]] {
  let files = try FileManager.default.contentsOfDirectory(
    at: directory, includingPropertiesForKeys: nil
  )
  .filter { $0.pathExtension == "jsonl" }
  .sorted { $0.lastPathComponent < $1.lastPathComponent }
  var lines: [[String: Any]] = []
  for file in files {
    let text = try String(contentsOf: file, encoding: .utf8)
    for line in text.split(separator: "\n") {
      let object = try JSONSerialization.jsonObject(with: Data(line.utf8))
      lines.append(try #require(object as? [String: Any]))
    }
  }
  return lines
}

func logText(in directory: URL) throws -> String {
  let files = try FileManager.default.contentsOfDirectory(
    at: directory, includingPropertiesForKeys: nil
  )
  .filter { $0.pathExtension == "jsonl" }
  return try files.map { try String(contentsOf: $0, encoding: .utf8) }.joined()
}
