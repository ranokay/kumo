import Foundation
import KumoMegaFake
import Testing

@testable import KumoLogic

/// TRANSFER-2 and TRANSFER-4: Cancel works on every upload row the model shows,
/// including an SDK-resumed transfer no call claimed and a Waiting row with no
/// transfer at all.
@Suite("Transfer cancel gates")
struct TransferCancelGateTests {
  @Test(
    "TRANSFER-4: Cancel on an SDK-resumed upload no call claimed stops it and leaves a Failed row"
  )
  func cancellingAResumedUploadStopsItAndLeavesAFailedRow() async throws {
    let setup = try await makeResumedSetup(name: "resumed-cancel.txt")
    defer { try? FileManager.default.removeItem(at: setup.harness.directory) }
    #expect(await waitForResumedRun(setup.restarted, item: setup.pending.identifier))

    #expect(await setup.restarted.engine.cancelUpload(item: setup.pending.identifier))
    #expect(
      setup.harness.server.isResumedUploadActive(path: setup.staged) == false,
      "the SDK-resumed transfer was not cancelled"
    )
    let transfers = await setup.restarted.engine.transfers()
    #expect(
      transfers.failed.contains {
        $0.item == setup.pending.identifier.hex && $0.reason == "Upload cancelled"
      },
      "the cancelled resumed upload left no Failed row"
    )

    var retryError: (any Error)?
    do {
      _ = try await setup.restarted.engine.upload(
        item: setup.pending.identifier,
        template: nil,
        parent: setup.documents.identifier,
        name: "resumed-cancel.txt",
        kind: .file,
        stagedPath: setup.staged
      )
    } catch {
      retryError = error
    }
    #expect(
      retryError as? UploadFailure == .cancelledByUser,
      "the resumed upload's retry was not gated: \(retryError as Any)"
    )
  }

  @Test("TRANSFER-2: Cancel on a Waiting row with no transfer writes the cancel gate")
  func cancellingAWaitingRowWritesTheGate() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let item = try #require(try context.reader.item(at: ["Documents", "budget.csv"]))
    let staged = try stageUpload(Data("a waiting save".utf8), for: item.identifier, in: harness)
    let stamp = try uploadStamp(staged)
    try ItemStoreWriter(url: harness.engine.storeURL(for: harness.engine.domainIdentifier))
      .recordFailure(
        identifier: item.identifier,
        name: item.name,
        reason: "Storage full",
        code: .insufficientQuota,
        consecutiveUnknown: 0,
        cancelled: false,
        stamp: stamp,
        now: harness.clock.now
      )
    let waiting = TransfersModel.snapshot(
      TransfersInput(
        live: [], failed: await harness.engine.transfers().failed, history: [],
        now: harness.clock.now)
    )
    #expect(
      waiting.live.contains {
        $0.item == item.identifier.hex && $0.reason == "Storage full"
      },
      "the Waiting record rendered no row before Cancel"
    )

    #expect(await harness.engine.cancelUpload(item: item.identifier))
    let record = try #require(try harness.engine.failureRecord(item.identifier))
    #expect(record.cancelled)
    #expect(record.reason == "Upload cancelled")
    // The system still holds the Waiting row's error, so the Retry signals
    // that code rather than inventing a cannotSynchronize the system never saw.
    #expect(record.code == .insufficientQuota)

    var uploadError: (any Error)?
    do {
      _ = try await harness.engine.upload(
        item: item.identifier,
        template: nil,
        parent: context.documents.identifier,
        name: item.name,
        kind: .file,
        stagedPath: staged
      )
    } catch {
      uploadError = error
    }
    #expect(
      uploadError as? UploadFailure == .cancelledByUser,
      "the Waiting row's retry was not gated: \(uploadError as Any)"
    )

    // The Drive's Retry clears the record and signals the code the system
    // still holds, so its retry can run.
    #expect(await harness.engine.retryFailedUploads() == 1)
    #expect(
      harness.manager.resolvedSignals
        == [
          RecordingFileProviderManager.ResolvedSignal(
            identifier: harness.engine.domainIdentifier, error: .insufficientQuota)
        ]
    )
  }

  @Test("TRANSFER-4: a newer save's pending stamp keeps an earlier Cancel from overwriting it")
  func aNewerSaveWinsOverAnEarlierCancel() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let template = "newer-save-\(UUID().uuidString)"
    let pending = try await harness.engine.beginCreation(
      template: template,
      parent: context.documents.identifier,
      name: "newer-save.txt",
      kind: .file
    )
    let staged = try stageUpload(
      Data("the older save".utf8), for: pending.identifier, in: harness)
    harness.server.uploads.holdNextUploadBeforeNode()
    let call = Task {
      try await harness.engine.upload(
        item: pending.identifier,
        template: template,
        parent: context.documents.identifier,
        name: "newer-save.txt",
        kind: .file,
        stagedPath: staged
      )
    }
    #expect(await harness.server.uploads.waitUntilUploadHeldBeforeNode())

    // A newer save wrote its own pending stamp while the cancel was in flight.
    try ItemStoreWriter(
      url: harness.engine.storeURL(for: harness.engine.domainIdentifier)
    ).beginUpload(
      identifier: pending.identifier,
      templateIdentifier: template,
      parent: context.documents.identifier,
      name: "newer-save.txt",
      kind: .file,
      stamp: UploadStamp(size: 9_999, modifiedMilliseconds: nil),
      now: harness.clock.now
    )
    #expect(await harness.engine.cancelUpload(item: pending.identifier))
    _ = try? await call.value
    #expect(try harness.engine.failureRecord(pending.identifier) == nil)
    #expect(await harness.engine.transfers().failed.isEmpty)
  }

}
