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
