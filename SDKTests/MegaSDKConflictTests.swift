// The protocol ports are async; these doubles answer without suspension.
// swiftlint:disable async_without_await

import Foundation
import KumoLogic
import Synchronization
import Testing

/// CONF-2 at the SDK layer: an edit made on MEGA while the staged transfer is
/// held is caught before the copy commits, and the copy keeps the Mac's edit as
/// a new file with no Version chain (ADR-0005, ADR-0012).
@Suite("SDK conflicted copies")
struct MegaSDKConflictTests {
  // The scenario's steps read in order: sign in, seed, hold, edit, publish.
  // swiftlint:disable function_body_length
  @Test(arguments: TestAccount.all)
  func anEditDuringTheStagedUploadBecomesTheCopy(account: TestAccount) async throws {
    let credentials = try account.credentials()
    let directory = try TemporaryDirectory()
    defer { directory.remove() }
    let factory = ConflictMegaFactory(directory: directory)
    let manager = SDKConflictFileProvider()
    let storeDirectory = directory.url.appendingPathComponent("ItemStore", isDirectory: true)
    let uploads = directory.url.appendingPathComponent("Uploads", isDirectory: true)
    let engine = AccountEngine(
      paths: .init(
        store: storeDirectory,
        downloads: directory.url.appendingPathComponent("Downloads", isDirectory: true),
        uploads: uploads),
      ports: .init(
        megaFactory: factory,
        registry: AccountRegistry(
          url: directory.url.appendingPathComponent("Accounts.json")),
        sessions: ConflictSessionStore(),
        fileProvider: manager
      ),
      clock: SystemKumoClock()
    )
    let writer = factory.makeMega(for: "second-writer")

    do {
      let record = try await engine.signIn(
        email: credentials.email, password: credentials.password)
      let reader = ItemStoreReader(url: engine.storeURL(for: record.domainIdentifier))
      let root = try await engine.rootNode()
      _ = try await writer.signIn(
        email: credentials.email, password: credentials.password)
      try await writer.fetchNodes { _ in
        // The second writer does not need fetch progress.
      }
      let name = "conflict-\(UUID().uuidString.prefix(8)).txt"
      let first = try writeFile("the first version", named: name)
      let node = try await writer.uploadFile(at: first, named: name, in: root.handle)
      try await engine.forceReload()
      let item = try #require(
        try reader.item(at: [name]),
        "the reload did not write the seeded file")
      #expect(item.handle == node.handle)

      // The Mac's save: the clone, then the first check sees no conflict.
      let stagedDirectory = uploads.appendingPathComponent(
        record.domainIdentifier, isDirectory: true)
      try FileManager.default.createDirectory(
        at: stagedDirectory, withIntermediateDirectories: true)
      let staged = stagedDirectory.appendingPathComponent(item.identifier.hex)
      try Data("the Mac's second version".utf8).write(to: staged)

      await engine.armStopPoint(DebugStopPoints.uploadCommit)
      let call = Task {
        try await engine.upload(
          item: item.identifier,
          template: nil,
          parent: item.parent,
          name: item.name,
          kind: .file,
          stagedPath: staged,
          baseVersion: SocketItemVersion(
            content: Data(item.handle.hex.utf8), metadata: Data("m".utf8))
        )
      }
      let reached = await engine.waitForStopPoint(
        DebugStopPoints.uploadCommit, timeout: 60)
      #expect(reached, "the staged upload never reached the commit point")
      let second = try writeFile("the version MEGA got meanwhile", named: name)
      let cloud = try await writer.uploadFile(at: second, named: name, in: root.handle)
      try await waitForHandle(reader, item.identifier, cloud.handle)
      await engine.releaseStopPoint(DebugStopPoints.uploadCommit)

      let row = try await call.value
      #expect(row.conflictedCopy, "the edit made on MEGA during the upload was not a conflict")
      #expect(row.identifier == item.identifier)
      #expect(row.name.contains(ConflictedCopyName.marker), "the copy is named \(row.name)")
      #expect(row.handle != cloud.handle && row.handle != node.handle)

      // The copy is a new file in the cloud version's folder, with no Version
      // chain; the cloud version keeps its node.
      let children = try await writer.children(of: root.handle)
      #expect(children.contains { $0.handle == row.handle && $0.name == row.name })
      #expect(children.contains { $0.handle == cloud.handle && $0.name == name })
      let versions = try await factory.versions(of: row.handle)
      #expect(
        versions.count == 1 && versions.first?.handle == row.handle,
        "the copy already holds an earlier Version")

      // The cloud version's row waits for the copy's rename, then lands and is
      // downloaded (UPLOAD-7's ordering).
      #expect(try reader.item(handle: cloud.handle) == nil, "the cloud row appeared early")
      manager.setLocalName(row.name, forItem: item.identifier.hex)
      let published = try #require(
        await waitForRow(reader, handle: cloud.handle),
        "the cloud version was never published")
      #expect(published.identifier != row.identifier)
      #expect(
        await waitForDownload(manager, published.identifier.hex),
        "the cloud version's download was not requested")
    } catch {
      await factory.logoutAll()
      throw error
    }
    await factory.logoutAll()
  }
  // swiftlint:enable function_body_length

  private func writeFile(_ contents: String, named name: String) throws -> URL {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("kumo-sdk-conflict-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let url = directory.appendingPathComponent(name)
    try Data(contents.utf8).write(to: url)
    return url
  }

  private func waitForHandle(
    _ reader: ItemStoreReader,
    _ identifier: ItemIdentifier,
    _ handle: MegaHandle
  ) async throws {
    let deadline = Date().addingTimeInterval(30)
    while Date() < deadline {
      if try reader.item(identifier)?.handle == handle {
        return
      }
      try await Task.sleep(for: .milliseconds(100))
    }
    Issue.record("the store never applied the other writer's version")
  }

  private func waitForDownload(
    _ manager: SDKConflictFileProvider,
    _ identifier: String
  ) async -> Bool {
    let deadline = Date().addingTimeInterval(10)
    while Date() < deadline {
      if manager.downloadRequests.contains(identifier) {
        return true
      }
      try? await Task.sleep(for: .milliseconds(50))
    }
    return false
  }

  private func waitForRow(
    _ reader: ItemStoreReader,
    handle: MegaHandle
  ) async -> StoredItem? {
    let deadline = Date().addingTimeInterval(30)
    while Date() < deadline {
      if let row = try? reader.item(handle: handle) {
        return row
      }
      try? await Task.sleep(for: .milliseconds(100))
    }
    return nil
  }
}

/// Reads the copy's Version chain through a second client, which the app's
/// protocol does not expose.
final class ConflictMegaFactory: MegaFactory, @unchecked Sendable {
  private let directory: TemporaryDirectory
  private let adapters = Mutex<[MegaSDKAdapter]>([])

  init(directory: TemporaryDirectory) {
    self.directory = directory
  }

  func makeMega(for domainIdentifier: String) -> any MegaProtocol {
    let cache = directory.url.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try? FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
    let adapter = MegaSDKAdapter(cacheDirectory: cache, accountLabel: domainIdentifier)
    adapters.withLock { $0.append(adapter) }
    return adapter
  }

  func discardMega(for _: String) {
    // The test never discards a signed-in Account.
  }

  func versions(of handle: MegaHandle) async throws -> [MegaNode] {
    let adapter = adapters.withLock { $0.first(where: { $0.clientUserAgent().isEmpty == false }) }
    guard let adapter else { return [] }
    return try await adapter.versions(of: handle)
  }

  func logoutAll() async {
    let made = adapters.withLock { $0 }
    for adapter in made {
      try? await adapter.logout()
    }
    adapters.withLock { $0.removeAll() }
  }
}

/// The app's File Provider port in this test: it records download requests and
/// answers the name the system reports for the copy.
final class SDKConflictFileProvider: FileProviderManaging, @unchecked Sendable {
  private struct State {
    var localNames: [String: String] = [:]
    var downloads: [String] = []
  }

  private let state = Mutex(State())

  init() {}

  func setLocalName(_ name: String, forItem identifier: String) {
    state.withLock { $0.localNames[identifier] = name }
  }

  var downloadRequests: [String] {
    state.withLock { $0.downloads }
  }

  func addDomain(identifier _: String, displayName _: String) async throws {
    // The engine's sign-in adds the Drive; this test has no domains.
  }

  func domainIdentifiers() async throws -> [String] {
    []
  }

  func domainStates() async throws -> [FileProviderDomainState] {
    []
  }

  func waitForStabilization(identifier _: String, timeout _: TimeInterval) async throws {
    // The engine does not wait for the system in this test.
  }

  func reimportItems(driveIdentifier _: String) async throws {
    // This test never rebuilds an item store.
  }

  func localName(driveIdentifier _: String, itemIdentifier: String) async -> String? {
    state.withLock { $0.localNames[itemIdentifier] }
  }

  func requestDownloadForItem(driveIdentifier _: String, itemIdentifier: String) async {
    state.withLock { $0.downloads.append(itemIdentifier) }
  }

  func requestDownloadForItem(
    driveIdentifier _: String,
    itemIdentifier: String,
    offset _: Int64,
    length _: Int64
  ) async {
    state.withLock { $0.downloads.append(itemIdentifier) }
  }

  func signalErrorResolved(
    driveIdentifier _: String,
    error _: FileProviderResolvedError
  ) async {
    // This test never reports a resolved error.
  }

  func evictItem(driveIdentifier _: String, itemIdentifier _: String) async throws {
    // This test never evicts an item.
  }

  func signalWorkingSet(driveIdentifier _: String) async -> Bool {
    true
  }
}

final class ConflictSessionStore: SessionStore, @unchecked Sendable {
  private let tokens = Mutex<[MegaHandle: String]>([:])

  func save(token: String, for userHandle: MegaHandle) throws {
    tokens.withLock { $0[userHandle] = token }
  }

  func token(for userHandle: MegaHandle) throws -> String? {
    tokens.withLock { $0[userHandle] }
  }

  func delete(for userHandle: MegaHandle) throws {
    tokens.withLock { _ = $0.removeValue(forKey: userHandle) }
  }
}

// swiftlint:enable async_without_await
