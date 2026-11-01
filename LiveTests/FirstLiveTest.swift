import Foundation
import KumoLogic
import Testing

/// The first live test: sign in without a human, wait for the system, and read
/// an item's row from a folder nothing has opened.
@Suite("Kumo Dev live", .serialized)
struct FirstLiveTest {
  /// A file below `Photos/Trip`; the test never opens either folder.
  private let itemPath = "Photos/2025/Trip/IMG_0001.jpg"
  private let largeVideoPath = "Videos/large-test-pattern.mp4"

  @Test(
    "BROWSE-6: a never-opened folder's row matches fileproviderctl evaluate",
    .scenario("BROWSE-6")
  )
  func rowInNeverOpenedFolder() async throws {
    let config = try LiveConfig.load()
    try await withLiveApp { app, email, _, _ in
      let row = try app.readRow(account: email, path: itemPath)
      let folder = try app.driveFolder(for: email)
      let url = Self.itemURL(folder: folder, path: itemPath)
      try await waitForVisiblePath(url)
      let evaluated = try app.evaluate(path: url)
      try assertRow(row, matches: evaluated)
      try writeEvidence(row, item: evaluated, to: config.resultsURL)
      print("BROWSE-6: row \(row.identifier) matched \(url.path)")
    }
  }

  @Test(
    "BROWSE-7: the 602 MB video's row is listed",
    .tags(.large),
    .enabled(if: LiveConfig.releaseGate),
    .scenario("BROWSE-7")
  )
  func largeVideoRow() async throws {
    try await withLiveApp { app, email, _, _ in
      let row = try app.readRow(account: email, path: largeVideoPath)
      #expect(row.kind == "file")
      #expect(row.size == 602_422_957)
      print("BROWSE-7: row \(row.identifier) is \(row.size ?? -1) bytes")
    }
  }

  private static func itemURL(folder: URL, path: String) -> URL {
    var url = folder
    for component in path.split(separator: "/") {
      url.appendPathComponent(String(component))
    }
    return url
  }
}
