import Foundation
import KumoMegaFake
import Testing

@testable import KumoLogic

/// ADR-0012's five-in-a-row rule through the router and the engine together:
/// the answer is the mapping this call's failure produced, and it matches the
/// record the store holds.
@Suite("Transfer failure routing")
struct TransferFailureRoutingTests {
  @Test("TRANSFER-2: five unknown failures answer transient, then final, matching the store")
  func fiveUnknownFailuresAnswerTransientThenFinal() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let template = "failure-routing-\(UUID().uuidString)"
    let pending = try await harness.engine.beginCreation(
      template: template,
      parent: context.documents.identifier,
      name: "unstable.txt",
      kind: .file
    )
    let staged = try stageUpload(Data("unstable".utf8), for: pending.identifier, in: harness)
    let router = ExtensionRequestRouter(engine: harness.engine, appDescription: "Kumo")

    // An older final record must not answer the first call of this run.
    try ItemStoreWriter(url: harness.engine.storeURL(for: harness.engine.domainIdentifier))
      .recordFailure(
        identifier: pending.identifier,
        name: "unstable.txt",
        reason: "an older final failure",
        code: .cannotSynchronize,
        consecutiveUnknown: 0,
        cancelled: false,
        stamp: nil,
        now: harness.clock.now
      )

    for index in 0..<5 {
      harness.server.uploads.failNextUploads(
        with: MegaError.mega(code: -5, message: "rate limited"), count: 1)
      let answer = await router.handle(
        Self.uploadRequest(
          harness: harness, pending: pending, template: template,
          staged: staged, name: "unstable.txt"),
        send: { _ in }
      )
      let expected: SocketUploadFailureCode =
        index < 4 ? .serverUnreachable : .cannotSynchronize
      guard case .uploadFailure(_, let reason, let code) = answer else {
        Issue.record("call \(index + 1) did not answer a failure: \(answer)")
        return
      }
      #expect(code == expected, "call \(index + 1) answered \(code)")
      #expect(reason == "MEGA error -5: rate limited")
      let record = try #require(try harness.engine.failureRecord(pending.identifier))
      #expect(record.code == code, "call \(index + 1) stored \(record.code) for \(code)")
      #expect(record.consecutiveUnknown == index + 1)
    }
  }

  private static func uploadRequest(
    harness: Harness,
    pending: PendingUpload,
    template: String,
    staged: URL,
    name: String
  ) -> SocketRequest {
    .upload(
      id: UUID(),
      domain: harness.engine.domainIdentifier,
      item: pending.identifier.hex,
      template: template,
      parent: pending.parent?.hex,
      name: name,
      renames: true,
      moves: true,
      targetParent: pending.parent?.hex,
      targetName: name,
      kind: "file",
      path: staged.path,
      version: nil
    )
  }
}
