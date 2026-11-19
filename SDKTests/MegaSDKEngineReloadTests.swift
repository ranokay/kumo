// The protocol ports are async; these doubles answer without suspension.
// swiftlint:disable async_without_await

import Foundation
import KumoLogic
import Synchronization
import Testing

/// The SDK layer's reload proof: the real adapter's `reload()` ends with the
/// `NULL` batch, and the engine's reconciliation writes the tree back to a
/// stale store without changing the store's epoch.
@Suite("SDK engine reload")
struct MegaSDKEngineReloadTests {
  @Test(arguments: TestAccount.all)
  func forceReloadReconcilesTheStore(account: TestAccount) async throws {
    let credentials = try account.credentials()
    let directory = try TemporaryDirectory()
    defer { directory.remove() }
    let (engine, factory) = makeEngine(directory: directory)

    do {
      let record = try await engine.signIn(
        email: credentials.email,
        password: credentials.password
      )
      let reader = ItemStoreReader(url: engine.storeURL(for: record.domainIdentifier))
      let rows = try reader.allItems(after: nil, limit: 1_000).items
      let target = try #require(rows.first { $0.kind == .file })
      let epoch = try reader.anchor().epoch

      // Simulate a change the feed missed: the row leaves the store while MEGA
      // still has the node. The reload must put it back.
      let writer = try ItemStoreWriter(url: engine.storeURL(for: record.domainIdentifier))
      try writer.applyChanges(
        [MegaNodeChange(node: node(from: target), isRemoved: true)],
        now: Date()
      )
      let afterRemoval = try reader.allItems(after: nil, limit: 1_000).items
      #expect(
        !afterRemoval.contains { $0.handle == target.handle },
        "the simulated removal left the row")

      try await engine.forceReload()

      let restored = try #require(
        try reader.allItems(after: nil, limit: 1_000).items.first {
          $0.handle == target.handle
        },
        "the reload did not restore the node"
      )
      #expect(restored.name == target.name)
      #expect(
        try reader.anchor().epoch == epoch,
        "the reload changed the store's epoch")
    } catch {
      await factory.logoutAll()
      throw error
    }
    await factory.logoutAll()
  }

  private func makeEngine(
    directory: TemporaryDirectory
  ) -> (AccountEngine, SDKTestMegaFactory) {
    let storeDirectory = directory.url.appendingPathComponent("ItemStore", isDirectory: true)
    let downloads = directory.url.appendingPathComponent("Downloads", isDirectory: true)
    let factory = SDKTestMegaFactory(directory: directory)
    let engine = AccountEngine(
      paths: .init(store: storeDirectory, downloads: downloads),
      ports: .init(
        megaFactory: factory,
        registry: AccountRegistry(
          url: directory.url.appendingPathComponent("Accounts.json")),
        sessions: SDKTestSessionStore(),
        fileProvider: SDKTestFileProvider()
      ),
      clock: SystemKumoClock()
    )
    return (engine, factory)
  }

  private func node(from item: StoredItem) -> MegaNode {
    MegaNode(
      handle: item.handle,
      parent: nil,
      name: item.name,
      kind: item.kind,
      size: item.size,
      creationDate: item.creationDate,
      modificationDate: item.modificationDate,
      fingerprint: item.fingerprint
    )
  }
}

final class SDKTestMegaFactory: MegaFactory, @unchecked Sendable {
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

  func logoutAll() async {
    let made = adapters.withLock { $0 }
    for adapter in made {
      try? await adapter.logout()
    }
    adapters.withLock { $0.removeAll() }
  }
}

final class SDKTestFileProvider: FileProviderManaging, @unchecked Sendable {
  init() {}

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

  func requestDownloadForItem(driveIdentifier _: String, itemIdentifier _: String) async {
    // This test never downloads an item.
  }

  func requestDownloadForItem(
    driveIdentifier _: String,
    itemIdentifier _: String,
    offset _: Int64,
    length _: Int64
  ) async {
    // This test never streams part of an item.
  }

  func localName(driveIdentifier _: String, itemIdentifier _: String) async -> String? {
    // The engine has no user-visible folder in this test.
    nil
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

final class SDKTestSessionStore: SessionStore, @unchecked Sendable {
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
