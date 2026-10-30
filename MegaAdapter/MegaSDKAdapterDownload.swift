import Foundation
import KumoLogic
import KumoMega
import Synchronization

extension MegaSDKAdapter {
  public func download(
    _ handle: MegaHandle,
    as token: MegaDownloadToken,
    to url: URL,
    progress: @escaping @Sendable (MegaTransferProgress) -> Void
  ) async throws {
    let cancelled = downloadState.withLock { state -> Bool in
      if state.cancelled.remove(token) != nil {
        return true
      }
      state.pendingStart.insert(token)
      return false
    }
    if cancelled {
      throw MegaError.cancelled
    }
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
      // The SDK resumes its cached transfers on its own. A new fetch of the
      // same file joins that transfer; starting a duplicate would be refused
      // with API_EEXIST.
      if joinActiveDownload(
        handle: handle,
        token: token,
        progress: progress,
        continuation: continuation
      ) {
        return
      }
      startRun(
        handle: handle,
        token: token,
        url: url,
        progress: progress,
        continuation: continuation
      )
    }
  }

  private func startRun(
    handle: MegaHandle,
    token: MegaDownloadToken,
    url: URL,
    progress: @escaping @Sendable (MegaTransferProgress) -> Void,
    continuation: CheckedContinuation<Void, any Error>
  ) {
    client.startDownload(
      ofNode: handle.rawValue,
      identifier: token.rawValue.uuidString,
      destination: url.path,
      progress: { value in
        let update = MegaTransferProgress(
          transferred: value.transferred, total: value.total
        )
        progress(update)
        self.reportActiveProgress(
          handle: handle,
          transferred: update.transferred,
          total: update.total
        )
      },
      completion: { failure in
        if let failure, failure.code == MegaAPIError.exists,
          self.joinActiveDownload(
            handle: handle,
            token: token,
            progress: progress,
            continuation: continuation
          )
        {
          return
        }
        let cancelled = failure?.code == KumoMegaClientCode.cancelled.rawValue
        self.resolveJoins(handle: handle, cancelled: cancelled, failure: failure)
        _ = self.downloadState.withLock {
          $0.pendingStart.remove(token)
          $0.cancelled.remove(token)
        }
        if let failure {
          continuation.resume(throwing: Self.generalError(failure, node: handle))
        } else {
          continuation.resume()
        }
      }
    )
    // The transfer is registered now. A cancel that landed while it was
    // starting is remembered in the state; apply it before anything reads the
    // staged file.
    let cancelledDuringStart = downloadState.withLock { state -> Bool in
      state.pendingStart.remove(token)
      return state.cancelled.remove(token) != nil
    }
    if cancelledDuringStart {
      client.cancelDownload(withIdentifier: token.rawValue.uuidString)
    }
  }

  // The protocol requires an async call; the SDK cancel is synchronous.
  // swiftlint:disable:next async_without_await
  public func cancelDownload(_ handle: MegaHandle, as token: MegaDownloadToken) async {
    if let joined = joins.withLock({ state in
      state.first(where: { $0.value[token] != nil })?.key
    }) {
      _ = client.cancelActiveDownload(ofNode: joined.rawValue)
      return
    }
    // Remember the cancel even before the run's `download` starts, so a cancel
    // that reaches this object first still stops it. The completion clears it.
    downloadState.withLock { _ = $0.cancelled.insert(token) }
    client.cancelDownload(withIdentifier: token.rawValue.uuidString)
  }

  /// Registers a call on the SDK's active download of the node. Returns false
  /// when none is active.
  private func joinActiveDownload(
    handle: MegaHandle,
    token: MegaDownloadToken,
    progress: @escaping @Sendable (MegaTransferProgress) -> Void,
    continuation: CheckedContinuation<Void, any Error>
  ) -> Bool {
    let joined = joins.withLock { state -> Bool in
      guard client.hasActiveDownload(ofNode: handle.rawValue) else { return false }
      state[handle, default: [:]][token] = JoinedWaiter(
        handle: handle,
        token: token,
        progress: progress,
        continuation: continuation
      )
      return true
    }
    guard joined else { return false }
    let cancelledBeforeJoin = downloadState.withLock { state -> Bool in
      state.pendingStart.remove(token)
      return state.cancelled.remove(token) != nil
    }
    if cancelledBeforeJoin {
      _ = client.cancelActiveDownload(ofNode: handle.rawValue)
    }
    return true
  }

  func reportActiveProgress(
    handle: MegaHandle,
    transferred: Int64,
    total: Int64
  ) {
    let callbacks = joins.withLock { state in
      Array((state[handle] ?? [:]).values.map(\.progress))
    }
    let update = MegaTransferProgress(transferred: transferred, total: total)
    for callback in callbacks {
      callback(update)
    }
  }

  func finishActiveDownload(
    path: String,
    handle: MegaHandle,
    size: Int64,
    cancelled: Bool,
    failure: KumoMegaFailure?
  ) {
    if resolveJoins(handle: handle, cancelled: cancelled, failure: failure) {
      return
    }
    guard !cancelled, failure == nil else { return }
    completionContinuation.yield(
      MegaDownloadCompletion(
        path: URL(fileURLWithPath: path),
        handle: handle,
        size: size
      )
    )
  }

  /// Resolves a joined call when the transfer it joined ends.
  @discardableResult
  private func resolveJoins(
    handle: MegaHandle,
    cancelled: Bool,
    failure: KumoMegaFailure?
  ) -> Bool {
    guard let waiters = joins.withLock({ $0.removeValue(forKey: handle) }),
      !waiters.isEmpty
    else {
      return false
    }
    for waiter in waiters.values {
      if cancelled {
        waiter.continuation.resume(throwing: MegaError.cancelled)
      } else if let failure {
        waiter.continuation.resume(
          throwing: Self.generalError(failure, node: handle)
        )
      } else {
        waiter.continuation.resume()
      }
    }
    return true
  }

  public func downloadCompletions() -> AsyncStream<MegaDownloadCompletion> {
    completions
  }

  public func retryPendingConnections() async throws {
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
      client.retryPendingConnections { failure in
        if let failure {
          continuation.resume(throwing: Self.generalError(failure))
        } else {
          continuation.resume()
        }
      }
    }
  }

}
