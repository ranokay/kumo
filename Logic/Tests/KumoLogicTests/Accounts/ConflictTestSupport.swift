import Foundation
import KumoMegaFake
import Synchronization
import Testing

@testable import KumoLogic

/// Thrown when a publication test cannot find the cloud row it waits for.
enum LiveFailureForTests: Error {
  case cloudVersionMissing
}

/// Records the macOS posts the notification centre decides on.
final class RecordingPoster: NotificationPosting, @unchecked Sendable {
  private let entries = Mutex<[PostedNotification]>([])

  var posted: [PostedNotification] {
    entries.withLock { $0 }
  }

  // The poster is synchronous in memory; the protocol is async.
  // swiftlint:disable:next async_without_await
  func post(_ notification: PostedNotification) async {
    entries.withLock { $0.append(notification) }
  }
}

@discardableResult
func uploadVersion(
  _ client: FakeMega,
  name: String,
  in folder: MegaHandle,
  contents: String
) async throws -> MegaNode {
  let url = FileManager.default.temporaryDirectory
    .appendingPathComponent("kumo-conflict-\(UUID().uuidString)")
  try Data(contents.utf8).write(to: url)
  defer { try? FileManager.default.removeItem(at: url) }
  return try await client.uploadFile(at: url, named: name, in: folder)
}

func save(
  _ harness: Harness,
  item: StoredItem,
  name: String,
  contents: String,
  base: MegaHandle?
) async throws -> StoredItem {
  let staged = try stageUpload(Data(contents.utf8), for: item.identifier, in: harness)
  return try await harness.engine.upload(
    item: item.identifier,
    template: nil,
    parent: item.parent,
    name: name,
    kind: .file,
    stagedPath: staged,
    baseVersion: base.map {
      SocketItemVersion(content: Data($0.hex.utf8), metadata: Data("m".utf8))
    }
  )
}

/// The local file no longer holds the cloud version's name, as Finder's rename
/// leaves it; the clock moves past whichever publication poll it is on.
func publishCloudVersion(
  _ harness: Harness,
  manager: RecordingFileProviderManager,
  item: StoredItem,
  cloud: MegaNode,
  name: String
) async throws -> StoredItem {
  manager.setLocalName(name, forItem: item.identifier.hex)
  return try await waitForCloudRow(harness, item: item, cloud: cloud.handle)
}

/// Moves the harness clock past a publication poll until the cloud row
/// appears, so the test never depends on which poll the publisher is on.
func waitForCloudRow(
  _ harness: Harness,
  item: StoredItem,
  cloud: MegaHandle,
  timeout: TimeInterval = 5
) async throws -> StoredItem {
  let reader = ItemStoreReader(
    url: harness.engine.storeURL(for: harness.engine.domainIdentifier))
  let deadline = Date().addingTimeInterval(timeout)
  while Date() < deadline {
    harness.clock.advance(by: 0.1)
    if let row = try? reader.item(handle: cloud) {
      return row
    }
    try? await Task.sleep(for: .milliseconds(10))
  }
  throw LiveFailureForTests.cloudVersionMissing
}

func waitForDownload(
  _ manager: RecordingFileProviderManager,
  _ identifier: String
) async -> Bool {
  let deadline = Date().addingTimeInterval(3)
  while Date() < deadline {
    if manager.downloadRequests == [identifier] {
      return true
    }
    try? await Task.sleep(for: .milliseconds(10))
  }
  return manager.downloadRequests == [identifier]
}

func waitForRow(
  _ reader: ItemStoreReader,
  _ identifier: ItemIdentifier,
  where predicate: (StoredItem) -> Bool,
  timeout: TimeInterval = 5
) async -> StoredItem? {
  let deadline = Date().addingTimeInterval(timeout)
  while Date() < deadline {
    if let row = try? reader.item(identifier), predicate(row) {
      return row
    }
    try? await Task.sleep(for: .milliseconds(10))
  }
  return nil
}

func waitForHandle(
  _ reader: ItemStoreReader,
  _ identifier: ItemIdentifier,
  _ handle: MegaHandle
) async throws {
  let row = try #require(
    await waitForRow(reader, identifier, where: { $0.handle == handle }),
    "the store never applied the other writer's version")
  #expect(row.handle == handle)
}
