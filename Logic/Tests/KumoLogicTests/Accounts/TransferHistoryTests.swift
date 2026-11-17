import Foundation
import KumoMegaFake
import Testing

@testable import KumoLogic

/// The 24-hour history records a committed saved edit once, beside a creation.
@Suite("Transfer history")
struct TransferHistoryTests {
  @Test("TRANSFER-2: a committed staged edit enters the history once")
  func aStagedEditEntersTheHistory() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let original = try #require(try context.reader.item(at: ["Documents", "budget.csv"]))
    let staged = try stageUpload(
      Data("the Mac's saved edit".utf8), for: original.identifier, in: harness)

    let row = try await harness.engine.upload(
      item: original.identifier,
      template: nil,
      parent: original.parent,
      name: original.name,
      kind: .file,
      stagedPath: staged,
      baseVersion: SocketItemVersion(
        content: Data(original.handle.hex.utf8), metadata: Data("m".utf8))
    )
    #expect(row.name == original.name)

    let history = harness.engine.history.recorded
    #expect(
      history.filter {
        $0.item == original.identifier.hex
          && $0.outcome == .finished
          && $0.direction == .upload
          && $0.name == original.name
      }.count == 1,
      "the committed save entered the history \(history.count) times"
    )
  }
}
