import Foundation
import KumoMegaFake
import Testing

@testable import KumoLogic

/// A crash while a claim held a change must not lose it: the pending row makes
/// resume run the reload/reconcile path, which reads the whole tree back
/// (UPLOAD-10, ADR-0012).
@Suite("Account upload recovery")
struct AccountUploadRecoveryTests {  // swiftlint:disable:this type_body_length
  @Test(
    "UPLOAD-10: a crash while a claim holds a foreign change leaves it to the resume reconcile"
  )
  // swiftlint:disable:next function_body_length
  func aCrashedClaimIsRecoveredByTheReloadPath() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let record = context.record
    let reader = context.reader
    let documents = context.documents
    let name = "foreign.txt"
    let contents = Data("foreign".utf8)
    let pending = try await harness.engine.beginCreation(
      template: UUID().uuidString,
      parent: documents.identifier,
      name: name,
      kind: .file
    )

    // Pause the engine's feed so only the claim's applier sees the change.
    harness.server.pauseChangeDelivery(for: harness.fixture.account.email)
    let client = try await uploadSecondClient(harness)
    let source = FileManager.default.temporaryDirectory
      .appendingPathComponent("kumo-foreign-\(UUID().uuidString).txt")
    try contents.write(to: source)
    defer { try? FileManager.default.removeItem(at: source) }
    let foreign = try await client.uploadFile(
      at: source, named: name, in: documents.handle)

    let claims = UploadClaims()
    _ = claims.begin(
      UploadClaims.Claim(
        item: pending.identifier,
        generation: UUID(),
        oldHandle: nil,
        parent: documents.handle,
        name: name,
        kind: .file,
        size: Int64(contents.count)
      ))
    let applier = StoreChangeApplier(
      storeURL: harness.engine.storeURL(for: record.domainIdentifier),
      clock: harness.clock,
      logger: nil,
      holding: false,
      claims: claims,
      onWrite: {
        // This test only reads the store after the applier runs.
      },
      onReload: {
        // This test only reads the store after the applier runs.
      }
    )
    applier.receive(
      .changes(
        MegaNodeChangeBatch(changes: [
          MegaNodeChange(node: foreign, isRemoved: false)
        ])))
    #expect(try reader.item(at: ["Documents", name]) == nil, "the held change reached the store")

    // Crash: the applier and its claim are gone, but the pending row survived.
    let restarted = try makeHarness(
      directory: harness.directory,
      domainIdentifier: harness.engine.domainIdentifier,
      options: HarnessOptions(
        server: harness.server,
        sessions: harness.sessions,
        manager: harness.manager,
      )
    )
    try await restarted.engine.resume(record)

    let recovered = try #require(
      try ItemStoreReader(url: restarted.engine.storeURL(for: record.domainIdentifier))
        .item(at: ["Documents", name])
    )
    #expect(recovered.handle == foreign.handle)
    #expect(recovered.size == Int64(contents.count))
    try? await client.logout()
  }

  @Test(
    "UPLOAD-12: a creation MEGA made before a crash is adopted without a second request"
  )
  // swiftlint:disable:next function_body_length
  func aCrashedFolderCreationIsAdopted() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let record = context.record
    let reader = context.reader
    let documents = context.documents
    let template = UUID().uuidString
    let name = "Foreign Folder"
    // The creation started long before MEGA made the folder in this test.
    let pendingID = ItemIdentifier.random()
    _ = try ItemStoreWriter(url: harness.engine.storeURL(for: record.domainIdentifier))
      .beginUpload(
        identifier: pendingID,
        templateIdentifier: template,
        parent: documents.identifier,
        name: name,
        kind: .folder,
        now: Date(timeIntervalSince1970: 1_700_000_000)
      )
    let pending = try await harness.engine.beginCreation(
      template: template,
      parent: documents.identifier,
      name: name,
      kind: .folder
    )
    #expect(pending.identifier == pendingID)

    // MEGA makes the folder while the app is dead: the store learns it only
    // from the resume reconcile.
    harness.server.pauseChangeDelivery(for: harness.fixture.account.email)
    let client = try await uploadSecondClient(harness)
    let foreign = try await client.createFolder(named: name, in: documents.handle)
    #expect(try reader.item(at: ["Documents", name]) == nil)

    let restarted = try makeHarness(
      directory: harness.directory,
      domainIdentifier: harness.engine.domainIdentifier,
      options: HarnessOptions(
        server: harness.server,
        sessions: harness.sessions,
        manager: harness.manager,
      )
    )
    try await restarted.engine.resume(record)
    let restartedReader = ItemStoreReader(
      url: restarted.engine.storeURL(for: record.domainIdentifier))
    let reconciled = try #require(try restartedReader.item(at: ["Documents", name]))
    #expect(reconciled.handle == foreign.handle)

    let requests = harness.server.uploads.createFolderRequests(named: name)
    let replay = try await restarted.engine.beginCreation(
      template: template,
      parent: documents.identifier,
      name: name,
      kind: .folder
    )
    #expect(replay.identifier == pending.identifier)
    let row = try await restarted.engine.upload(
      item: replay.identifier,
      template: template,
      parent: documents.identifier,
      name: name,
      kind: .folder,
      stagedPath: nil
    )
    #expect(row.identifier == pending.identifier)
    #expect(row.handle == foreign.handle)
    #expect(
      harness.server.uploads.createFolderRequests(named: name) == requests,
      "the retry asked MEGA for a second folder")
    #expect(
      try restartedReader.item(named: name, parent: documents.identifier)?.identifier
        == pending.identifier)
    #expect(try restartedReader.item(reconciled.identifier) == nil)
    try? await client.logout()
  }

  @Test(
    "UPLOAD-10: a crash during a new Version reconciles the change its claim held"
  )
  // swiftlint:disable:next function_body_length
  func aCrashedVersionUploadIsReconciled() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let record = context.record
    let reader = context.reader
    let documents = context.documents
    let original = try #require(try reader.item(at: ["Documents", "budget.csv"]))
    // A new Version's upload leaves this marker; races the commit.
    _ = try ItemStoreWriter(url: harness.engine.storeURL(for: record.domainIdentifier))
      .beginUpload(
        identifier: original.identifier,
        templateIdentifier: nil,
        parent: original.parent,
        name: original.name,
        kind: .file,
        now: harness.clock.now
      )
    #expect(try reader.pendingUpload(identifier: original.identifier) != nil)

    harness.server.pauseChangeDelivery(for: harness.fixture.account.email)
    let client = try await uploadSecondClient(harness)
    let renamed = try await client.rename(original.handle, to: "renamed.csv")
    let claims = UploadClaims()
    _ = claims.begin(
      UploadClaims.Claim(
        item: original.identifier,
        generation: UUID(),
        oldHandle: original.handle,
        parent: documents.handle,
        name: original.name,
        kind: .file,
        size: original.size
      ))
    let applier = StoreChangeApplier(
      storeURL: harness.engine.storeURL(for: record.domainIdentifier),
      clock: harness.clock,
      logger: nil,
      holding: false,
      claims: claims,
      onWrite: {
        // This test only reads the store after the applier runs.
      },
      onReload: {
        // This test only reads the store after the applier runs.
      }
    )
    applier.receive(
      .changes(
        MegaNodeChangeBatch(changes: [
          MegaNodeChange(node: renamed, isRemoved: false)
        ])))
    #expect(try reader.item(original.identifier)?.name == "budget.csv")

    let restarted = try makeHarness(
      directory: harness.directory,
      domainIdentifier: harness.engine.domainIdentifier,
      options: HarnessOptions(
        server: harness.server,
        sessions: harness.sessions,
        manager: harness.manager,
      )
    )
    try await restarted.engine.resume(record)
    let restartedReader = ItemStoreReader(
      url: restarted.engine.storeURL(for: record.domainIdentifier))
    let after = try #require(try restartedReader.item(original.identifier))
    #expect(after.name == "renamed.csv")
    #expect(try restartedReader.item(at: ["Documents", "budget.csv"]) == nil)
    #expect(
      try restartedReader.pendingUpload(identifier: original.identifier) == nil,
      "the recovered new-Version marker survived the reconcile")
    try? await client.logout()
  }
  @Test(
    "UPLOAD-10: a superseded run passes its held foreign change to the new claim"
  )
  // swiftlint:disable:next function_body_length
  func aSupersededRunPassesItsHeldChanges() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let record = context.record
    let reader = context.reader
    let documents = context.documents
    let name = "shared.txt"
    let contents = Data("foreign".utf8)
    harness.server.pauseChangeDelivery(for: harness.fixture.account.email)
    let client = try await uploadSecondClient(harness)
    let source = FileManager.default.temporaryDirectory
      .appendingPathComponent("kumo-shared-\(UUID().uuidString).txt")
    try contents.write(to: source)
    defer { try? FileManager.default.removeItem(at: source) }
    let foreign = try await client.uploadFile(
      at: source, named: name, in: documents.handle)

    let claims = UploadClaims()
    let item = ItemIdentifier.random()
    _ = claims.begin(
      UploadClaims.Claim(
        item: item,
        generation: UUID(),
        oldHandle: nil,
        parent: documents.handle,
        name: name,
        kind: .file,
        size: Int64(contents.count)
      ))
    let applier = StoreChangeApplier(
      storeURL: harness.engine.storeURL(for: record.domainIdentifier),
      clock: harness.clock,
      logger: nil,
      holding: false,
      claims: claims,
      onWrite: {
        // This test only reads the store after the applier runs.
      },
      onReload: {
        // This test only reads the store after the applier runs.
      }
    )
    applier.receive(
      .changes(
        MegaNodeChangeBatch(changes: [
          MegaNodeChange(node: foreign, isRemoved: false)
        ])))
    #expect(try reader.item(at: ["Documents", name]) == nil)

    // A newer save supersedes the run and starts a new claim generation.
    let newGeneration = claims.begin(
      UploadClaims.Claim(
        item: item,
        generation: UUID(),
        oldHandle: nil,
        parent: documents.handle,
        name: name,
        kind: .file,
        size: Int64(contents.count)
      ))
    let held = claims.end(item, generation: newGeneration)
    #expect(
      held.map(\.node.handle) == [foreign.handle],
      "the superseded claim's held change did not carry over")
    applier.releaseHeld(held)

    let row = try #require(try reader.item(at: ["Documents", name]))
    #expect(row.handle == foreign.handle)
    #expect(row.size == Int64(contents.count))
    try? await client.logout()
  }
}
