import Foundation
import KumoLogic

/// One upload the fake reports as resumed from its cache after a restart. It
/// has no per-transfer listener, exactly like the SDK's resumed uploads.
struct FakeResumedUpload {
  let name: String
  let parent: MegaHandle
  let total: Int64
  var transferred: Int64
  let announced: Bool
}

extension FakeMegaServer {
  /// Reports an upload the SDK resumed at `path`. The staged file's name is the
  /// item identifier, and `transferred` is what the cache already holds.
  public func startResumedUpload(
    path: URL,
    name: String,
    parent: MegaHandle,
    total: Int64,
    transferred: Int64 = 0,
    announce: Bool = true
  ) {
    state.withLock { state in
      state.resumedUploads[path.path] = FakeResumedUpload(
        name: name, parent: parent, total: total, transferred: transferred,
        announced: announce)
    }
    guard announce else { return }
    emitUploadResumption(
      .started(
        MegaActiveUpload(
          path: path,
          name: name,
          parent: parent,
          transferred: transferred,
          total: total
        )
      )
    )
  }

  public func reportResumedUploadProgress(path: URL, transferred: Int64) {
    let total = state.withLock { state -> Int64? in
      guard var upload = state.resumedUploads[path.path] else { return nil }
      upload.transferred = transferred
      state.resumedUploads[path.path] = upload
      return upload.total
    }
    guard let total else { return }
    emitUploadResumption(.progress(path: path, transferred: transferred, total: total))
  }

  /// Reports a start that was held back, once a test has replaced the clone.
  public func announceResumedUpload(path: URL) {
    let info = state.withLock { state -> MegaActiveUpload? in
      guard let upload = state.resumedUploads[path.path] else { return nil }
      return MegaActiveUpload(
        path: path,
        name: upload.name,
        parent: upload.parent,
        transferred: upload.transferred,
        total: upload.total
      )
    }
    guard let info else { return }
    emitUploadResumption(.started(info))
  }

  public func finishResumedUpload(path: URL, node: MegaNode) {
    _ = state.withLock { $0.resumedUploads.removeValue(forKey: path.path) }
    emitUploadResumption(
      .finished(path: path, node: node, cancelled: false, failure: nil))
  }

  /// Holds the next cancelled transfer's `.finished` event until
  /// `releaseResumedCancelFinish`, after the transfer stopped being active as
  /// the SDK's asynchronous cancel does.
  public func holdNextResumedCancelFinish() {
    state.withLock { $0.resumeCancelHeld = true }
  }

  public func waitUntilResumedCancelFinishHeld(timeout: TimeInterval = 10) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if state.withLock({ $0.resumeCancelReached }) { return true }
      try? await Task.sleep(for: .milliseconds(10))
    }
    return false
  }

  public func releaseResumedCancelFinish() {
    let waiters = state.withLock { state -> [CheckedContinuation<Void, Never>] in
      state.resumeCancelHeld = false
      state.resumeCancelReached = false
      let waiters = state.resumeCancelWaiters
      state.resumeCancelWaiters.removeAll()
      return waiters
    }
    for waiter in waiters {
      waiter.resume()
    }
  }

  /// The SDK's cancel is asynchronous: the transfer stays active until its
  /// finish callback arrives, which the fake reports a moment later.
  public func cancelResumedUpload(path: URL) {
    Task {
      try? await Task.sleep(for: .milliseconds(50))
      let active = state.withLock { state -> Bool in
        state.resumedUploads.removeValue(forKey: path.path) != nil
      }
      guard active else { return }
      await waitForResumedCancelFinish()
      emitUploadResumption(
        .finished(path: path, node: nil, cancelled: true, failure: .cancelled))
    }
  }

  private func waitForResumedCancelFinish() async {
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
      let waiting = state.withLock { state -> Bool in
        guard state.resumeCancelHeld else { return false }
        state.resumeCancelReached = true
        state.resumeCancelWaiters.append(continuation)
        return true
      }
      if !waiting {
        continuation.resume()
      }
    }
  }

  public func isResumedUploadActive(path: URL) -> Bool {
    state.withLock { $0.resumedUploads[path.path] != nil }
  }

  func emitUploadResumption(_ event: MegaUploadResumption) {
    let streams = state.withLock { Array($0.uploadResumptionStreams.values) }
    for stream in streams {
      stream.yield(event)
    }
  }

  /// Active transfers the fake has already announced on its stream.
  public func announcedResumedUploads() -> [MegaActiveUpload] {
    state.withLock { state in
      state.resumedUploads.filter { $0.value.announced }.map { path, upload in
        MegaActiveUpload(
          path: URL(fileURLWithPath: path),
          name: upload.name,
          parent: upload.parent,
          transferred: upload.transferred,
          total: upload.total
        )
      }
    }
  }

  public func activeResumedUploads() -> [MegaActiveUpload] {
    state.withLock { state in
      state.resumedUploads.map { path, upload in
        MegaActiveUpload(
          path: URL(fileURLWithPath: path),
          name: upload.name,
          parent: upload.parent,
          transferred: upload.transferred,
          total: upload.total
        )
      }.sorted { $0.path.path < $1.path.path }
    }
  }

  public func setUploadSpeedLimit(_ bytesPerSecond: Int64) -> Bool {
    state.withLock { $0.uploadSpeedLimit = bytesPerSecond }
    return true
  }

  public func uploadSpeedLimit() -> Int64 {
    state.withLock { $0.uploadSpeedLimit }
  }
}
