import Foundation
import KumoMegaFake
import Testing

@testable import KumoLogic

/// The fakes and waits CONF-12's engine tests share: a downloaded file on disk,
/// a second writer, and the manual clock's retry timer.
extension AccountReimportTests {
  struct SignedIn {
    let email: String
    let reader: ItemStoreReader
    let record: AccountRecord
    let mega: FakeMega
  }

  func signedIn(_ harness: Harness) async throws -> SignedIn {
    let record = try await harness.engine.signIn(
      email: harness.fixture.account.email,
      password: MegaFixtures.fakePassword
    )
    let mega = FakeMega(server: harness.server)
    _ = try await mega.signIn(
      email: harness.fixture.account.email,
      password: MegaFixtures.fakePassword
    )
    try await mega.fetchNodes { _ in
      // The test does not need fetch progress.
    }
    return SignedIn(
      email: harness.fixture.account.email,
      reader: ItemStoreReader(url: harness.engine.storeURL(for: record.domainIdentifier)),
      record: record,
      mega: mega
    )
  }

  func marker(_ harness: Harness) -> RebuildMarker {
    RebuildMarker(storeURL: harness.engine.storeURL(for: harness.engine.domainIdentifier))
  }

  /// One upload through a second client of the same fake server, so the node's
  /// fingerprint is the fake's own value for those bytes.
  func uploadInFake(
    _ harness: Harness,
    folder: StoredItem,
    name: String,
    contents: Data
  ) async throws -> MegaNode {
    let client = FakeMega(server: harness.server)
    _ = try await client.signIn(
      email: harness.fixture.account.email,
      password: MegaFixtures.fakePassword
    )
    try await client.fetchNodes { _ in
      // The test does not need fetch progress.
    }
    let url = try temporaryFile(name, contents)
    defer { try? FileManager.default.removeItem(at: url) }
    let node = try await client.uploadFile(at: url, named: name, in: folder.handle)
    try? await client.logout()
    return node
  }

  /// Uploads a file, then leaves the bytes on disk as a download leaves them:
  /// the node's contents with its modification date, so MEGA's fingerprint
  /// matches (CONF-12).
  func downloadInFakeAndKeepOnDisk(
    _ harness: Harness,
    folder: StoredItem,
    name: String,
    contents: Data
  ) async throws -> (row: StoredItem, local: URL) {
    let node = try await uploadInFake(harness, folder: folder, name: name, contents: contents)
    let reader = ItemStoreReader(
      url: harness.engine.storeURL(for: harness.engine.domainIdentifier))
    let row = try #require(
      await waitForRow(reader, ["Documents", name]),
      "the upload never reached the store")
    #expect(row.handle == node.handle)
    let local = try temporaryFile(name, contents)
    try FileManager.default.setAttributes(
      [.modificationDate: node.modificationDate ?? Date()],
      ofItemAtPath: local.path
    )
    #expect(
      FakeFingerprint.of(fileAt: local) == node.fingerprint,
      "the file on disk does not fingerprint as the cloud version")
    return (row, local)
  }

  /// Waits until the row at `path` satisfies `predicate`.
  func waitForPath(
    _ reader: ItemStoreReader,
    _ path: [String],
    timeout: TimeInterval = 10,
    where predicate: (StoredItem) -> Bool
  ) async -> StoredItem? {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if let row = try? reader.item(at: path), predicate(row) {
        return row
      }
      try? await Task.sleep(for: .milliseconds(10))
    }
    return nil
  }

  /// Waits until the retry task sleeps for `interval`, moves the clock past it,
  /// and waits for the attempt it wakes, so a test never races the task.
  func advanceRetry(
    _ harness: Harness,
    after interval: TimeInterval,
    until attempts: Int
  ) async throws {
    try await waitForTimer(harness.clock, of: interval, "no re-import retry timer started")
    harness.clock.advance(by: interval)
    let deadline = Date().addingTimeInterval(10)
    while Date() < deadline, harness.manager.reimports.count < attempts {
      try await Task.sleep(for: .milliseconds(5))
    }
  }
}

func temporaryFile(_ name: String, _ contents: Data) throws -> URL {
  let directory = FileManager.default.temporaryDirectory
    .appendingPathComponent("kumo-reimport-\(UUID().uuidString)", isDirectory: true)
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  let url = directory.appendingPathComponent(name)
  try contents.write(to: url)
  return url
}
