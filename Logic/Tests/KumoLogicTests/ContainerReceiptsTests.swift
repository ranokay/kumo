import Foundation
import Testing

@testable import KumoLogic

struct ContainerReceiptsTests {
  @Test func receiptsRoundTrip() throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("kumo-receipts-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let receipts = ContainerReceipts(directoryURL: directory)

    let written = try receipts.write("extension wrote this", name: "request-1")

    #expect(written == directory.appendingPathComponent("request-1.txt"))
    #expect(try receipts.read(name: "request-1") == "extension wrote this")
  }

  @Test func missingReceiptThrows() throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("kumo-receipts-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let receipts = ContainerReceipts(directoryURL: directory)

    #expect(throws: (any Error).self) {
      try receipts.read(name: "never-written")
    }
  }
}
