import Foundation
import KumoMegaFake
import Testing

@testable import KumoLogic

/// UPLOAD-18: an SDK-resumed upload is a run in the engine, so a retry joins it,
/// a newer save replaces it, `deleteItem` waits for it and a finish with no
/// call stays unclaimed. These tests use the fake's resumed-upload controls;
/// the live scenario proves the real SDK cache does the same.
@Suite("Account upload resumption")
struct AccountUploadResumedTests {  // swiftlint:disable:this type_body_length
  @Test("UPLOAD-18: a same-content retry joins the resumed transfer without uploading")
  func aRetryJoinsTheResumedRun() async throws {
    let setup = try await makeResumedSetup(name: "resumed.txt")
    defer { try? FileManager.default.removeItem(at: setup.harness.directory) }
    #expect(await waitForResumedRun(setup.restarted, item: setup.pending.identifier))
    #expect(setup.restarted.sleepPreventionActive == 1)
    let anchor = try setup.restartedReader.anchor()

    let node = try setup.harness.server.createNodeForResumedUpload(
      path: setup.staged, name: "resumed.txt", in: setup.documents.handle)
    let retry = Task {
      try await setup.restarted.engine.upload(
        item: setup.pending.identifier,
        template: nil,
        parent: setup.documents.identifier,
        name: "resumed.txt",
        kind: .file,
        stagedPath: setup.staged
      )
    }
    try await Task.sleep(for: .milliseconds(100))
    #expect(
      setup.harness.server.uploads.uploadRequests(named: "resumed.txt") == 0,
      "the retry started a second SDK upload")
    setup.harness.server.finishResumedUpload(path: setup.staged, node: node)

    let row = try await retry.value
    #expect(row.handle == node.handle)
    #expect(try setup.restartedReader.anchor().sequence == anchor.sequence + 1)
    #expect(try setup.restartedReader.item(setup.pending.identifier) == row)
    #expect(setup.restarted.sleepPreventionActive == 0)
  }

  @Test("UPLOAD-18: a newer save cancels the resumed transfer and wins")
  func aNewerSaveReplacesTheResumedRun() async throws {
    let setup = try await makeResumedSetup(name: "changed.txt")
    defer { try? FileManager.default.removeItem(at: setup.harness.directory) }
    #expect(await waitForResumedRun(setup.restarted, item: setup.pending.identifier))

    try Data("the newer save is longer".utf8).write(to: setup.staged)
    let row = try await setup.restarted.engine.upload(
      item: setup.pending.identifier,
      template: nil,
      parent: setup.documents.identifier,
      name: "changed.txt",
      kind: .file,
      stagedPath: setup.staged
    )
    #expect(row.size == Int64("the newer save is longer".utf8.count))
    #expect(
      setup.harness.server.isResumedUploadActive(path: setup.staged) == false,
      "the resumed transfer was not cancelled")
    #expect(setup.harness.server.uploads.uploadRequests(named: "changed.txt") == 1)
    #expect(setup.restarted.sleepPreventionActive == 0)
  }

  @Test("UPLOAD-18: a superseded resumed run waits for the SDK finish before uploading")
  func aSupersededResumedRunWaitsForTheFinish() async throws {
    let setup = try await makeResumedSetup(name: "held-cancel.txt")
    defer { try? FileManager.default.removeItem(at: setup.harness.directory) }
    #expect(await waitForResumedRun(setup.restarted, item: setup.pending.identifier))

    // The newer save supersedes the transfer. Its finish is the SDK's, and it
    // must arrive before the new upload starts.
    let newer = Data("the newer save waits for the cancelled transfer".utf8)
    try newer.write(to: setup.staged)
    setup.harness.server.holdNextResumedCancelFinish()
    let call = Task {
      try await setup.restarted.engine.upload(
        item: setup.pending.identifier,
        template: nil,
        parent: setup.documents.identifier,
        name: "held-cancel.txt",
        kind: .file,
        stagedPath: setup.staged
      )
    }
    #expect(await setup.harness.server.waitUntilResumedCancelFinishHeld())
    try await Task.sleep(for: .milliseconds(200))
    #expect(
      setup.harness.server.uploads.uploadRequests(named: "held-cancel.txt") == 0,
      "the new upload started before the old transfer's finish")

    setup.harness.server.releaseResumedCancelFinish()
    let row = try await call.value
    #expect(row.size == Int64(newer.count))
    #expect(setup.harness.server.uploads.uploadRequests(named: "held-cancel.txt") == 1)
    #expect(setup.restarted.sleepPreventionActive == 0)
  }

  @Test("UPLOAD-18: a second observer on the same client keeps the resumed-upload stream")
  func aSecondObserverKeepsTheStream() async throws {
    let setup = try await makeResumedSetup(name: "kept-observer.txt", announceStart: false)
    defer { try? FileManager.default.removeItem(at: setup.harness.directory) }
    // A second resume uses the same client; it must not cancel the observer
    // that is already reading that client's stream.
    try await setup.restarted.engine.resume(setup.record)

    setup.harness.server.announceResumedUpload(path: setup.staged)
    #expect(await waitForResumedRun(setup.restarted, item: setup.pending.identifier))
  }

  @Test("UPLOAD-18: every call waiting for a resumed start is released")
  func everyResumedStartWaiterIsReleased() async throws {
    let setup = try await makeResumedSetup(name: "waiters.txt", announceStart: false)
    defer { try? FileManager.default.removeItem(at: setup.harness.directory) }
    let counter = ResumedWaitCounter()
    _ = Task {
      await setup.restarted.engine.uploads.waitForResumedStart(setup.pending.identifier)
      await counter.increment()
    }
    _ = Task {
      await setup.restarted.engine.uploads.waitForResumedStart(setup.pending.identifier)
      await counter.increment()
    }
    let deadline = Date().addingTimeInterval(3)
    while await setup.restarted.engine.uploads.resumedStartWaiters[
      setup.pending.identifier
    ]?.count != 2, Date() < deadline {
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(
      await setup.restarted.engine.uploads.resumedStartWaiters[setup.pending.identifier]?.count
        == 2)
    setup.harness.server.announceResumedUpload(path: setup.staged)
    try await Task.sleep(for: .milliseconds(100))
    #expect(await counter.value == 2, "a waiter was overwritten and never resumed")
    setup.harness.clock.advance(by: 6)
  }

  @Test("UPLOAD-16: a delete waits for the resumed run and trashes its last save")
  func aDeleteWaitsForTheResumedRun() async throws {
    let setup = try await makeResumedSetup(name: "deleted-later.txt")
    defer { try? FileManager.default.removeItem(at: setup.harness.directory) }
    #expect(await waitForResumedRun(setup.restarted, item: setup.pending.identifier))

    let deletion = Task {
      try await setup.restarted.engine.deleteItem(
        item: setup.pending.identifier, recursive: false)
    }
    try await Task.sleep(for: .milliseconds(150))
    #expect(
      setup.harness.server.rubbishBinHandles(for: setup.harness.fixture.account.email).isEmpty)
    let node = try setup.harness.server.createNodeForResumedUpload(
      path: setup.staged, name: "deleted-later.txt", in: setup.documents.handle)
    setup.harness.server.finishResumedUpload(path: setup.staged, node: node)
    try await deletion.value

    let row = try #require(try setup.restartedReader.item(setup.pending.identifier))
    #expect(row.inTrash)
    #expect(
      setup.harness.server.rubbishBinHandles(for: setup.harness.fixture.account.email)
        .contains(node.handle))
  }

  @Test("UPLOAD-18: resume keeps an edit marker the SDK is still uploading")
  func resumeKeepsAResumedEditMarker() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let reader = context.reader
    let documents = context.documents
    let original = try #require(try reader.item(at: ["Documents", "budget.csv"]))
    let contents = Data("an edit the SDK resumes".utf8)
    let staged = try stageUpload(contents, for: original.identifier, in: harness)
    _ = try ItemStoreWriter(url: harness.engine.storeURL(for: context.record.domainIdentifier))
      .beginUpload(
        identifier: original.identifier,
        templateIdentifier: nil,
        parent: original.parent,
        name: original.name,
        kind: .file,
        now: harness.clock.now
      )
    harness.server.startResumedUpload(
      path: staged,
      name: original.name,
      parent: documents.handle,
      total: Int64(contents.count),
      transferred: 8
    )
    let restarted = try makeHarness(
      directory: harness.directory,
      domainIdentifier: harness.engine.domainIdentifier,
      options: HarnessOptions(
        server: harness.server,
        sessions: harness.sessions,
        manager: harness.manager
      )
    )
    try await restarted.engine.resume(context.record)
    #expect(await waitForResumedRun(restarted, item: original.identifier))
    let restartedReader = ItemStoreReader(
      url: restarted.engine.storeURL(for: context.record.domainIdentifier))
    #expect(
      try restartedReader.pendingUpload(identifier: original.identifier) != nil,
      "resume cleared a marker an active resumed run still owns")

    let node = try harness.server.createNodeForResumedUpload(
      path: staged, name: original.name, in: documents.handle)
    harness.server.finishResumedUpload(path: staged, node: node)
    try await Task.sleep(for: .milliseconds(150))
    #expect(try restartedReader.pendingUpload(identifier: original.identifier) == nil)
    #expect(try restartedReader.unclaimedUpload(identifier: original.identifier) != nil)
  }

  @Test("UPLOAD-18: a save made before .started supersedes the resumed transfer")
  func aSaveBeforeStartedSupersedes() async throws {
    let setup = try await makeResumedSetup(name: "late-start.txt", announceStart: false)
    defer { try? FileManager.default.removeItem(at: setup.harness.directory) }
    // The extension already replaced the clone with a newer save while Kumo
    // was down. The transfer still holds the older bytes, recorded in the
    // pending row's stamp.
    let newer = Data("the save made while Kumo was down is longer".utf8)
    try newer.write(to: setup.staged)
    setup.harness.server.announceResumedUpload(path: setup.staged)
    #expect(await waitForResumedRun(setup.restarted, item: setup.pending.identifier))
    _ = setup.harness.server.setUploadSpeedLimit(0)

    let row = try await setup.restarted.engine.upload(
      item: setup.pending.identifier,
      template: nil,
      parent: setup.documents.identifier,
      name: "late-start.txt",
      kind: .file,
      stagedPath: setup.staged
    )
    #expect(row.size == Int64(newer.count))
    #expect(setup.harness.server.uploads.uploadRequests(named: "late-start.txt") == 1)
    #expect(setup.harness.server.isResumedUploadActive(path: setup.staged) == false)
    #expect(setup.restarted.sleepPreventionActive == 0)
  }

  @Test("UPLOAD-18: a finish that arrives before its start still ends the run")
  func aFinishBeforeStartEndsTheRun() async throws {
    let setup = try await makeResumedSetup(name: "instant.txt", announceStart: false)
    defer { try? FileManager.default.removeItem(at: setup.harness.directory) }
    let node = try setup.harness.server.createNodeForResumedUpload(
      path: setup.staged, name: "instant.txt", in: setup.documents.handle)
    // Both events reach the engine back to back, before its run task can begin.
    setup.harness.server.startResumedUpload(
      path: setup.staged, name: "instant.txt", parent: setup.documents.handle,
      total: 64, transferred: 0)
    setup.harness.server.finishResumedUpload(path: setup.staged, node: node)

    let deadline = Date().addingTimeInterval(5)
    while try setup.restartedReader.unclaimedUpload(identifier: setup.pending.identifier) == nil,
      Date() < deadline
    {
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(
      try setup.restartedReader.unclaimedUpload(identifier: setup.pending.identifier) != nil,
      "the finish was lost")
    #expect(setup.restarted.sleepPreventionActive == 0)
    try await setup.restarted.engine.deleteItem(
      item: setup.pending.identifier, recursive: false)
    #expect(
      setup.harness.server.rubbishBinHandles(for: setup.harness.fixture.account.email)
        .contains(node.handle))
  }

  @Test("UPLOAD-18: a resumed finish with no call stays off the feed and the reload")
  func aResumedFinishWithNoCallStaysHidden() async throws {
    let setup = try await makeResumedSetup(name: "quiet.txt")
    defer { try? FileManager.default.removeItem(at: setup.harness.directory) }
    #expect(await waitForResumedRun(setup.restarted, item: setup.pending.identifier))
    let anchor = try setup.restartedReader.anchor()
    let node = try setup.harness.server.createNodeForResumedUpload(
      path: setup.staged, name: "quiet.txt", in: setup.documents.handle)
    try await Task.sleep(for: .milliseconds(100))
    #expect(
      try setup.restartedReader.anchor().sequence == anchor.sequence,
      "the active run's feed change reached the journal")

    setup.harness.server.finishResumedUpload(path: setup.staged, node: node)
    try await Task.sleep(for: .milliseconds(150))
    #expect(try setup.restartedReader.item(setup.pending.identifier) == nil)
    #expect(try setup.restartedReader.anchor().sequence == anchor.sequence)
    try await setup.restarted.engine.forceReload()
    #expect(try setup.restartedReader.item(setup.pending.identifier) == nil)
    #expect(try setup.restartedReader.anchor().sequence == anchor.sequence)
    #expect(try setup.restartedReader.unclaimedUpload(identifier: setup.pending.identifier) != nil)
    #expect(setup.restarted.sleepPreventionActive == 0)
  }
}

struct ResumedSetup {
  let harness: Harness
  let restarted: Harness
  let record: AccountRecord
  let pending: PendingUpload
  let documents: StoredItem
  let staged: URL
  let restartedReader: ItemStoreReader
}

/// A store whose creation is still pending, then an engine restart with the SDK
/// reporting the same staged path as a resumed upload.
func makeResumedSetup(name: String, announceStart: Bool = true) async throws -> ResumedSetup {
  let harness = try makeHarness()
  let context = try await signInForUploads(harness)
  let pending = try await harness.engine.beginCreation(
    template: UUID().uuidString,
    parent: context.documents.identifier,
    name: name,
    kind: .file
  )
  let contents = Data("a file interrupted by a restart".utf8)
  let staged = try stageUpload(contents, for: pending.identifier, in: harness)
  let total = Int64(contents.count)
  _ = try ItemStoreWriter(url: harness.engine.storeURL(for: context.record.domainIdentifier))
    .beginUpload(
      identifier: pending.identifier,
      templateIdentifier: nil,
      parent: context.documents.identifier,
      name: name,
      kind: .file,
      stamp: try uploadStamp(staged),
      now: harness.clock.now
    )
  harness.server.startResumedUpload(
    path: staged,
    name: name,
    parent: context.documents.handle,
    total: total,
    transferred: 16,
    announce: announceStart
  )
  let restarted = try makeHarness(
    directory: harness.directory,
    domainIdentifier: harness.engine.domainIdentifier,
    options: HarnessOptions(
      server: harness.server,
      sessions: harness.sessions,
      manager: harness.manager
    )
  )
  try await restarted.engine.resume(context.record)
  return ResumedSetup(
    harness: harness,
    restarted: restarted,
    record: context.record,
    pending: pending,
    documents: context.documents,
    staged: staged,
    restartedReader: ItemStoreReader(
      url: restarted.engine.storeURL(for: context.record.domainIdentifier))
  )
}

func waitForResumedRun(
  _ harness: Harness,
  item: ItemIdentifier,
  timeout: TimeInterval = 3
) async -> Bool {
  let deadline = Date().addingTimeInterval(timeout)
  while Date() < deadline {
    let states = await harness.engine.uploadStates()
    if states.contains(where: { $0.item == item.hex && $0.running }) {
      return true
    }
    try? await Task.sleep(for: .milliseconds(10))
  }
  return false
}

private actor ResumedWaitCounter {
  private var count = 0

  func increment() {
    count += 1
  }

  var value: Int { count }
}
