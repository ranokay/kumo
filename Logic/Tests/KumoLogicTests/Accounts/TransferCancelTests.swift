import Foundation
import KumoMegaFake
import Testing

@testable import KumoLogic

/// ADR-0013's Cancel on an upload and on a download the user opened, and the
/// Drive's per-Account Retry.
@Suite("Transfer cancels")
struct TransferCancelTests {
  @Test("TRANSFER-4: cancel fails the call and its retries, and the Drive's Retry restarts it")
  func cancellingAnUploadFailsItsCallAndRetries() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let signedIn = try await signInForUploads(harness)
    let router = ExtensionRequestRouter(engine: harness.engine, appDescription: "Kumo")
    let template = "template-cancel"
    let pending = try await harness.engine.beginCreation(
      template: template,
      parent: signedIn.documents.identifier,
      name: "report.txt",
      kind: .file
    )
    let staged = try stageUpload(Data("cancel me".utf8), for: pending.identifier, in: harness)
    harness.server.uploads.holdNextUploadBeforeNode()

    let first = Task {
      await router.handle(
        Self.uploadRequest(
          harness: harness, pending: pending, template: template,
          staged: staged, name: "report.txt"),
        send: { _ in }
      )
    }
    #expect(await harness.server.uploads.waitUntilUploadHeldBeforeNode())
    #expect(await harness.engine.cancelUpload(item: pending.identifier))

    guard case .uploadFailure(_, let reason, let code) = await first.value else {
      Issue.record("the cancelled call did not answer with a failure")
      return
    }
    #expect(code == .cannotSynchronize)
    #expect(reason == "Upload cancelled")
    #expect(FileManager.default.fileExists(atPath: staged.path), "the clone vanished")
    let notifier = harness.notifier as? RecordingNotifier
    #expect(
      notifier?.events.contains { event in
        if case .uploadFailed = event { return true }
        return false
      } == false,
      "cancelling posted a notification"
    )
    let record = try #require(
      try ItemStoreReader(url: harness.engine.storeURL(for: harness.engine.domainIdentifier))
        .failedCall(identifier: pending.identifier))
    #expect(record.code == .cannotSynchronize)
    #expect(record.cancelled)
    #expect(record.reason == "Upload cancelled")

    // A retry with the same content fails the same way until the Drive retries.
    let retry = await router.handle(
      Self.uploadRequest(
        harness: harness, pending: pending, template: template,
        staged: staged, name: "report.txt"),
      send: { _ in }
    )
    guard case .uploadFailure(_, let retryReason, let retryCode) = retry else {
      Issue.record("a cancelled retry uploaded: \(retry)")
      return
    }
    #expect(retryCode == .cannotSynchronize)
    #expect(retryReason == "Upload cancelled")

    #expect(await harness.engine.retryFailedUploads() == 1)
    #expect(
      harness.manager.resolvedSignals
        == [
          RecordingFileProviderManager.ResolvedSignal(
            identifier: harness.engine.domainIdentifier, error: .cannotSynchronize)
        ]
    )
    #expect(try harness.engine.failureRecord(pending.identifier) == nil)

    let restarted = await router.handle(
      Self.uploadRequest(
        harness: harness, pending: pending, template: template,
        staged: staged, name: "report.txt"),
      send: { _ in }
    )
    guard case .uploaded(_, let row) = restarted else {
      Issue.record("the Drive's Retry did not restart the upload: \(restarted)")
      return
    }
    #expect(row.name == "report.txt")
    #expect(!FileManager.default.fileExists(atPath: staged.path), "the clone survived")
  }

  @Test("TRANSFER-4: a later save clears the cancel gate")
  func aLaterSaveClearsTheCancelGate() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let signedIn = try await signInForUploads(harness)
    let router = ExtensionRequestRouter(engine: harness.engine, appDescription: "Kumo")
    let template = "template-save"
    let pending = try await harness.engine.beginCreation(
      template: template,
      parent: signedIn.documents.identifier,
      name: "report.txt",
      kind: .file
    )
    let staged = try stageUpload(Data("first".utf8), for: pending.identifier, in: harness)
    harness.server.uploads.holdNextUploadBeforeNode()
    let first = Task {
      await router.handle(
        Self.uploadRequest(
          harness: harness, pending: pending, template: template,
          staged: staged, name: "report.txt"),
        send: { _ in }
      )
    }
    #expect(await harness.server.uploads.waitUntilUploadHeldBeforeNode())
    #expect(await harness.engine.cancelUpload(item: pending.identifier))
    _ = await first.value

    // The user saves again: the clone's stamp changes, so the gate clears.
    try Data("second, longer save".utf8).write(to: staged)
    let saved = await router.handle(
      Self.uploadRequest(
        harness: harness, pending: pending, template: template,
        staged: staged, name: "report.txt"),
      send: { _ in }
    )
    guard case .uploaded = saved else {
      Issue.record("a later save stayed cancelled: \(saved)")
      return
    }
    #expect(try harness.engine.failureRecord(pending.identifier) == nil)
  }

  @Test(
    "TRANSFER-2: the Drive's Retry clears and signals only that Drive")
  func retryClearsOnlyItsOwnDrive() async throws {
    let first = try makeHarness()
    let second = try makeHarness()
    defer {
      try? FileManager.default.removeItem(at: first.directory)
      try? FileManager.default.removeItem(at: second.directory)
    }
    let firstSignedIn = try await signInForUploads(first)
    let secondSignedIn = try await signInForUploads(second)
    let firstRow = try #require(
      try firstSignedIn.reader.item(at: ["Documents", "budget.csv"]))
    let secondRow = try #require(
      try secondSignedIn.reader.item(at: ["Documents", "budget.csv"]))
    try ItemStoreWriter(url: first.engine.storeURL(for: first.engine.domainIdentifier))
      .recordFailure(
        identifier: firstRow.identifier,
        name: "budget.csv",
        reason: "MEGA refused the request",
        code: .cannotSynchronize,
        consecutiveUnknown: 0,
        cancelled: false,
        stamp: nil,
        now: Date(timeIntervalSince1970: 1_800_000_000)
      )
    try ItemStoreWriter(url: second.engine.storeURL(for: second.engine.domainIdentifier))
      .recordFailure(
        identifier: secondRow.identifier,
        name: "budget.csv",
        reason: "MEGA refused the request",
        code: .cannotSynchronize,
        consecutiveUnknown: 0,
        cancelled: false,
        stamp: nil,
        now: Date(timeIntervalSince1970: 1_800_000_000)
      )

    #expect(await first.engine.retryFailedUploads() == 1)
    #expect(first.engine.failureRecord(firstRow.identifier) == nil)
    #expect(
      first.manager.resolvedSignals.map(\.identifier) == [first.engine.domainIdentifier])
    let untouched = try #require(second.engine.failureRecord(secondRow.identifier))
    #expect(untouched.code == .cannotSynchronize)
    #expect(second.manager.resolvedSignals.isEmpty)
  }

  @Test("TRANSFER-5: Cancel on an opened download cancels it, drops its bytes and logs it")
  func cancellingADownloadDropsItsBytesAndLogsIt() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let signedIn = try await signIn(harness)
    harness.server.downloads.stall(signedIn.row.handle)
    let router = ExtensionRequestRouter(engine: harness.engine, appDescription: "Kumo")
    let callID = UUID()

    let call = Task {
      await router.handle(
        .fetchContents(
          id: callID, domain: harness.engine.domainIdentifier,
          item: signedIn.row.identifier.hex),
        send: { _ in }
      )
    }
    #expect(await harness.server.downloads.waitUntilStalled(signedIn.row.handle))
    let live = await harness.engine.transfers()
    #expect(live.live.contains { $0.item == signedIn.row.identifier.hex })

    await harness.engine.cancelTransferDownload(item: signedIn.row.identifier)

    // The extension turns the cancelled answer into NSUserCancelledError
    // (OPEN-4's extension test); the engine answers cancelled here.
    #expect(await call.value == .cancelled(id: callID))
    #expect(
      !FileManager.default.fileExists(
        atPath: harness.downloadsDirectory
          .appendingPathComponent(signedIn.row.identifier.hex).path),
      "the cancelled download kept its bytes"
    )
    #expect(harness.manager.downloadRequests.isEmpty)
    #expect(try harness.engine.readRow(identifier: signedIn.row.identifier) != nil)

    let transfers = await harness.engine.transfers()
    #expect(
      transfers.history.contains {
        $0.item == signedIn.row.identifier.hex
          && $0.outcome == .cancelled
          && $0.name == signedIn.row.name
      })
    #expect(!transfers.live.contains { $0.item == signedIn.row.identifier.hex })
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

  private func signIn(_ harness: Harness) async throws -> (row: StoredItem, record: AccountRecord) {
    let record = try await harness.engine.signIn(
      email: harness.fixture.account.email,
      password: MegaFixtures.fakePassword
    )
    let reader = ItemStoreReader(url: harness.engine.storeURL(for: record.domainIdentifier))
    let row = try #require(try reader.item(at: ["Documents", "budget.csv"]))
    return (row, record)
  }
}
