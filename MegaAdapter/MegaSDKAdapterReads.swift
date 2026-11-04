import KumoLogic

extension MegaSDKAdapter {
  public func rubbishNode() async throws -> MegaNode {
    try await withCheckedThrowingContinuation {
      (continuation: CheckedContinuation<MegaNode, Error>) in
      client.rubbishNode { node, failure in
        if let failure {
          continuation.resume(throwing: Self.generalError(failure))
          return
        }
        guard let node else {
          continuation.resume(throwing: MegaError.nodesNotFetched)
          return
        }
        continuation.resume(returning: Self.node(node))
      }
    }
  }

  public func account() async throws -> MegaAccount {
    try await withCheckedThrowingContinuation {
      (continuation: CheckedContinuation<MegaAccount, Error>) in
      client.account { account, failure in
        if let failure {
          continuation.resume(throwing: Self.generalError(failure))
          return
        }
        guard let account else {
          continuation.resume(throwing: MegaError.notSignedIn)
          return
        }
        continuation.resume(returning: Self.account(account))
      }
    }
  }

}
