import Foundation
import KumoMegaFake
import Testing

@testable import KumoLogic

/// ADR-0012's ten-second rule for a change without content: MEGA hasn't
/// answered, the call fails, and the request carries on (MOVE-4).
@Suite("Account edit timeouts")
struct AccountEditTimeoutTests {
  @Test("MOVE-4: a rename MEGA hasn't answered in ten seconds fails its call and carries on")
  func aRenameTimesOut() async throws {
    try await expectTimeout(kind: .rename) { harness, budget in
      _ = try await harness.engine.changeItem(
        item: budget.identifier,
        name: "invoice.csv",
        destination: .parent(budget.parent)
      )
    } verify: { _, context, budget in
      let row = try #require(
        await waitForRow(context.reader, budget.identifier) {
          $0.name == "invoice.csv"
        })
      #expect(row.handle == budget.handle)
    }
  }

  @Test("MOVE-4: a move MEGA hasn't answered in ten seconds fails its call and carries on")
  func aMoveTimesOut() async throws {
    try await expectTimeout(kind: .move) { harness, budget in
      let reports = try #require(
        try ItemStoreReader(url: harness.engine.storeURL(for: harness.engine.domainIdentifier))
          .item(at: ["Documents", "Reports"]))
      _ = try await harness.engine.changeItem(
        item: budget.identifier,
        name: budget.name,
        destination: .parent(reports.identifier)
      )
    } verify: { _, context, budget in
      let reports = try #require(try context.reader.item(at: ["Documents", "Reports"]))
      let row = try #require(
        await waitForRow(context.reader, budget.identifier) {
          $0.parent == reports.identifier
        })
      #expect(row.handle == budget.handle)
    }
  }

  @Test("MOVE-4: a trash MEGA hasn't answered in ten seconds fails its call and carries on")
  func aTrashTimesOut() async throws {
    try await expectTimeout(kind: .move) { harness, budget in
      try await harness.engine.deleteItem(item: budget.identifier, recursive: false)
    } verify: { _, context, budget in
      let row = try #require(
        await waitForRow(context.reader, budget.identifier) {
          $0.inTrash
        })
      #expect(row.handle == budget.handle)
    }
  }

  @Test("MOVE-4: a bin-delete MEGA hasn't answered in ten seconds fails its call and carries on")
  func aBinDeleteTimesOut() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let budget = try #require(try context.reader.item(at: ["Documents", "budget.csv"]))
    try await harness.engine.deleteItem(item: budget.identifier, recursive: false)
    harness.server.edits.holdRemove(named: budget.name)

    let first = Task {
      try await harness.engine.deleteItem(item: budget.identifier, recursive: false)
    }
    #expect(await harness.server.edits.waitUntilHeld(.remove, named: budget.name))
    try await advance(harness.clock, pastTimerOf: AccountUploads.contentlessTimeout)
    var error: (any Error)?
    do { try await first.value } catch let failure { error = failure }
    #expect(error as? UploadFailure == .serverUnreachable)
    #expect(try context.reader.item(budget.identifier) != nil, "the timed-out delete wrote a row")

    harness.server.edits.releaseAll()
    #expect(await waitForDeletion(context.reader, budget.identifier) == true)
  }

  @Test("MOVE-4: a retried outside-Trash delete does not become a permanent delete")
  func aRetriedTrashDeleteDoesNotEscalate() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let budget = try #require(try context.reader.item(at: ["Documents", "budget.csv"]))
    let version = SocketItemVersion(
      content: ItemPresentation.present(budget).contentVersion,
      metadata: ItemPresentation.present(budget).metadataVersion)
    harness.server.edits.holdMove(named: budget.name)

    let first = Task {
      try await harness.engine.deleteItem(
        item: budget.identifier, recursive: false, version: version)
    }
    #expect(await harness.server.edits.waitUntilHeld(.move, named: budget.name))
    try await advance(harness.clock, pastTimerOf: AccountUploads.contentlessTimeout)
    var error: (any Error)?
    do { try await first.value } catch let failure { error = failure }
    #expect(error as? UploadFailure == .serverUnreachable)

    harness.server.edits.releaseAll()
    #expect(
      try await waitForRow(context.reader, budget.identifier) { $0.inTrash } != nil,
      "the timed-out delete did not reach the Trash")
    // The system retries the same delete with the version Finder deleted. The
    // item is now in the Trash, so that version is stale; the retry must not
    // turn the completed move into a permanent removal.
    try await harness.engine.deleteItem(
      item: budget.identifier, recursive: false, version: version)
    #expect(try context.reader.item(budget.identifier)?.inTrash == true)
    #expect(harness.server.edits.requestCount(.remove, named: budget.name) == 0)
  }

  @Test("MOVE-4: a retried bin delete joins the remove already in flight")
  func aRetriedBinDeleteJoins() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let budget = try #require(try context.reader.item(at: ["Documents", "budget.csv"]))
    try await harness.engine.deleteItem(item: budget.identifier, recursive: false)
    harness.server.edits.holdRemove(named: budget.name)

    let first = Task {
      try await harness.engine.deleteItem(item: budget.identifier, recursive: false)
    }
    #expect(await harness.server.edits.waitUntilHeld(.remove, named: budget.name))
    let second = Task {
      try await harness.engine.deleteItem(item: budget.identifier, recursive: false)
    }
    // The retry needs this long to attach to the running request. The count
    // was already 1, so the check is that the retry sent no second one.
    try await Task.sleep(for: .milliseconds(20))
    #expect(harness.server.edits.requestCount(.remove, named: budget.name) == 1)

    harness.server.edits.releaseAll()
    try await first.value
    try await second.value
    #expect(await waitForDeletion(context.reader, budget.identifier) == true)
    #expect(harness.server.edits.requestCount(.remove, named: budget.name) == 1)
  }

  @Test("MOVE-4: a rename waits for a permanent delete in flight")
  func aRenameWaitsForDelete() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let budget = try #require(try context.reader.item(at: ["Documents", "budget.csv"]))
    try await harness.engine.deleteItem(item: budget.identifier, recursive: false)
    harness.server.edits.holdRemove(named: budget.name)

    let delete = Task {
      try await harness.engine.deleteItem(item: budget.identifier, recursive: false)
    }
    #expect(await harness.server.edits.waitUntilHeld(.remove, named: budget.name))
    let rename = Task {
      try await harness.engine.changeItem(
        item: budget.identifier,
        name: "renamed.csv",
        destination: .parent(budget.parent)
      )
    }
    try await Task.sleep(for: .milliseconds(20))
    #expect(harness.server.edits.requestCount(.rename, named: budget.name) == 0)

    harness.server.edits.releaseAll()
    try await delete.value
    var error: (any Error)?
    do { _ = try await rename.value } catch let failure { error = failure }
    // The delete won: the rename has nothing left to change (CONF-7).
    #expect(error as? UploadFailure == .noSuchItem)
    #expect(try context.reader.item(budget.identifier) == nil)
    #expect(harness.server.edits.requestCount(.rename, named: budget.name) == 0)
  }

  @Test(
    "MOVE-4: a rename queued behind a held rename fails at ten seconds and the two stay in order")
  func aQueuedRenameTimesOut() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let budget = try #require(try context.reader.item(at: ["Documents", "budget.csv"]))
    harness.server.edits.holdRename(named: budget.name)

    let first = Task {
      try await harness.engine.changeItem(
        item: budget.identifier,
        name: "first.txt",
        destination: .parent(budget.parent)
      )
    }
    #expect(await harness.server.edits.waitUntilHeld(.rename, named: budget.name))

    // The second change queues behind the held one; its own ten seconds start
    // when its call arrives, not when MEGA answers the first.
    let second = Task {
      try await harness.engine.changeItem(
        item: budget.identifier,
        name: "second.txt",
        destination: .parent(budget.parent)
      )
    }
    #expect(
      await waitForQueuedChange(harness.engine, budget.identifier),
      "the second rename never queued behind the held one")
    #expect(harness.server.edits.requestCount(.rename, named: budget.name) == 1)
    try await waitForTimer(
      harness.clock, of: AccountUploads.contentlessTimeout, count: 2,
      "the two calls never started their ten seconds")
    harness.clock.advance(by: AccountUploads.contentlessTimeout)

    var firstError: (any Error)?
    do { _ = try await first.value } catch let failure { firstError = failure }
    #expect(firstError as? UploadFailure == .serverUnreachable)
    var secondError: (any Error)?
    do { _ = try await second.value } catch let failure { secondError = failure }
    #expect(secondError as? UploadFailure == .serverUnreachable)
    #expect(
      harness.server.edits.requestCount(.rename, named: budget.name) == 1,
      "the queued rename asked MEGA before the held one finished")

    // Both requests carry on: the held rename lands first, then the queued one.
    harness.server.edits.releaseAll()
    let row = try #require(
      await waitForRow(context.reader, budget.identifier) { $0.name == "second.txt" })
    #expect(row.identifier == budget.identifier)
    #expect(row.handle == budget.handle)
    #expect(harness.server.edits.requestCount(.rename, named: "first.txt") == 1)
  }

  /// Holds the fake's answer for the budget file, shows the call fails after
  /// ten seconds of the injected clock, releases MEGA, and checks the request
  /// carried on to the store.
  private func expectTimeout(
    kind: FakeEditControl.Kind,
    _ call: @escaping @Sendable (Harness, StoredItem) async throws -> Void,
    verify: @escaping @Sendable (Harness, UploadTestContext, StoredItem) async throws -> Void
  ) async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let budget = try #require(try context.reader.item(at: ["Documents", "budget.csv"]))
    switch kind {
    case .rename: harness.server.edits.holdRename(named: budget.name)
    case .move: harness.server.edits.holdMove(named: budget.name)
    case .remove: harness.server.edits.holdRemove(named: budget.name)
    }

    let task = Task { try await call(harness, budget) }
    #expect(await harness.server.edits.waitUntilHeld(kind, named: budget.name))
    try await advance(harness.clock, pastTimerOf: AccountUploads.contentlessTimeout)
    var error: (any Error)?
    do { try await task.value } catch let failure { error = failure }
    #expect(error as? UploadFailure == .serverUnreachable)

    harness.server.edits.releaseAll()
    try await verify(harness, context, budget)
  }

  /// Waits until a change is parked behind the held one, so the timeout test
  /// advances the clock only after the second call's timer exists.
  private func waitForQueuedChange(
    _ engine: AccountEngine,
    _ identifier: ItemIdentifier,
    timeout: TimeInterval = 2
  ) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if await engine.edits.queuedChangeCount(for: identifier) > 0 {
        return true
      }
      try? await Task.sleep(for: .milliseconds(5))
    }
    return false
  }

  private func waitForRow(
    _ reader: ItemStoreReader,
    _ identifier: ItemIdentifier,
    timeout: TimeInterval = 2,
    where predicate: (StoredItem) -> Bool
  ) async throws -> StoredItem? {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if let row = try reader.item(identifier), predicate(row) {
        return row
      }
      try? await Task.sleep(for: .milliseconds(5))
    }
    return nil
  }

  private func waitForDeletion(
    _ reader: ItemStoreReader,
    _ identifier: ItemIdentifier,
    timeout: TimeInterval = 2
  ) async -> Bool? {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      do {
        if try reader.item(identifier) == nil {
          return true
        }
      } catch {
        // A failed read is not a deletion; keep waiting.
      }
      try? await Task.sleep(for: .milliseconds(5))
    }
    return nil
  }
}
