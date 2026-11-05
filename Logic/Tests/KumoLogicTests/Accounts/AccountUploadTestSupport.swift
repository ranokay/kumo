import Foundation
import KumoMegaFake
import Testing

@testable import KumoLogic

/// The store a signed-in upload test reads: the Account record, the reader and
/// the Documents folder.
struct UploadTestContext {
  let record: AccountRecord
  let reader: ItemStoreReader
  let documents: StoredItem
}

func signInForUploads(_ harness: Harness) async throws -> UploadTestContext {
  let record = try await harness.engine.signIn(
    email: harness.fixture.account.email,
    password: MegaFixtures.fakePassword
  )
  let reader = ItemStoreReader(url: harness.engine.storeURL(for: record.domainIdentifier))
  let documents = try #require(try reader.item(at: ["Documents"]))
  return UploadTestContext(record: record, reader: reader, documents: documents)
}

func stageUpload(_ contents: Data, for item: ItemIdentifier, in harness: Harness) throws -> URL {
  try FileManager.default.createDirectory(
    at: harness.uploadsDirectory, withIntermediateDirectories: true)
  let url = harness.uploadsDirectory.appendingPathComponent(item.hex)
  try contents.write(to: url)
  return url
}

@discardableResult
func uploadOwnFile(
  _ name: String,
  for identifier: ItemIdentifier,
  template: String?,
  in harness: Harness,
  reader: ItemStoreReader
) async throws -> StoredItem {
  let documents = try #require(try reader.item(at: ["Documents"]))
  let contents = Data("own upload".utf8)
  let staged = try stageUpload(contents, for: identifier, in: harness)
  return try await harness.engine.upload(
    item: identifier,
    template: template,
    parent: documents.identifier,
    name: name,
    kind: .file,
    stagedPath: staged
  )
}

func uploadSecondClient(_ harness: Harness) async throws -> FakeMega {
  let client = FakeMega(server: harness.server)
  _ = try await client.signIn(
    email: harness.fixture.account.email,
    password: MegaFixtures.fakePassword
  )
  try await client.fetchNodes { _ in
    // The fake completes its fetch without asynchronous progress.
  }
  return client
}

// swiftlint:disable function_parameter_count
/// Runs an upload whose call times out, waits for the finished marker it leaves,
/// and returns it. The transfer finished with no call waiting.
func finishWithNoCall(
  _ harness: Harness,
  item: ItemIdentifier,
  template: String?,
  parent: ItemIdentifier?,
  name: String,
  staged: URL
) async throws -> UnclaimedUpload {
  harness.server.uploads.holdNextUpload()
  let call = Task {
    try await harness.engine.upload(
      item: item,
      template: template,
      parent: parent,
      name: name,
      kind: .file,
      stagedPath: staged
    )
  }
  #expect(await harness.server.uploads.waitUntilUploadHeld())
  harness.clock.advance(by: AccountUploads.uploadIdleTimeout)
  let failed = ResultFlag()
  Task {
    do { _ = try await call.value } catch { failed.fail(error) }
  }
  guard await poll({ failed.isFailed }) else {
    throw UploadFailure.serverUnreachable
  }
  harness.server.uploads.releaseUploads()
  let reader = ItemStoreReader(url: harness.engine.storeURL(for: harness.engine.domainIdentifier))
  guard let marker = await waitForUnclaimed(reader, item, timeout: 3) else {
    throw UploadFailure.itemMissing
  }
  return marker
}
// swiftlint:enable function_parameter_count

/// The stamp a staged clone would have when the app starts its upload.
func uploadStamp(_ url: URL) throws -> UploadStamp {
  let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
  let size = try #require((attributes[.size] as? NSNumber)?.int64Value)
  return UploadStamp(size: size, modified: attributes[.modificationDate] as? Date)
}

func waitForUnclaimed(
  _ reader: ItemStoreReader,
  _ identifier: ItemIdentifier,
  timeout: TimeInterval = 5
) async -> UnclaimedUpload? {
  let deadline = Date().addingTimeInterval(timeout)
  while Date() < deadline {
    if let marker = try? reader.unclaimedUpload(identifier: identifier) {
      return marker
    }
    try? await Task.sleep(for: .milliseconds(10))
  }
  return nil
}

func uploadVersionNode(
  handle: MegaHandle,
  parent: MegaHandle,
  name: String,
  kind: MegaNodeKind,
  size: Int64?
) -> MegaNode {
  MegaNode(
    handle: handle,
    parent: parent,
    name: name,
    kind: kind,
    size: size,
    creationDate: Date(timeIntervalSince1970: 1_800_000_000),
    modificationDate: Date(timeIntervalSince1970: 1_800_000_000),
    fingerprint: nil
  )
}

final class UploadProgressRecorder: @unchecked Sendable {
  private let lock = NSLock()
  private var stored: [MegaTransferProgress] = []

  func record(_ value: MegaTransferProgress) {
    lock.lock()
    stored.append(value)
    lock.unlock()
  }

  var events: [MegaTransferProgress] {
    lock.lock()
    defer { lock.unlock() }
    return stored
  }
}
