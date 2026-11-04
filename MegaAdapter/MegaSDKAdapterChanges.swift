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
    if let info = uploadActivity.withLock({ $0[url.path]?.info }) {
      return try await joinActiveUpload(info, progress: progress)
    }
    return try await startUpload(at: url, named: name, in: parent, as: token, progress: progress)
  }

  /// A retry that reaches the app before the SDK's resumed transfer did still
  /// joins that transfer instead of uploading the same bytes again.
  private func joinActiveUpload(
    _ info: MegaActiveUpload,
    progress: @escaping @Sendable (MegaTransferProgress) -> Void
  ) async throws -> MegaNode {
    let join = UUID()
    progress(MegaTransferProgress(transferred: info.transferred, total: info.total))
    return try await withCheckedThrowingContinuation { continuation in
      let joined = uploadActivity.withLock { activity -> Bool in
        guard var current = activity[info.path.path] else { return false }
        current.joins[join] = UploadJoin(progress: progress, continuation: continuation)
        activity[info.path.path] = current
        return true
      }
      if !joined {
        continuation.resume(throwing: MegaError.cancelled)
      }
    }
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
    let joined = uploadActivity.withLock { activity -> Bool in
      if var current = activity[path] {
        current.info = info
        activity[path] = current
        return !current.joins.isEmpty
      }
      activity[path] = UploadActivity(info: info)
      return false
    }
    if !joined {
      uploadResumptionContinuation.yield(.started(info))
    }
  }

  func resumedUploadProgress(path: String, transferred: Int64, total: Int64) {
    let url = URL(fileURLWithPath: path)
    let joins = uploadActivity.withLock { activity in
      guard var current = activity[path] else { return [UploadJoin]() }
      current.info = MegaActiveUpload(
        path: current.info.path,
        name: current.info.name,
        parent: current.info.parent,
        transferred: transferred,
        total: total
      )
      activity[path] = current
      return Array(current.joins.values)
    }
    for join in joins {
      join.progress(MegaTransferProgress(transferred: transferred, total: total))
    }
    uploadResumptionContinuation.yield(
      .progress(path: url, transferred: transferred, total: total))
  }

  func resumedUploadFinished(
    path: String,
    node: MegaHandle,
    total: Int64,
    cancelled: Bool,
    failure: KumoMegaFailure?
  ) {
    let url = URL(fileURLWithPath: path)
    let finished = uploadActivity.withLock { activity -> UploadActivity? in
      activity.removeValue(forKey: path)
    }
    guard let finished else { return }
    let error: MegaError? =
      cancelled ? .cancelled : failure.map { Self.generalError($0) }
    if let error {
      for join in finished.joins.values {
        join.continuation.resume(throwing: error)
      }
      uploadResumptionContinuation.yield(
        .finished(path: url, node: nil, cancelled: cancelled, failure: error))
      return
    }
    guard node != MegaHandle(MegaSDKAdapter.megaInvalidHandle) else {
      for join in finished.joins.values {
        join.continuation.resume(throwing: MegaError.nodeNotFound(node))
      }
      uploadResumptionContinuation.yield(
        .finished(path: url, node: nil, cancelled: false, failure: .nodeNotFound(node)))
      return
    }
    let continuation = uploadResumptionContinuation
    client.node(withHandle: node.rawValue) { value, failure in
      let mapped = value.map(Self.node)
      if let failure {
        let error = Self.generalError(failure)
        for join in finished.joins.values {
          join.continuation.resume(throwing: error)
        }
        continuation.yield(
          .finished(path: url, node: nil, cancelled: false, failure: error))
        return
      }
      guard let mapped else {
        for join in finished.joins.values {
          join.continuation.resume(throwing: MegaError.nodeNotFound(node))
        }
        continuation.yield(
          .finished(path: url, node: nil, cancelled: false, failure: .nodeNotFound(node)))
        return
      }
      for join in finished.joins.values {
        join.continuation.resume(returning: mapped)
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

  // The protocol's cancel is async; the SDK call is synchronous.
  // swiftlint:disable:next async_without_await
  public func cancelActiveUpload(at path: URL) async {
    client.cancelActiveUpload(atPath: path.path)
  }

  public func setUploadSpeedLimit(_ bytesPerSecond: Int64) -> Bool {
    let accepted = client.setUploadSpeedLimit(bytesPerSecond)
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
    return accepted
  }

  public func shutdown() {
    uploadThrottle?.cancel()
    uploadThrottle = nil
    client.shutdown()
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
    _ start: (@escaping (KumoMegaFailure?) -> Void) -> Void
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
