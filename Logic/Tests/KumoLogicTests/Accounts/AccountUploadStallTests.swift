import Foundation
import KumoMegaFake
import Synchronization
import Testing

@testable import KumoLogic

/// UPLOAD-14: an upload that makes no progress for 30 seconds fails its call
/// while the SDK carries on, a repeated byte count does not reset the clock,
/// and the retry attaches to the running upload and applies its rename.
@Suite("Account upload stall")
struct AccountUploadStallTests {
  @Test("UPLOAD-14: a 30-second stall fails the call, and the retry joins and renames")
  // swiftlint:disable:next function_body_length
  func aStallFailsAndTheRetryRenames() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let reader = context.reader
    let documents = context.documents
    let pending = try await harness.engine.beginCreation(
      template: UUID().uuidString,
      parent: documents.identifier,
      name: "before.txt",
      kind: .file
    )
    let contents = Data(repeating: 0x41, count: 64)
    let staged = try stageUpload(contents, for: pending.identifier, in: harness)
    let originalDate = try #require(
      FileManager.default.attributesOfItem(atPath: staged.path)[.modificationDate] as? Date)
    harness.server.uploads.holdNextUpload()

    let first = Task {
      try await harness.engine.upload(
        item: pending.identifier,
        template: nil,
        parent: documents.identifier,
        name: "before.txt",
        kind: .file,
        stagedPath: staged
      )
    }
    #expect(await harness.server.uploads.waitUntilUploadHeld())
    #expect(harness.sleepPreventionActive == 1)

    harness.clock.advance(by: 20)
    harness.server.uploads.reportProgress(named: "before.txt", transferred: 20, total: 64)
    try await Task.sleep(for: .milliseconds(20))
    // Let the watcher wake and schedule its next check from the new progress.
    harness.clock.advance(by: 10)
    try await Task.sleep(for: .milliseconds(20))
    // The same byte count is not progress and must not reset the 30 seconds.
    harness.server.uploads.reportProgress(named: "before.txt", transferred: 20, total: 64)
    try await Task.sleep(for: .milliseconds(20))
    harness.clock.advance(by: 20)
    try await Task.sleep(for: .milliseconds(20))

    let failed = ResultFlag()
    Task {
      do { _ = try await first.value } catch { failed.fail(error) }
    }
    #expect(await poll { failed.isFailed }, "the stalled call did not fail")
    #expect(failed.error as? UploadFailure == .serverUnreachable)
    #expect(harness.sleepPreventionActive == 1, "the transfer stopped with its call")
    #expect(harness.server.uploads.cancelledUploads == 0)
    #expect(try reader.item(pending.identifier) == nil, "the timed-out call wrote a row")

    // The system's retry re-clones the same content. The APFS clone keeps the
    // source's date, so the size and date identify it as the same save even
    // though the inode changed.
    try replaceClone(contents, at: staged, modified: originalDate)
    let retry = Task {
      try await harness.engine.upload(
        item: pending.identifier,
        template: nil,
        parent: documents.identifier,
        name: "after.txt",
        kind: .file,
        stagedPath: staged
      )
    }
    try await Task.sleep(for: .milliseconds(100))
    #expect(
      harness.server.uploads.uploadRequests(named: "after.txt") == 0,
      "the retry started a second SDK upload")
    #expect(harness.server.uploads.uploadRequests(named: "before.txt") == 1)

    harness.server.uploads.releaseUploads()
    let row = try await retry.value
    #expect(row.identifier == pending.identifier)
    #expect(row.name == "after.txt")
    #expect(harness.server.uploads.uploadRequests(named: "after.txt") == 0)
    #expect(harness.server.uploads.cancelledUploads == 0)
    #expect(try reader.item(pending.identifier)?.name == "after.txt")
    #expect(harness.sleepPreventionActive == 0)

    let client = try await uploadSecondClient(harness)
    let children = try await client.children(of: documents.handle)
    let node = try #require(children.first { $0.handle == row.handle })
    #expect(node.name == "after.txt")
    #expect(node.size == Int64(contents.count))
    try? await client.logout()
  }

  @Test("UPLOAD-14: a same-size save 1 ms newer supersedes the running upload")
  // swiftlint:disable:next function_body_length
  func aSameSizeNewerSaveSupersedes() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let pending = try await harness.engine.beginCreation(
      template: UUID().uuidString,
      parent: context.documents.identifier,
      name: "same-size.txt",
      kind: .file
    )
    let contents = Data(repeating: 0x41, count: 64)
    let staged = try stageUpload(contents, for: pending.identifier, in: harness)
    let originalDate = try #require(
      FileManager.default.attributesOfItem(atPath: staged.path)[.modificationDate] as? Date)
    harness.server.uploads.holdNextUpload()

    let first = Task {
      try await harness.engine.upload(
        item: pending.identifier,
        template: nil,
        parent: context.documents.identifier,
        name: "same-size.txt",
        kind: .file,
        stagedPath: staged
      )
    }
    #expect(await harness.server.uploads.waitUntilUploadHeld())

    let newer = Data(repeating: 0x42, count: 64)
    try newer.write(to: staged)
    try FileManager.default.setAttributes(
      [.modificationDate: originalDate.addingTimeInterval(0.001)],
      ofItemAtPath: staged.path)
    let second = Task {
      try await harness.engine.upload(
        item: pending.identifier,
        template: nil,
        parent: context.documents.identifier,
        name: "same-size.txt",
        kind: .file,
        stagedPath: staged
      )
    }
    try await Task.sleep(for: .milliseconds(100))
    #expect(harness.server.uploads.cancelledUploads == 1, "the older transfer was not stopped")
    harness.server.uploads.releaseUploads()
    _ = try? await first.value
    let row = try await second.value
    #expect(row.size == Int64(newer.count))
    #expect(harness.server.uploads.uploadRequests(named: "same-size.txt") == 2)
    let client = try await uploadSecondClient(harness)
    let children = try await client.children(of: context.documents.handle)
    #expect(children.contains { $0.handle == row.handle && $0.size == Int64(newer.count) })
    try? await client.logout()
  }

  @Test("UPLOAD-17: two Accounts share one sleep assertion")
  // swiftlint:disable:next function_body_length
  func twoAccountsShareTheSleepAssertion() async throws {
    let sleep = RecordingUploadSleepPrevention()
    let first = try makeHarness(options: HarnessOptions(sleepPrevention: sleep))
    let second = try makeHarness(options: HarnessOptions(sleepPrevention: sleep))
    defer {
      try? FileManager.default.removeItem(at: first.directory)
      try? FileManager.default.removeItem(at: second.directory)
    }
    let firstContext = try await signInForUploads(first)
    let secondContext = try await signInForUploads(second)
    let firstPending = try await first.engine.beginCreation(
      template: UUID().uuidString,
      parent: firstContext.documents.identifier,
      name: "a.txt",
      kind: .file
    )
    let secondPending = try await second.engine.beginCreation(
      template: UUID().uuidString,
      parent: secondContext.documents.identifier,
      name: "b.txt",
      kind: .file
    )
    let stagedFirst = try stageUpload(
      Data("first".utf8), for: firstPending.identifier, in: first)
    let stagedSecond = try stageUpload(
      Data("second".utf8), for: secondPending.identifier, in: second)
    first.server.uploads.holdNextUpload()
    second.server.uploads.holdNextUpload()
    let firstUpload = Task {
      try await first.engine.upload(
        item: firstPending.identifier,
        template: nil,
        parent: firstContext.documents.identifier,
        name: "a.txt",
        kind: .file,
        stagedPath: stagedFirst
      )
    }
    let secondUpload = Task {
      try await second.engine.upload(
        item: secondPending.identifier,
        template: nil,
        parent: secondContext.documents.identifier,
        name: "b.txt",
        kind: .file,
        stagedPath: stagedSecond
      )
    }
    #expect(await first.server.uploads.waitUntilUploadHeld())
    #expect(await second.server.uploads.waitUntilUploadHeld())
    #expect(sleep.activeCount == 2)
    first.server.uploads.releaseUploads()
    _ = try? await firstUpload.value
    #expect(sleep.activeCount == 1, "one Account finishing released the other's assertion")
    second.server.uploads.releaseUploads()
    _ = try? await secondUpload.value
    #expect(sleep.activeCount == 0)
  }
}

private func replaceClone(_ contents: Data, at url: URL, modified: Date) throws {
  try contents.write(to: url)
  try FileManager.default.setAttributes(
    [.modificationDate: modified], ofItemAtPath: url.path)
}

/// A test's view of a call that either failed or is still running.
final class ResultFlag: @unchecked Sendable {
  private let state = Mutex<(failed: Bool, error: (any Error)?)>((false, nil))

  var isFailed: Bool { state.withLock { $0.failed } }
  var error: (any Error)? { state.withLock { $0.error } }

  func fail(_ error: any Error) {
    state.withLock { $0 = (true, error) }
  }
}

func poll(
  timeout: TimeInterval = 3,
  _ condition: () -> Bool
) async -> Bool {
  let deadline = Date().addingTimeInterval(timeout)
  while Date() < deadline {
    if condition() { return true }
    try? await Task.sleep(for: .milliseconds(10))
  }
  return condition()
}
