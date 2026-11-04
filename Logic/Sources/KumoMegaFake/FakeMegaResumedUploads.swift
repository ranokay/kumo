import Foundation
import KumoLogic

/// One upload the fake reports as resumed from its cache after a restart. It
/// has no per-transfer listener, exactly like the SDK's resumed uploads.
struct FakeResumedUpload {
  let name: String
  let parent: MegaHandle
  let total: Int64
  var transferred: Int64
  var joins = 0
  var waiters: [CheckedContinuation<Result<MegaNode, MegaError>, Never>] = []
}

extension FakeMegaServer {
  /// Reports an upload the SDK resumed at `path`. The staged file's name is the
  /// item identifier, and `transferred` is what the cache already holds.
  public func startResumedUpload(
    path: URL,
    name: String,
    parent: MegaHandle,
    total: Int64,
    transferred: Int64 = 0
  ) {
    state.withLock { state in
      state.resumedUploads[path.path] = FakeResumedUpload(
        name: name, parent: parent, total: total, transferred: transferred)
    }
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

  public func finishResumedUpload(path: URL, node: MegaNode) {
    let waiters = state.withLock {
      state -> [CheckedContinuation<Result<MegaNode, MegaError>, Never>] in
      guard let upload = state.resumedUploads.removeValue(forKey: path.path) else { return [] }
      return upload.waiters
    }
    emitUploadResumption(
      .finished(path: path, node: node, cancelled: false, failure: nil))
    for waiter in waiters {
      waiter.resume(returning: .success(node))
    }
  }

  public func cancelResumedUpload(path: URL) {
    let waiters = state.withLock {
      state -> [CheckedContinuation<Result<MegaNode, MegaError>, Never>] in
      guard let upload = state.resumedUploads.removeValue(forKey: path.path) else { return [] }
      return upload.waiters
    }
    emitUploadResumption(
      .finished(path: path, node: nil, cancelled: true, failure: .cancelled))
    for waiter in waiters {
      waiter.resume(returning: .failure(.cancelled))
    }
  }

  public func resumedUploadJoinCount(path: URL) -> Int {
    state.withLock { $0.resumedUploads[path.path]?.joins ?? 0 }
  }

  public func isResumedUploadActive(path: URL) -> Bool {
    state.withLock { $0.resumedUploads[path.path] != nil }
  }

  /// Waits for a resumed upload at `path` to finish. nil means none is active,
  /// so the caller starts a normal upload.
  func joinResumedUpload(
    path: URL,
    progress: @escaping @Sendable (MegaTransferProgress) -> Void
  ) async throws -> MegaNode? {
    let started = state.withLock { state -> FakeResumedUpload? in
      guard var upload = state.resumedUploads[path.path] else { return nil }
      upload.joins += 1
      state.resumedUploads[path.path] = upload
      return upload
    }
    guard let started else { return nil }
    progress(MegaTransferProgress(transferred: started.transferred, total: started.total))
    let result = await withCheckedContinuation {
      (continuation: CheckedContinuation<Result<MegaNode, MegaError>, Never>) in
      let waiting = state.withLock { state -> Bool in
        guard var upload = state.resumedUploads[path.path] else { return false }
        upload.waiters.append(continuation)
        state.resumedUploads[path.path] = upload
        return true
      }
      if !waiting {
        continuation.resume(returning: .failure(.cancelled))
      }
    }
    switch result {
    case .success(let node): return node
    case .failure(let error): throw error
    }
  }

  func emitUploadResumption(_ event: MegaUploadResumption) {
    let streams = state.withLock { Array($0.uploadResumptionStreams.values) }
    for stream in streams {
      stream.yield(event)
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
