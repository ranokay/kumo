import Foundation
import KumoLogic
import KumoMega

/// The writes the test CLI and the contract suite use as a second writer.
extension MegaSDKAdapter {
  public func uploadFile(
    at url: URL,
    named name: String,
    in parent: MegaHandle,
    as token: MegaUploadToken,
    progress: @escaping @Sendable (MegaTransferProgress) -> Void
  ) async throws -> MegaNode {
    // Whether to join a resumed transfer is the engine's decision: it compares
    // the durable stamp of the bytes the transfer holds with this call's clone.
    try await startUpload(
      at: url, named: name, in: parent, as: token, progress: progress)
  }

  private func startUpload(
    at url: URL,
    named name: String,
    in parent: MegaHandle,
    as token: MegaUploadToken,
    progress: @escaping @Sendable (MegaTransferProgress) -> Void
  ) async throws -> MegaNode {
    try await withCheckedThrowingContinuation {
      (continuation: CheckedContinuation<MegaNode, Error>) in
      client.uploadFile(
        atPath: url.path,
        name: name,
        parent: parent.rawValue,
        cancelToken: token.rawValue,
        progress: { transferred, total in
          progress(MegaTransferProgress(transferred: transferred, total: total))
        },
        completion: { node, failure in
          if let failure {
            if failure.code == MegaAPIError.exists {
              continuation.resume(throwing: MegaError.alreadyExists(name))
            } else {
              continuation.resume(throwing: Self.generalError(failure, node: parent))
            }
            return
          }
          guard let node else {
            continuation.resume(throwing: MegaError.nodeNotFound(parent))
            return
          }
          continuation.resume(returning: Self.node(node))
        }
      )
    }
  }

  func resumedUploadStarted(
    path: String,
    name: String,
    parent: MegaHandle,
    transferred: Int64,
    total: Int64
  ) {
    let url = URL(fileURLWithPath: path)
    let info = MegaActiveUpload(
      path: url,
      name: name,
      parent: parent,
      transferred: transferred,
      total: total
    )
    uploadActivity.withLock { activity in
      activity[path] = UploadActivity(info: info)
    }
    uploadResumptionContinuation.yield(.started(info))
  }

  func resumedUploadProgress(path: String, transferred: Int64, total: Int64) {
    let url = URL(fileURLWithPath: path)
    uploadActivity.withLock { activity in
      guard let current = activity[path] else { return }
      activity[path] = UploadActivity(
        info: MegaActiveUpload(
          path: current.info.path,
          name: current.info.name,
          parent: current.info.parent,
          transferred: transferred,
          total: total
        ))
    }
    uploadResumptionContinuation.yield(
      .progress(path: url, transferred: transferred, total: total))
  }

  func resumedUploadFinished(
    path: String,
    node: MegaHandle,
    total _: Int64,
    cancelled: Bool,
    failure: KumoMegaFailure?
  ) {
    let url = URL(fileURLWithPath: path)
    let finished = uploadActivity.withLock { activity -> UploadActivity? in
      activity.removeValue(forKey: path)
    }
    guard finished != nil else { return }
    let waiters = uploadFinishWaiters.withLock {
      $0.removeValue(forKey: path) ?? []
    }
    let error: MegaError? =
      cancelled ? .cancelled : failure.map { Self.generalError($0) }
    if let error {
      for waiter in waiters { waiter.resume() }
      uploadResumptionContinuation.yield(
        .finished(path: url, node: nil, cancelled: cancelled, failure: error))
      return
    }
    guard node != MegaHandle(MegaSDKAdapter.megaInvalidHandle) else {
      for waiter in waiters { waiter.resume() }
      uploadResumptionContinuation.yield(
        .finished(path: url, node: nil, cancelled: false, failure: .nodeNotFound(node)))
      return
    }
    let continuation = uploadResumptionContinuation
    client.node(withHandle: node.rawValue) { value, failure in
      for waiter in waiters { waiter.resume() }
      let mapped = value.map(Self.node)
      if let failure {
        continuation.yield(
          .finished(
            path: url, node: nil, cancelled: false,
            failure: Self.generalError(failure)))
        return
      }
      guard let mapped else {
        continuation.yield(
          .finished(path: url, node: nil, cancelled: false, failure: .nodeNotFound(node)))
        return
      }
      continuation.yield(.finished(path: url, node: mapped, cancelled: false, failure: nil))
    }
  }

  public func resumedUploads() -> AsyncStream<MegaUploadResumption> {
    uploadResumptions
  }

  public func activeUploads() -> [MegaActiveUpload] {
    uploadActivity.withLock { $0.values.map(\.info) }
  }

  /// Stops the SDK transfer at `path` and returns once its finish has arrived,
  /// so a new run cannot start while the old transfer still occupies the path.
  ///
  /// The wait resumes on three paths: the transfer's finish callback, no cancel
  /// having been sent because the client is shut down or holds no transfer at
  /// the path, and `shutdown` while the finish is awaited.
  public func cancelActiveUpload(at path: URL) async {
    let key = path.path
    let sent = uploadActivity.withLock { activity -> Bool? in
      guard activity[key] != nil else { return nil }
      return client.cancelActiveUpload(atPath: key)
    }
    guard let sent else { return }
    guard sent else {
      // No transfer will report a finish, so this ends the upload the way a
      // cancelled transfer's callback would.
      resumedUploadFinished(
        path: key,
        node: MegaHandle(MegaSDKAdapter.megaInvalidHandle),
        total: 0,
        cancelled: true,
        failure: nil
      )
      return
    }
    await waitForUploadFinish(key)
  }

  /// Parks until the upload at `key` reports its finish. Returns at once when
  /// the finish already arrived.
  func waitForUploadFinish(_ key: String) async {
    await withCheckedContinuation { continuation in
      let waiting = uploadActivity.withLock { activity in
        guard activity[key] != nil else { return false }
        uploadFinishWaiters.withLock { $0[key, default: []].append(continuation) }
        return true
      }
      if !waiting {
        continuation.resume()
      }
    }
  }

  public func setUploadSpeedLimit(_ bytesPerSecond: Int64) -> Bool {
    let accepted = client.setUploadSpeedLimit(bytesPerSecond)
    #if KUMO_DEBUG
      uploadThrottle?.cancel()
      uploadThrottle = nil
      client.setUploadsPaused(false)
      guard bytesPerSecond > 0 else { return accepted }
      // The SDK's speed limit is the first choice; this duty cycle bounds the
      // average when a native transfer ignores it. Ten seconds is well inside
      // Kumo's 30-second stall rule.
      let duty = min(max(Double(bytesPerSecond) / 10_000_000, 0.05), 1)
      let client = self.client
      uploadThrottle = Task {
        while !Task.isCancelled {
          client.setUploadsPaused(false)
          try? await Task.sleep(for: .seconds(10 * duty))
          client.setUploadsPaused(true)
          try? await Task.sleep(for: .seconds(10 * (1 - duty)))
        }
        client.setUploadsPaused(false)
      }
    #endif
    return accepted
  }

  public func setDownloadSpeedLimit(_ bytesPerSecond: Int64) -> Bool {
    client.setDownloadSpeedLimit(bytesPerSecond)
  }

  public func shutdown() {
    #if KUMO_DEBUG
      uploadThrottle?.cancel()
      uploadThrottle = nil
    #endif
    client.shutdown()
    // The client has joined its thread, so no transfer runs in this process
    // or reports a finish after this. A cancel still waiting for one returns
    // now, and one that arrives later finds no upload to wait on. The SDK's
    // cache keeps the transfers for the next start.
    let waiters = uploadActivity.withLock { activity -> [CheckedContinuation<Void, Never>] in
      activity.removeAll()
      return uploadFinishWaiters.withLock { waiting in
        defer { waiting.removeAll() }
        return waiting.values.flatMap { $0 }
      }
    }
    for waiter in waiters {
      waiter.resume()
    }
  }

  // The protocol's cancel is async; the SDK call is synchronous.
  // swiftlint:disable:next async_without_await
  public func cancelUpload(as token: MegaUploadToken) async {
    client.cancelUpload(withToken: token.rawValue)
  }

  /// Every Version of a file, current first. MEGA's Version chain lives in the
  /// node's children, and `getChildren` does not expose it.
  public func versions(of handle: MegaHandle) async throws -> [MegaNode] {
    try await withCheckedThrowingContinuation {
      (continuation: CheckedContinuation<[MegaNode], Error>) in
      client.versionsOfNode(withHandle: handle.rawValue) { versions, failure in
        if let failure {
          continuation.resume(throwing: Self.generalError(failure, node: handle))
          return
        }
        continuation.resume(returning: (versions ?? []).map(Self.node))
      }
    }
  }

  public func copy(
    _ handle: MegaHandle,
    to parent: MegaHandle,
    as name: String
  ) async throws -> MegaNode {
    try await withCheckedThrowingContinuation {
      (continuation: CheckedContinuation<MegaNode, Error>) in
      client.copyNode(withHandle: handle.rawValue, parent: parent.rawValue, name: name) {
        node, failure in
        if let failure {
          continuation.resume(throwing: Self.generalError(failure, node: handle))
          return
        }
        guard let node else {
          continuation.resume(throwing: MegaError.nodeNotFound(parent))
          return
        }
        continuation.resume(returning: Self.node(node))
      }
    }
  }

  // The SDK fingerprints the file synchronously.
  // swiftlint:disable:next async_without_await
  public func fingerprint(of url: URL) async throws -> String {
    guard let value = client.fingerprintOfFile(atPath: url.path) else {
      throw MegaError.mega(code: -2, message: "MEGA could not fingerprint the file")
    }
    return value
  }

  public func rename(_ handle: MegaHandle, to name: String) async throws -> MegaNode {
    try await withCheckedThrowingContinuation {
      (continuation: CheckedContinuation<MegaNode, Error>) in
      client.renameNode(withHandle: handle.rawValue, name: name) { node, failure in
        if let failure {
          continuation.resume(throwing: Self.generalError(failure, node: handle))
          return
        }
        guard let node else {
          continuation.resume(throwing: MegaError.nodeNotFound(handle))
          return
        }
        continuation.resume(returning: Self.node(node))
      }
    }
  }

  public func move(_ handle: MegaHandle, to parent: MegaHandle) async throws -> MegaNode {
    try await withCheckedThrowingContinuation {
      (continuation: CheckedContinuation<MegaNode, Error>) in
      client.moveNode(withHandle: handle.rawValue, parent: parent.rawValue) {
        node, failure in
        if let failure {
          continuation.resume(throwing: Self.generalError(failure, node: handle))
          return
        }
        guard let node else {
          continuation.resume(throwing: MegaError.nodeNotFound(handle))
          return
        }
        continuation.resume(returning: Self.node(node))
      }
    }
  }

  public func observeNodeEvents(
    _ handler: @escaping @Sendable (MegaNodeEvent) -> Void
  ) {
    client.setNodeEventHandler { kind, nodes in
      switch kind {
      case .changes:
        guard let nodes else { return }
        handler(
          .changes(
            MegaNodeChangeBatch(
              changes: nodes.map { node in
                MegaNodeChange(node: Self.node(node), isRemoved: node.removed)
              }
            )
          )
        )
      case .reloading:
        handler(.reloading)
      case .batchEnded:
        handler(.batchEnded)
      @unknown default:
        return
      }
    }
  }

  public func catchup() async throws {
    try await awaitRequest { finish in
      client.catchup(completion: finish)
    }
  }

  public func reload() async throws {
    try await awaitRequest { finish in
      client.reload(completion: finish)
    }
  }

  /// Awaits an SDK request whose only result is a failure. `catchup` and
  /// `reload` share that shape.
  private func awaitRequest(
    _ start: (@escaping @Sendable (KumoMegaFailure?) -> Void) -> Void
  ) async throws {
    try await withCheckedThrowingContinuation {
      (continuation: CheckedContinuation<Void, Error>) in
      start { failure in
        if let failure {
          continuation.resume(throwing: Self.generalError(failure))
        } else {
          continuation.resume()
        }
      }
    }
  }
}
