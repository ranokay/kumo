import Foundation
import KumoMegaFake
import Testing

@testable import KumoLogic

/// A crash while a claim held a change must not lose it: the pending row makes
/// resume run the reload/reconcile path, which reads the whole tree back
/// (UPLOAD-10, ADR-0012).
@Suite("Account upload recovery")
struct AccountUploadRecoveryTests {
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
      onWrite: {},
      onReload: {}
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
      server: harness.server,
      sessions: harness.sessions,
      manager: harness.manager,
      domainIdentifier: harness.engine.domainIdentifier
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
}
