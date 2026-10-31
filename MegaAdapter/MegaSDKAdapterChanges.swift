import Foundation
import KumoLogic

/// The writes the test CLI and the contract suite use as a second writer.
extension MegaSDKAdapter {
  public func uploadFile(
    at url: URL,
    named name: String,
    in parent: MegaHandle
  ) async throws -> MegaNode {
    try await withCheckedThrowingContinuation {
      (continuation: CheckedContinuation<MegaNode, Error>) in
      client.uploadFile(atPath: url.path, name: name, parent: parent.rawValue) {
        node, failure in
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

}
