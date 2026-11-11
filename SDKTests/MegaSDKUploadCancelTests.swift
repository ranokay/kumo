import Foundation
import KumoLogic
import Synchronization
import Testing

/// `cancelActiveUpload(at:)` waits for the SDK to report the transfer's finish.
/// These are the paths where that callback never comes: the client holds no
/// transfer at the path, the client is shut down, and the client shuts down
/// while the finish is awaited. None needs an Account or the network.
@Suite("SDK resumed upload cancel")
struct MegaSDKUploadCancelTests {
  @Test("a cancel the SDK has no transfer for ends the upload instead of waiting")
  func cancelWithNoTransferEndsTheUpload() async throws {
    let directory = try TemporaryDirectory()
    defer { directory.remove() }
    let mega = MegaSDKAdapter(cacheDirectory: try directory.makeCacheDirectory())
    let path = register(mega, in: directory)

    await finishes("the cancel waited for a finish the SDK never reports") {
      await mega.cancelActiveUpload(at: path)
    }

    #expect(mega.activeUploads().isEmpty, "the cancelled upload still counts as active")
    #expect(await endsCancelled(mega), "the engine was not told the upload ended cancelled")
  }

  @Test("a cancel after shutdown ends the upload instead of waiting")
  func cancelAfterShutdownEndsTheUpload() async throws {
    let directory = try TemporaryDirectory()
    defer { directory.remove() }
    let mega = MegaSDKAdapter(cacheDirectory: try directory.makeCacheDirectory())
    mega.shutdown()
    // Registered after the shutdown, so the cancel reaches a client whose
    // native object is gone.
    let path = register(mega, in: directory)

    await finishes("the cancel waited on a client that was shut down") {
      await mega.cancelActiveUpload(at: path)
    }

    #expect(mega.activeUploads().isEmpty)
    #expect(await endsCancelled(mega))
  }

  @Test("shutdown releases a cancel that waits for its finish")
  func shutdownReleasesAWaitingCancel() async throws {
    let directory = try TemporaryDirectory()
    defer { directory.remove() }
    let mega = MegaSDKAdapter(cacheDirectory: try directory.makeCacheDirectory())
    let path = register(mega, in: directory)

    let waiting = Task { await mega.waitForUploadFinish(path.path) }
    let deadline = Date().addingTimeInterval(5)
    while mega.uploadFinishWaiters.withLock({ $0[path.path]?.count ?? 0 }) == 0,
      Date() < deadline
    {
      try await Task.sleep(for: .milliseconds(5))
    }
    #expect(
      mega.uploadFinishWaiters.withLock { $0[path.path]?.count } == 1,
      "the cancel never started waiting")

    mega.shutdown()

    await finishes("shutdown left a cancel waiting for a finish") {
      await waiting.value
    }
    #expect(mega.activeUploads().isEmpty, "a shut-down client still reports an active upload")
  }

  /// Registers an upload the way the SDK's resumed-transfer callback does.
  private func register(_ mega: MegaSDKAdapter, in directory: TemporaryDirectory) -> URL {
    let path = directory.url.appendingPathComponent("0123456789abcdef")
    mega.resumedUploadStarted(
      path: path.path, name: "budget.csv", parent: MegaHandle(1), transferred: 0, total: 10)
    return path
  }

  /// Whether the adapter's resumption stream carries the upload's cancelled
  /// finish after its start.
  private func endsCancelled(_ mega: MegaSDKAdapter) async -> Bool {
    let found = Mutex(false)
    await finishes("the resumption stream never carried a finish") {
      for await event in mega.resumedUploads() {
        if case .finished(_, nil, true, .cancelled?) = event {
          found.withLock { $0 = true }
          return
        }
      }
    }
    return found.withLock { $0 }
  }

  /// Records `failure` when `body` has not returned within five seconds.
  private func finishes(
    _ failure: Comment,
    _ body: @escaping @Sendable () async -> Void
  ) async {
    let done = Mutex(false)
    Task {
      await body()
      done.withLock { $0 = true }
    }
    let deadline = Date().addingTimeInterval(5)
    while Date() < deadline {
      if done.withLock({ $0 }) { return }
      try? await Task.sleep(for: .milliseconds(5))
    }
    Issue.record(failure)
  }
}
